{- | A project's requirements, decisions and implementation plan, as people
change them (R4). Every change locks the project's row, as the queue's do,
and names the draft's edit count it was made from, so a change from an
outdated page is refused rather than saved over newer work.

Approving a requirements draft numbers it; approving a plan draft numbers it
and puts its Work Units into the project's one queue ('WorkQueue.applyPlan')
in the same transaction: into Backlog, or into Ready with the Engineer
started. Nothing here dispatches work or calls a model.
-}
module Lockstep.Planning
  ( Documents (..)
  , loadDocuments
  , approvedRequirements
  , approvedPlan
  , agreedDecisions
  , maxRequirementsLength
  , saveRequirements
  , captureRequirements
  , approveRequirements
  , discardRequirements
  , recordDecision
  , withdrawDecision
  , startPlanDraft
  , planDraft
  , PlanBasis (..)
  , currentBasis
  , basisChanges
  , draftSeen
  , rebasePlan
  , importPlan
  , savePlanUnit
  , removePlanUnit
  , approvePlan
  , assessPlan
  , startStaged
  , stagedUnits
  , reviewedQueue
  , discardPlan
  , recordProposedPlan
  , ProposedUnit (..)
  , addProposedUnits
  , linkedUnits
  ) where

import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe, isJust)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time qualified as Time
import Fleece.Aeson qualified as FA
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Text.Show (show)

import Lockstep.Data.Dependency qualified as Dependency
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Planning
  ( ApprovalMode (..)
  , Decision (..)
  , DecisionState (..)
  , DocState (..)
  , Plan (..)
  , PlanDocument (..)
  , PlanUnitDoc (..)
  , Requirements (..)
  , planDocumentSchema
  , planEntries
  )
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Engine (lockEngineer, setIntent)
import Lockstep.Kernel.Identity (DecisionId, HumanId, MessageId, PlanId, ProjectId, RequirementsId, WorkUnitId)
import Lockstep.Kernel.Plan (Change (..), EntryKey, PlanDependency (..), PlanEntry (..), Reconciled (..), UnitFacts (..), changeEntry, planProblems, reconcileWith)
import Lockstep.Kernel.Plan qualified as Plan
import Lockstep.Kernel.Queue (Column (..), Edge (..))
import Lockstep.Kernel.Schedule qualified as Schedule
import Lockstep.Notices (resolvePlan)
import Lockstep.WorkQueue (NewUnit (..), PlannedChange (..), PlannedUnit (..), Queue (..), advanceQueue, applyPlan, engineeringMove, insertUnit, loadQueue, lockProject, planGraph, queueEdges)

-- | Everything the Requirements & plan page shows of a project.
data Documents
  = Documents
  { documentsRequirementsDraft :: Maybe (DB.Entity Requirements)
  , documentsRequirements :: [DB.Entity Requirements]
  -- ^ approved, newest first
  , documentsDecisions :: [DB.Entity Decision]
  -- ^ every one, newest first
  , documentsPlanDraft :: Maybe (DB.Entity Plan)
  , documentsPlans :: [DB.Entity Plan]
  -- ^ approved, newest first
  , documentsLinked :: Map.Map EntryKey UnitFacts
  -- ^ the queued units approved plan entries made, by entry
  }

loadDocuments :: O.MonadOrville m => ProjectId -> m Documents
loadDocuments project = do
  requirements <-
    O.findEntitiesBy DB.requirementsTable $
      O.where_ (O.fieldEquals DB.requirementsProjectField project)
        <> O.orderBy (O.orderByField DB.insertedAtField O.descendingOrder)
  decisions <-
    O.findEntitiesBy DB.decisionTable $
      O.where_ (O.fieldEquals DB.decisionProjectField project)
        <> O.orderBy (O.orderByField DB.insertedAtField O.descendingOrder)
  plans <-
    O.findEntitiesBy DB.planTable $
      O.where_ (O.fieldEquals DB.planProjectField project)
        <> O.orderBy (O.orderByField DB.insertedAtField O.descendingOrder)
  linked <- linkedUnits project
  pure
    Documents
      { documentsRequirementsDraft = L.find ((== DocDraft) . requirementsState . DB.entity) requirements
      , documentsRequirements = L.sortOn (negate . numberOf . requirementsNumber . DB.entity) [r | r <- requirements, requirementsState (DB.entity r) == DocApproved]
      , documentsDecisions = decisions
      , documentsPlanDraft = L.find ((== DocDraft) . planState . DB.entity) plans
      , documentsPlans = L.sortOn (negate . numberOf . planNumber . DB.entity) [p | p <- plans, planState (DB.entity p) == DocApproved]
      , documentsLinked = linked
      }
 where
  numberOf =
    fromMaybe 0

-- | The project's latest approved requirements revision.
approvedRequirements :: O.MonadOrville m => ProjectId -> m (Maybe (DB.Entity Requirements))
approvedRequirements project =
  O.findFirstEntityBy DB.requirementsTable $
    O.where_ (O.andExpr (O.fieldEquals DB.requirementsProjectField project) (O.fieldEquals DB.requirementsStateField DocApproved))
      <> O.orderBy (O.orderByField DB.requirementsNumberField O.descendingOrder)

-- | The project's latest approved plan revision.
approvedPlan :: O.MonadOrville m => ProjectId -> m (Maybe (DB.Entity Plan))
approvedPlan project =
  O.findFirstEntityBy DB.planTable $
    O.where_ (O.andExpr (O.fieldEquals DB.planProjectField project) (O.fieldEquals DB.planStateField DocApproved))
      <> O.orderBy (O.orderByField DB.planNumberField O.descendingOrder)

agreedDecisions :: O.MonadOrville m => ProjectId -> m [DB.Entity Decision]
agreedDecisions project =
  O.findEntitiesBy DB.decisionTable $
    O.where_ (O.andExpr (O.fieldEquals DB.decisionProjectField project) (O.fieldEquals DB.decisionStateField DecisionAccepted))
      <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)

-- | The project's queued units made from plan entries, as they are now.
linkedUnits :: O.MonadOrville m => ProjectId -> m (Map.Map EntryKey UnitFacts)
linkedUnits project = do
  queue <- loadQueue project
  facts <-
    traverse
      ( \u -> case WorkUnit.workUnitSource (DB.entity u) of
          WorkUnit.PlanSource _ _ key -> do
            run <- O.findFirstEntityBy DB.runTable (O.where_ (O.fieldEquals DB.runUnitField (DB.entityKey u)))
            pure (Just (key, factsOf queue (isJust run) u))
          _ -> pure Nothing
      )
      (queueUnits queue)
  pure (Map.fromList (catMaybes facts))
 where
  factsOf queue started u =
    UnitFacts
      { factUnit = DB.entityKey u
      , factColumn = WorkUnit.workUnitColumn (DB.entity u)
      , factStarted = started
      , factTitle = WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity u))
      , factDescription = WorkUnit.workUnitDescription (DB.entity u)
      , factAcceptance = WorkUnit.workUnitAcceptance (DB.entity u)
      , factPrerequisites =
          [ (Dependency.dependencyPrerequisiteId d, Dependency.dependencyKind d)
          | d <- fmap DB.entity (queueDependencies queue)
          , Dependency.dependencyUnitId d == DB.entityKey u
          ]
      }

stale :: T.Text
stale =
  T.pack "This draft changed since the page was shown (another tab, or another person). Reload to see it, then make your change again."

-- Requirements ------------------------------------------------------------------------

maxRequirementsLength :: Int
maxRequirementsLength =
  200000

{- | Saves the requirements draft: a new one (there must be none yet; it
revises the latest approved revision), or the draft at the edit count the
page showed. Where its text came from is recorded with it.
-}
saveRequirements :: O.MonadOrville m => HumanId -> ProjectId -> Maybe (RequirementsId, Int32) -> T.Text -> T.Text -> m (Either T.Text RequirementsId)
saveRequirements human project seen body source
  | T.length body > maxRequirementsLength = pure (Left (T.pack ("The requirements must be no longer than " <> show maxRequirementsLength <> " characters.")))
  | otherwise =
      O.withTransaction $ do
        lockProject project
        draft <- requirementsDraft project
        case (seen, draft) of
          (Nothing, Just _) -> pure (Left (T.pack "A requirements draft is being written already. Reload to continue it."))
          (Nothing, Nothing) -> do
            latest <- approvedRequirements project
            created <-
              O.insertAndReturnEntity DB.requirementsTable $
                Requirements
                  { requirementsProjectId = project
                  , requirementsNumber = Nothing
                  , requirementsState = DocDraft
                  , requirementsBody = body
                  , requirementsSource = source
                  , requirementsMessage = Nothing
                  , requirementsBasedOn = requirementsNumber . DB.entity =<< latest
                  , requirementsAuthor = human
                  , requirementsApprovedBy = Nothing
                  , requirementsApprovedAt = Nothing
                  , requirementsEdits = 0
                  }
            pure (Right (DB.entityKey created))
          (Just (key, edits), Just d)
            | DB.entityKey d == key && requirementsEdits (DB.entity d) == edits -> do
                O.updateEntity DB.requirementsTable key (DB.entity d) {requirementsBody = body, requirementsSource = source, requirementsEdits = edits + 1}
                pure (Right key)
          _ -> pure (Left stale)

{- | Adds text from the conversation to the requirements draft (starting one
from the approved revision if there is none), recording the message.
-}
captureRequirements :: O.MonadOrville m => HumanId -> ProjectId -> MessageId -> T.Text -> T.Text -> m (Either T.Text RequirementsId)
captureRequirements human project message title text =
  O.withTransaction $ do
    lockProject project
    draft <- requirementsDraft project
    latest <- approvedRequirements project
    let
      addition = T.pack "\n\n## " <> T.strip title <> T.pack "\n\n" <> T.strip text <> T.pack "\n"
    case draft of
      Just d
        | T.length (requirementsBody (DB.entity d)) + T.length addition > maxRequirementsLength -> pure (Left (T.pack "The requirements draft is too long to add this."))
        | otherwise -> do
            let
              current = DB.entity d
            O.updateEntity
              DB.requirementsTable
              (DB.entityKey d)
              current
                { requirementsBody = T.stripEnd (requirementsBody current) <> addition
                , requirementsSource = T.pack "Conversation"
                , requirementsMessage = Just message
                , requirementsEdits = requirementsEdits current + 1
                }
            pure (Right (DB.entityKey d))
      Nothing -> do
        created <-
          O.insertAndReturnEntity DB.requirementsTable $
            Requirements
              { requirementsProjectId = project
              , requirementsNumber = Nothing
              , requirementsState = DocDraft
              , requirementsBody = maybe T.empty (T.stripEnd . requirementsBody . DB.entity) latest <> addition
              , requirementsSource = T.pack "Conversation"
              , requirementsMessage = Just message
              , requirementsBasedOn = requirementsNumber . DB.entity =<< latest
              , requirementsAuthor = human
              , requirementsApprovedBy = Nothing
              , requirementsApprovedAt = Nothing
              , requirementsEdits = 0
              }
        pure (Right (DB.entityKey created))

{- | Approves the draft as shown: it gets the next revision number. Refused
when it is empty, changed since the page was shown, or revises a revision
that is no longer the latest (another was approved meanwhile).
-}
approveRequirements :: O.MonadOrville m => HumanId -> ProjectId -> RequirementsId -> Int32 -> m (Either T.Text Int32)
approveRequirements human project key edits =
  O.withTransaction $ do
    lockProject project
    draft <- requirementsDraft project
    latest <- approvedRequirements project
    now <- liftIO Time.getCurrentTime
    let
      latestNumber = requirementsNumber . DB.entity =<< latest
    case draft of
      Just d
        | DB.entityKey d /= key || requirementsEdits (DB.entity d) /= edits -> pure (Left stale)
        | T.null (T.strip (requirementsBody (DB.entity d))) -> pure (Left (T.pack "The requirements are empty. Write or import them first."))
        | requirementsBasedOn (DB.entity d) /= latestNumber ->
            pure (Left (T.pack "Another revision of the requirements was approved after this draft was started. Discard this draft and revise the approved one."))
        | otherwise -> do
            let
              number = maybe 1 (+ 1) latestNumber
            O.updateEntity
              DB.requirementsTable
              key
              (DB.entity d)
                { requirementsNumber = Just number
                , requirementsState = DocApproved
                , requirementsApprovedBy = Just human
                , requirementsApprovedAt = Just now
                }
            pure (Right number)
      Nothing -> pure (Left stale)

discardRequirements :: O.MonadOrville m => ProjectId -> RequirementsId -> Int32 -> m (Either T.Text ())
discardRequirements project key edits =
  O.withTransaction $ do
    lockProject project
    draft <- requirementsDraft project
    case draft of
      Just d | DB.entityKey d == key && requirementsEdits (DB.entity d) == edits -> do
        O.updateEntity DB.requirementsTable key (DB.entity d) {requirementsState = DocDiscarded}
        pure (Right ())
      _ -> pure (Left stale)

requirementsDraft :: O.MonadOrville m => ProjectId -> m (Maybe (DB.Entity Requirements))
requirementsDraft project =
  O.findFirstEntityBy DB.requirementsTable . O.where_ $
    O.andExpr (O.fieldEquals DB.requirementsProjectField project) (O.fieldEquals DB.requirementsStateField DocDraft)

-- Decisions ---------------------------------------------------------------------------

{- | Records a decision the person agrees to, from the conversation or their
own; when it replaces one in force, that one is superseded.
-}
recordDecision :: O.MonadOrville m => HumanId -> ProjectId -> T.Text -> T.Text -> Maybe MessageId -> Maybe DecisionId -> m (Either T.Text DecisionId)
recordDecision human project title body message supersedes
  | T.null (T.strip title) = pure (Left (T.pack "A decision needs a title."))
  | T.length title > 200 = pure (Left (T.pack "A decision's title must be no longer than 200 characters."))
  | T.null (T.strip body) = pure (Left (T.pack "Say what was decided, and why."))
  | T.length body > 20000 = pure (Left (T.pack "A decision must be no longer than 20000 characters."))
  | otherwise =
      O.withTransaction $ do
        lockProject project
        now <- liftIO Time.getCurrentTime
        replaced <- maybe (pure Nothing) (O.findEntity DB.decisionTable) supersedes
        case replaced of
          Just r | decisionProjectId (DB.entity r) /= project || decisionState (DB.entity r) /= DecisionAccepted -> pure (Left (T.pack "The decision it replaces is no longer in force."))
          _ -> do
            for_ replaced $ \r ->
              O.updateEntity DB.decisionTable (DB.entityKey r) (DB.entity r) {decisionState = DecisionSuperseded, decisionDecidedBy = Just human, decisionDecidedAt = Just now}
            created <-
              O.insertAndReturnEntity DB.decisionTable $
                Decision
                  { decisionProjectId = project
                  , decisionTitle = T.strip title
                  , decisionBody = T.strip body
                  , decisionState = DecisionAccepted
                  , decisionMessage = message
                  , decisionRecordedBy = human
                  , decisionDecidedBy = Nothing
                  , decisionDecidedAt = Nothing
                  , decisionSupersedes = supersedes
                  }
            pure (Right (DB.entityKey created))

withdrawDecision :: O.MonadOrville m => HumanId -> ProjectId -> DecisionId -> m (Either T.Text ())
withdrawDecision human project key =
  O.withTransaction $ do
    lockProject project
    now <- liftIO Time.getCurrentTime
    found <- O.findEntity DB.decisionTable key
    case found of
      Just d | decisionProjectId (DB.entity d) == project && decisionState (DB.entity d) == DecisionAccepted -> do
        O.updateEntity DB.decisionTable key (DB.entity d) {decisionState = DecisionWithdrawn, decisionDecidedBy = Just human, decisionDecidedAt = Just now}
        pure (Right ())
      _ -> pure (Left (T.pack "That decision is no longer in force."))

-- Plans -------------------------------------------------------------------------------

planDraft :: O.MonadOrville m => ProjectId -> m (Maybe (DB.Entity Plan))
planDraft project =
  O.findFirstEntityBy DB.planTable . O.where_ $
    O.andExpr (O.fieldEquals DB.planProjectField project) (O.fieldEquals DB.planStateField DocDraft)

-- | A draft as it stands now, at the edit count the page showed.
withPlanDraft :: O.MonadOrville m => ProjectId -> PlanId -> Int32 -> (DB.Entity Plan -> m (Either T.Text a)) -> m (Either T.Text a)
withPlanDraft project key edits change =
  O.withTransaction $ do
    lockProject project
    draft <- planDraft project
    case draft of
      Just d | DB.entityKey d == key && planEdits (DB.entity d) == edits -> change d
      _ -> pure (Left stale)

-- | A new draft (there must be none) from the approved plan, to revise it, or empty.
startPlanDraft :: O.MonadOrville m => HumanId -> ProjectId -> m (Either T.Text PlanId)
startPlanDraft human project =
  O.withTransaction $ do
    lockProject project
    draft <- planDraft project
    case draft of
      Just d -> pure (Right (DB.entityKey d))
      Nothing -> do
        latest <- approvedPlan project
        basis <- currentBasis project
        newDraft human project basis (maybe (PlanDocument Nothing []) (planDocument . DB.entity) latest) (T.pack "Written in Lockstep") Nothing

{- | What a plan is planned against: the approved requirements revision, the
approved plan revision it revises, and the agreed decisions.
-}
data PlanBasis
  = PlanBasis
  { basisRequirementsRevision :: Maybe Int32
  , basisPlanRevision :: Maybe Int32
  , basisDecisionIds :: [DecisionId]
  }
  deriving (Eq)

-- | The project's basis as it is now.
currentBasis :: O.MonadOrville m => ProjectId -> m PlanBasis
currentBasis project = do
  requirements <- approvedRequirements project
  latest <- approvedPlan project
  decisions <- agreedDecisions project
  pure
    PlanBasis
      { basisRequirementsRevision = requirementsNumber . DB.entity =<< requirements
      , basisPlanRevision = planNumber . DB.entity =<< latest
      , basisDecisionIds = L.sort (fmap DB.entityKey decisions)
      }

{- | How the draft's basis differs from the project's now, for a person: the
requirements revised, decisions changed, or another plan revision approved
since it was planned. Empty: it is planned from the project as it is. A draft
recorded before decisions were (none recorded) is not held to them.
-}
basisChanges :: Plan -> PlanBasis -> [T.Text]
basisChanges plan now =
  [ T.pack "it was planned from " <> revisionText (planRequirements plan) <> T.pack ", and " <> revisionText (basisRequirementsRevision now) <> T.pack " is approved now"
  | planRequirements plan /= basisRequirementsRevision now
  ]
    <> [ T.pack "the agreed decisions changed after it was planned"
       | Just decided <- [planDecisions plan]
       , L.sort decided /= basisDecisionIds now
       ]
    <> [ T.pack "another plan revision was approved after it was started"
       | planExtends plan /= basisPlanRevision now
       ]
 where
  revisionText =
    maybe (T.pack "no approved requirements") (\n -> T.pack ("requirements revision " <> show n))

-- | Inserts a draft planned from the basis given (the project is locked).
newDraft :: O.MonadOrville m => HumanId -> ProjectId -> PlanBasis -> PlanDocument -> T.Text -> Maybe MessageId -> m (Either T.Text PlanId)
newDraft human project basis document source message = do
  created <-
    O.insertAndReturnEntity DB.planTable $
      Plan
        { planProjectId = project
        , planNumber = Nothing
        , planState = DocDraft
        , planDocument = document
        , planRequirements = basisRequirementsRevision basis
        , planExtends = basisPlanRevision basis
        , planDecisions = Just (basisDecisionIds basis)
        , planSource = source
        , planMessage = message
        , planAuthor = human
        , planApprovedBy = Nothing
        , planApprovedAt = Nothing
        , planEdits = 0
        , planMode = Nothing
        }
  pure (Right (DB.entityKey created))

{- | The person reviewed the draft against the requirements revision and the
decisions their page showed, and records that it is planned from them now:
refused (nothing changed) unless those are still the approved revision and
the agreed decisions, so a revision approved meanwhile is never acknowledged
unseen.
-}
rebasePlan :: O.MonadOrville m => ProjectId -> PlanId -> Int32 -> Maybe Int32 -> [DecisionId] -> m (Either T.Text ())
rebasePlan project key edits shownRequirements shownDecisions =
  withPlanDraft project key edits $ \d -> do
    now <- currentBasis project
    if basisRequirementsRevision now /= shownRequirements || basisDecisionIds now /= L.sort shownDecisions
      then pure (Left (T.pack "The requirements or the agreed decisions changed again after this page was shown. Look at them as they are now, then review the plan against them."))
      else do
        O.updateEntity
          DB.planTable
          key
          (DB.entity d)
            { planRequirements = shownRequirements
            , planDecisions = Just (L.sort shownDecisions)
            , planEdits = edits + 1
            }
        pure (Right ())

{- | A plan imported as JSON (the shape the Engineer proposes): a new draft,
or the draft replaced. Refused, with why, when it does not read.
-}
importPlan :: O.MonadOrville m => HumanId -> ProjectId -> T.Text -> T.Text -> m (Either T.Text PlanId)
importPlan human project name raw =
  case FA.decode planDocumentSchema (LBS.fromStrict (TE.encodeUtf8 raw)) of
    Left problem -> pure (Left (T.pack "The plan could not be read as JSON of the expected shape: " <> T.take 300 (T.pack problem)))
    Right document
      | L.length (documentUnits document) > Plan.maxEntries -> pure (Left (T.pack ("A plan holds at most " <> show Plan.maxEntries <> " Work Units.")))
      | otherwise ->
          O.withTransaction $ do
            lockProject project
            discardDraft human project
            basis <- currentBasis project
            newDraft human project basis document (T.pack "Imported from " <> name) Nothing

-- | Replaces the unit at the index of the draft, or adds it (no index).
savePlanUnit :: O.MonadOrville m => ProjectId -> PlanId -> Int32 -> Maybe Int -> PlanUnitDoc -> m (Either T.Text ())
savePlanUnit project key edits index unit =
  withPlanDraft project key edits $ \d -> do
    let
      document = planDocument (DB.entity d)
      units = documentUnits document
      changed =
        case index of
          Nothing -> Right (units <> [unit])
          Just i
            | i >= 0 && i < L.length units -> Right (L.take i units <> [unit] <> L.drop (i + 1) units)
            | otherwise -> Left stale
    case changed of
      Left reason -> pure (Left reason)
      Right new
        | L.length new > Plan.maxEntries -> pure (Left (T.pack ("A plan holds at most " <> show Plan.maxEntries <> " Work Units.")))
        | otherwise -> do
            O.updateEntity DB.planTable key (DB.entity d) {planDocument = document {documentUnits = new}, planEdits = edits + 1}
            pure (Right ())

removePlanUnit :: O.MonadOrville m => ProjectId -> PlanId -> Int32 -> Int -> m (Either T.Text ())
removePlanUnit project key edits index =
  withPlanDraft project key edits $ \d -> do
    let
      document = planDocument (DB.entity d)
      units = documentUnits document
    if index < 0 || index >= L.length units
      then pure (Left stale)
      else do
        O.updateEntity DB.planTable key (DB.entity d) {planDocument = document {documentUnits = L.take index units <> L.drop (index + 1) units}, planEdits = edits + 1}
        pure (Right ())

discardPlan :: O.MonadOrville m => HumanId -> ProjectId -> PlanId -> Int32 -> m (Either T.Text ())
discardPlan human project key edits =
  withPlanDraft project key edits $ \d -> do
    O.updateEntity DB.planTable key (DB.entity d) {planState = DocDiscarded}
    resolvePlan key human (T.pack "Discarded")
    pure (Right ())

discardDraft :: O.MonadOrville m => HumanId -> ProjectId -> m ()
discardDraft human project = do
  draft <- planDraft project
  for_ draft $ \d -> do
    O.updateEntity DB.planTable (DB.entityKey d) (DB.entity d) {planState = DocDiscarded}
    resolvePlan (DB.entityKey d) human (T.pack "Replaced by a newer proposed plan")

-- | The project's plan draft now: none, or this draft at this edit count.
draftSeen :: O.MonadOrville m => ProjectId -> m (Maybe (PlanId, Int32))
draftSeen project =
  fmap (\d -> (DB.entityKey d, planEdits (DB.entity d))) <$> planDraft project

{- | The Engineer's proposed plan, as a draft for a person to review, with
the basis it was actually generated against (the requirements revision, the
plan revision and the decisions its brief held), never the project's as they
are when the answer arrives: a draft planned from requirements revised since
says so and cannot be approved until a person reviews it against them
('basisChanges', 'approvePlan').

The draft the person had when they asked ('draftSeen' then) is set aside
(kept, as discarded), since they asked for this one. Refused, with why, when
the plan draft is no longer the one they had then (they edited it, started
one or discarded it meanwhile): an answer that arrives late never replaces
newer work. In the caller's transaction, if any, with the project locked.
-}
recordProposedPlan :: O.MonadOrville m => HumanId -> ProjectId -> MessageId -> Maybe (PlanId, Int32) -> PlanBasis -> PlanDocument -> m (Either T.Text PlanId)
recordProposedPlan human project message seen basis document =
  O.withTransaction $ do
    lockProject project
    now <- draftSeen project
    if now /= seen
      then pure (Left (T.pack "the plan draft was changed after this plan was asked for, so the proposal did not replace it"))
      else do
        queue <- loadQueue project
        linked <- linkedUnits project
        previous <- approvedPlan project
        case assessPlan queue previous linked document of
          Left problems -> pure (Left (T.pack "Plan validation failed. " <> T.unwords problems))
          Right _ -> do
            discardDraft human project
            newDraft human project basis document (T.pack "Proposed by the Engineer") (Just message)

assessPlan :: Queue -> Maybe (DB.Entity Plan) -> Map.Map EntryKey UnitFacts -> PlanDocument -> Either [T.Text] ([PlanEntry], Reconciled)
assessPlan queue previous linked document = do
  entries <- planEntries document
  prior <- maybe (Right []) (planEntries . planDocument . DB.entity) previous
  let
    result = reconcileWith prior linked entries
  case planProblems entries <> reconciledRefusals result of
    [] -> case traverse plannedUnit (reconciledChanges result) >>= planGraph queue prior of
      Left problem -> Left [problem]
      Right _ -> Right (prior, result)
    problems -> Left problems

{- | Approves the draft as shown and puts it into the queue, in one
transaction with the project locked: refused when it changed since the page
was shown, has problems ('planProblems'), was planned from requirements that
have since been revised, revises a plan that is no longer the latest, or
would rewrite or drop work already queued ('reconcile'). New Work Units go
into Backlog ('ApproveQueue'), or into Ready with the Engineer started
('ApproveStart'). The approved revision's number.
-}
reviewedQueue :: O.MonadOrville m => ProjectId -> Maybe Int32 -> Maybe Int32 -> Bool -> m Bool
reviewedQueue project intent revision resume = do
  lockProject project
  engineer <- lockEngineer project
  queue <- loadQueue project
  pure (isJust intent && fmap (Engineer.engineerIntentRevision . DB.entity) engineer == intent && Just (queueRevision queue) == fmap Project.QueueRevision revision && (resume || fmap (Engineer.engineerIntent . DB.entity) engineer /= Just Schedule.Paused))

-- Plan membership survives adoption by later revisions. Captures are opt-in.
stagedUnits :: Maybe (DB.Entity Plan) -> Queue -> [DB.Entity WorkUnit.WorkUnit]
stagedUnits current queue = L.filter eligible (queueUnits queue)
 where
  keys = maybe [] (fmap unitDocId . documentUnits . planDocument . DB.entity) current
  eligible row =
    WorkUnit.workUnitColumn (DB.entity row) == Backlog && case WorkUnit.workUnitSource (DB.entity row) of
      WorkUnit.PlanSource _ _ key -> L.elem (Plan.entryKeyText key) keys
      WorkUnit.ConversationSource {} -> True
      _ -> False

startStaged :: O.MonadOrville m => HumanId -> ProjectId -> Maybe PlanId -> [WorkUnitId] -> m (Either T.Text ())
startStaged human project plan selected = O.withTransaction $ do
  lockProject project
  current <- approvedPlan project
  draft <- planDraft project
  basis <- currentBasis project
  queue <- loadQueue project
  let
    chosen = L.filter (\u -> L.elem (DB.entityKey u) selected) (stagedUnits current queue)
    unavailable = [DB.entityKey u | u <- queueUnits queue, WorkUnit.workUnitColumn (DB.entity u) == Backlog, not (L.elem (DB.entityKey u) selected)]
    missing = [edge | edge <- queueEdges queue, L.elem (edgeUnit edge) selected, L.elem (edgePrerequisite edge) unavailable]
    changed = maybe False (\p -> not (L.null (basisChanges (DB.entity p) basis {basisPlanRevision = planExtends (DB.entity p)}))) current
  if isJust draft || changed || fmap DB.entityKey current /= plan || L.null selected || fmap DB.entityKey chosen /= selected
    then pure (Left (T.pack "Review the current plan, requirements and Backlog selection in order before starting."))
    else
      if not (L.null missing)
        then pure (Left (T.pack "Select all required Backlog prerequisites or move them to Ready first."))
        else do
          for_ selected (\unit -> engineeringMove unit Ready)
          setIntent human project Schedule.Running
          pure (Right ())

approvePlan :: O.MonadOrville m => HumanId -> ProjectId -> PlanId -> Int32 -> ApprovalMode -> m (Either T.Text Int32)
approvePlan human project key edits mode =
  withPlanDraft project key edits $ \d -> do
    basis <- currentBasis project
    linked <- linkedUnits project
    now <- liftIO Time.getCurrentTime
    let
      plan = DB.entity d
      latestNumber = basisPlanRevision basis
      revisedSince = basisChanges plan basis {basisPlanRevision = planExtends plan}
    queue <- loadQueue project
    previous <- approvedPlan project
    case assessPlan queue previous linked (planDocument plan) of
      Left problems -> pure (Left (T.unwords problems))
      Right (prior, reconciled)
        | not (L.null revisedSince) ->
            pure (Left (T.pack "The requirements or the agreed decisions changed after this plan was drafted (" <> T.intercalate (T.pack "; ") revisedSince <> T.pack "). Review the plan against them and confirm it (or ask the Engineer for a new plan) before approving it."))
        | planExtends plan /= latestNumber ->
            pure (Left (T.pack "Another plan revision was approved after this draft was started. Discard this draft and revise the approved plan."))
        | not (L.null (reconciledRefusals reconciled)) -> pure (Left (T.intercalate (T.pack " ") (reconciledRefusals reconciled)))
        | otherwise ->
            case traverse plannedUnit (reconciledChanges reconciled) of
              Left problem -> pure (Left problem)
              Right units -> do
                applied <- applyPlan human key project (if mode == ApproveStart then Ready else Backlog) prior units
                case applied of
                  Left reason -> pure (Left reason)
                  Right _ -> do
                    let
                      number = maybe 1 (+ 1) latestNumber
                    O.updateEntity
                      DB.planTable
                      key
                      plan
                        { planNumber = Just number
                        , planState = DocApproved
                        , planApprovedBy = Just human
                        , planApprovedAt = Just now
                        , planMode = Just mode
                        }
                    resolvePlan key human (T.pack (if mode == ApproveStart then "Approved, and the Engineer started" else "Approved into the queue"))
                    when (mode == ApproveStart) (setIntent human project Schedule.Running)
                    pure (Right number)

{- | The entry as the queue gets it: a new unit, the unit an earlier revision
made amended (never started: 'reconcile' refused otherwise), or kept as it is,
taken over by this revision only if it was never started.
-}
plannedUnit :: Change -> Either T.Text PlannedUnit
plannedUnit change =
  case WorkUnit.workUnitTitleFromText (entryTitle entry) of
    Left problem -> Left (T.pack problem)
    Right title ->
      Right
        PlannedUnit
          { plannedKey = entryKey entry
          , plannedTitle = title
          , plannedDescription = entryDescription entry
          , plannedAcceptance = entryAcceptance entry
          , plannedPrerequisites = [(dependsOn p, dependsKind p) | p <- entryDependencies entry]
          , plannedChange =
              case change of
                Amended _ facts -> PlannedAmend (factUnit facts)
                Retained _ facts -> PlannedKeep (factUnit facts) (Plan.editable facts)
                Added _ -> PlannedNew
          }
 where
  entry = changeEntry change

-- | A Work Unit the Engineer proposed: its title, description and acceptance requirements.
data ProposedUnit
  = ProposedUnit
  { proposedIndex :: Maybe Int32
  , proposedTitle :: T.Text
  , proposedDescription :: T.Text
  , proposedAcceptance :: T.Text
  }

{- | Work Units the Engineer proposed in the conversation, added by the person
in the order given, all or none: to Backlog, or (started) to Ready with the
Engineer set to work, in one transaction.
-}
addProposedUnits :: O.MonadOrville m => HumanId -> ProjectId -> MessageId -> Bool -> [ProposedUnit] -> m (Either T.Text [T.Text])
addProposedUnits human project message start proposed =
  O.withTransaction $ do
    lockProject project
    queue <- loadQueue project
    let
      sources = fmap (WorkUnit.workUnitSource . DB.entity) (queueUnits queue)
      used = [index | WorkUnit.ConversationSource _ origin (Just index) <- sources, origin == message]
      (already, pending) = L.partition (maybe False (`L.elem` used) . proposedIndex) proposed
      skipped = fmap proposedTitle already
      -- Older captures have no proposal identity. Edited text cannot identify them.
      legacy = [origin | WorkUnit.ConversationSource _ origin Nothing <- sources]
      validate
        | message `L.elem` legacy && L.any (isJust . proposedIndex) proposed =
            Left (T.pack "A Work Unit was already added from this reply before proposal tracking. Review the queue and add any missing work as a new direct request.")
        | otherwise = traverse newUnit pending
    case validate of
      Left problem -> pure (Left problem)
      Right []
        | L.null already -> pure (Left (T.pack "There is no Work Unit to add."))
        | otherwise -> pure (Left (T.pack "Already added: " <> T.intercalate (T.pack ", ") skipped))
      Right units -> do
        for_ (L.zip pending units) $ \(p, unit) -> do
          current <- loadQueue project
          void (insertUnit current (WorkUnit.ConversationSource human message (proposedIndex p)) project unit)
        advanceQueue project queue
        when start (setIntent human project Schedule.Running)
        pure (Right skipped)
 where
  newUnit p =
    case WorkUnit.workUnitTitleFromText (T.strip (proposedTitle p)) of
      Left problem -> Left (T.pack problem)
      Right t -> Right (NewUnit t (T.strip (proposedDescription p)) (T.strip (proposedAcceptance p)) (if start then Ready else Backlog))
