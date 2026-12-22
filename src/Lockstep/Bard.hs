{-# LANGUAGE OverloadedStrings #-}

{- | The Bard (R5): it teaches a person returning to a project what changed
since they last caught up, why it matters, what to try or review and what
still needs them, from a capture of Lockstep's own records.

A person asks ('askBriefing'), of one project or of all theirs: from one
snapshot of the database, what happened after their checkpoint of each project
up to the event counter as it is then ("Lockstep.Events": a boundary that
never skips an event committed late), with each project's approved documents,
decisions, state and checks at that moment, each with its Lockstep link, is
captured and kept with the briefing, exactly as the Bard is given it. What
does not fit is left out whole and said; each project's cover ends at the last
of its events actually given. Nothing is sent from the request. One worker ('runBard') writes one briefing at a time for the
whole installation: its admission takes the Bard's own lock and admits only
when no Bard invocation is open (running, or not yet confirmed ended), so
there is never more than one, through cancellation and recovery too. The
call goes through the account's shared admission ('admitGated': Pause all,
an unconfirmed end anywhere, the account's concurrency, cooldown, hold,
allowance and spending), as the activity Bard is routed; it reads no files
and is given no tools: it writes only from what was captured. What it writes
is kept as plain text; it changes nothing.

A person's check-in ('acknowledgeBriefing') moves their checkpoint of each
project a complete catch-up briefing of theirs covered to that project's
cover: never backwards, never past what the briefing covered, and only
theirs. Anything after it, and any project it did not cover, stays
outstanding.
-}
module Lockstep.Bard
  ( BardScope (..)
  , askBriefing
  , cancelBriefing
  , acknowledgeBriefing
  , BardView (..)
  , loadBard
  , AllBardView (..)
  , loadAllBard
  , Covered (..)
  , briefingCovers
  , legacyRefusal
  , eventLimit
  , sourceLimit
  , briefingOf
  , runBard
  , recoverBard
  , bardAllowance
  , bardSystem
  ) where

import Brigid.Types qualified as B
import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (modifyMVar_, newMVar, readMVar)
import Control.Exception (finally)
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Maybe (catMaybes, fromMaybe, isJust, isNothing, listToMaybe, maybeToList)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Time qualified as Time
import Data.Traversable (for)
import Fleece.Aeson qualified as FA
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr
import Orville.PostgreSQL.OrvilleState (setBeginTransactionExpr)
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql
import Text.Show (show)
import UnliftIO.Async qualified as Async

import Lockstep.Capacity (admitGated, clearProviderLimit, configurationProblems, costOverrun, effectiveRoles, engineerOf, gateNow, installationLimit, lockAccount, mainAccount, providerAccounts, recordIntegrationIncident, recordProviderLimit, recordSignInNeeded, storedOutcome)
import Lockstep.Conversation (newSubmissionKey)
import Lockstep.Data.Bard
  ( BardAnswer
  , Briefing (..)
  , BriefingCover (..)
  , BriefingState (..)
  , Checkpoint (..)
  , EventKind (..)
  , ProjectEvent (..)
  , bardAnswerSchema
  , bardText
  , briefingOpen
  , eventKindLabel
  )
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.JsonSchema (jsonSchema)
import Lockstep.Data.Notice (Notice (..))
import Lockstep.Data.Planning (Decision (..), Plan (..), PlanDocument (..), PlanUnitDoc (..), Requirements (..))
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.Skill (Instructions (..))
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.CommitView (CommitView (..))
import Lockstep.Effects.Provider (RoleRequest (..), instructionsAdded)
import Lockstep.Engine (Engine (..), chooseAccount, effectiveSetting, settleOpen, trySync, withUsage)
import Lockstep.Engine.Machinery (Machinery (..), RoleEnding (..), RoleResult (..))
import Lockstep.Engine.Machinery qualified as Machinery
import Lockstep.Events (currentBoundary, eventsBetween)
import Lockstep.Kernel.Engineering (Effort, Model, Role (..), Stage (..), reportedComplete, reportedUsage, stageLabel, usageTotal)
import Lockstep.Kernel.GitBasis (commitIdFromText, commitIdText)
import Lockstep.Kernel.Identity (BriefingId (..), HumanId (..), ProjectId, WorkspaceId)
import Lockstep.Kernel.Provider (Provider (..), noOptions)
import Lockstep.Kernel.Queue (columnLabel)
import Lockstep.Kernel.Schedule (Gate (..), Waiting (..), rateLimited, signInRequired, waitingText)
import Lockstep.Planning (agreedDecisions, approvedPlan, approvedRequirements)
import Lockstep.Projects (lockFolders, workspaceProjects)
import Lockstep.Routes.Common (DocSection (..))
import Lockstep.Routes.Common qualified as Common
import Lockstep.Skills (installationInstructions, instructionsOf)

-- | The most tokens one briefing may use.
bardAllowance :: Int
bardAllowance =
  200000

-- | The most events one briefing covers; a briefing that would cover more covers the first ones and says so.
eventLimit :: Int
eventLimit =
  200

db :: Engine -> O.Orville a -> IO a
db engine =
  O.runOrville (enginePool engine)

-- | The person's checkpoint of the project (0: never caught up).
checkpointOf :: O.MonadOrville m => HumanId -> ProjectId -> m (Maybe (DB.Entity Checkpoint))
checkpointOf human project =
  O.findFirstEntityBy DB.checkpointTable $
    O.where_ (O.andExpr (O.fieldEquals DB.checkpointHumanField human) (O.fieldEquals DB.checkpointProjectField project))

-- | What a briefing is about: one project, or every project of the person's workspace.
data BardScope
  = OneProject ProjectId
  | AllProjects WorkspaceId

scopeProject :: BardScope -> Maybe ProjectId
scopeProject scope =
  case scope of
    OneProject project -> Just project
    AllProjects _ -> Nothing

-- | The briefings of this scope.
inScope :: BardScope -> Expr.BooleanExpr
inScope scope =
  case scope of
    OneProject project -> O.fieldEquals DB.briefingProjectField (Just project)
    AllProjects _ -> O.fieldIsNull DB.briefingProjectField

-- | The most characters the Bard is given for one briefing: what it is given is never cut after it was chosen.
sourceLimit :: Int
sourceLimit =
  60000

-- | What a briefing of all projects leaves for its own headings and for saying what it left out.
sharedReserve :: Int
sharedReserve =
  3000

-- | The least room one project is given in a briefing of all projects: more projects than fit are left out, and named.
projectMinimum :: Int
projectMinimum =
  6000

{- | One consistent view of the database for everything a briefing captures
(PostgreSQL's REPEATABLE READ: every read sees the same moment, so no state
committed after the event boundary is mixed in). Called outside any other
transaction, as a request is.
-}
snapshot :: O.MonadOrville m => m a -> m a
snapshot action =
  O.localOrvilleState
    (setBeginTransactionExpr (Expr.beginTransaction (Just (Expr.isolationLevel Expr.repeatableRead))))
    (O.withTransaction action)

{- | The person asks for a briefing: a catch-up (no topic), or a focused one;
of one project, or of all their projects. What it covers is captured now, from
one snapshot ('snapshot'). Each project's events are given whole, in order,
for as many as fit; the briefing covers that project up to the last one given,
and anything left out (later events, the end of a long document, projects past
the room there is) is said in what the Bard is given and on the briefing.
-}
askBriefing :: O.MonadOrville m => HumanId -> BardScope -> T.Text -> m (Either T.Text BriefingId)
askBriefing human scope topic
  | T.length topic > 1000 = pure (Left "A topic can be at most 1,000 characters.")
  | otherwise =
      snapshot $ do
        open <-
          O.findFirstEntityBy DB.briefingTable $
            O.where_
              ( O.andExpr
                  (O.andExpr (O.fieldEquals DB.briefingHumanField human) (inScope scope))
                  (O.fieldIn DB.briefingStateField (BriefingQueued :| [BriefingWriting]))
              )
        projects <-
          case scope of
            OneProject project -> maybeToList <$> O.findEntity DB.projectTable project
            AllProjects workspace -> workspaceProjects workspace
        case (open, projects, scope) of
          (Just _, _, _) -> pure (Left "A briefing you asked for is still being prepared; wait for it, or cancel it.")
          (_, [], OneProject _) -> pure (Left "The project no longer exists.")
          (_, [], AllProjects _) -> pure (Left "You have no projects to catch up on.")
          (Nothing, _, _) -> do
            boundary <- currentBoundary
            pending <- traverse (\p -> (,) p <$> outstanding human boundary (DB.entityKey p)) projects
            let
              -- Projects with something new first; the rest keep their order.
              ordered = L.sortOn (\(_, (_, events)) -> L.null events) pending
              room = max 1 ((sourceLimit - sharedReserve) `div` projectMinimum)
              (taken, left) =
                case scope of
                  OneProject _ -> (ordered, [])
                  AllProjects _ -> L.splitAt room ordered
              budget = (sourceLimit - sharedReserve) `div` max 1 (L.length taken)
            captures <- traverse (\(p, (from, events)) -> captured boundary budget p from events) taken
            let
              leftOut =
                [ "Not included at all, for lack of room: "
                    <> T.intercalate ", " [projectName p <> " (" <> number (L.length events) <> " new events)" | (p, (_, events)) <- left]
                    <> ". Nothing of theirs counts as caught up: ask for their own briefing."
                | not (L.null left)
                ]
              omitted = leftOut <> L.concatMap captureOmitted captures
              sources =
                T.unlines $
                  [ "# " <> (case scope of OneProject _ -> "One project"; AllProjects _ -> "All of the person's projects (" <> number (L.length projects) <> ")")
                  , "Captured from Lockstep's records at one moment: up to event " <> number boundary <> ". Links are Lockstep pages the person can open."
                  ]
                    <> (if L.null omitted then [] else "" : "## Not included in this capture" : fmap ("- " <>) omitted)
                    <> L.concatMap (("" :) . captureText) captures
              froms = fmap captureFrom captures
              tos = fmap captureTo captures
            if T.length sources > sourceLimit
              then pure (Left "What there is to tell does not fit in one briefing; ask for a briefing of one project.")
              else do
                key <-
                  DB.entityKey
                    <$> O.insertAndReturnEntity
                      DB.briefingTable
                      Briefing
                        { briefingHuman = human
                        , briefingProject = scopeProject scope
                        , briefingFrom = L.foldl' min boundary froms
                        , briefingTo = L.foldl' max 0 tos
                        , briefingTopic = T.strip topic
                        , briefingSources = sources
                        , briefingState = BriefingQueued
                        , briefingDetail = "Waiting for the Bard."
                        , briefingOutput = Nothing
                        , briefingInvocation = Nothing
                        , briefingFinishedAt = Nothing
                        , briefingOmitted = if L.null omitted then Nothing else Just (T.unlines omitted)
                        }
                for_ captures $ \c -> O.insertEntity DB.briefingCoverTable (BriefingCover key (captureProject c) (captureFrom c) (captureTo c))
                pure (Right key)
 where
  projectName p = Project.projectNameToText (Project.projectName (DB.entity p))

-- | The person's checkpoint of the project, and the events after it up to the boundary (at most one more than 'eventLimit').
outstanding :: O.MonadOrville m => HumanId -> Int64 -> ProjectId -> m (Int64, [ProjectEvent])
outstanding human boundary project = do
  from <- maybe 0 (checkpointSequence . DB.entity) <$> checkpointOf human project
  events <- eventsBetween project from boundary
  pure (from, L.take (eventLimit + 1) events)

-- | What one project's part of a briefing is.
data Capture
  = Capture
  { captureProject :: ProjectId
  , captureFrom :: Int64
  , captureTo :: Int64
  -- ^ the last event given whole (the boundary when every one was)
  , captureText :: [T.Text]
  , captureOmitted :: [T.Text]
  }

{- | One project's part, in at most the budget's characters: its approved
requirements and plan, agreed decisions, state and evidence (each in its own
share, shortened at a line and said so), then as many of its new events as
fit, whole and in order.
-}
captured :: O.MonadOrville m => Int64 -> Int -> DB.Entity Project.Project -> Int64 -> [ProjectEvent] -> m Capture
captured boundary budget p from events = do
  let
    project = DB.entityKey p
    name = Project.projectNameToText (Project.projectName (DB.entity p))
    share n = budget `div` n
  requirements <- approvedRequirements project
  plan <- approvedPlan project
  decisions <- agreedDecisions project
  state <- projectState project
  evidence <- projectEvidence project events
  let
    sections =
      [ section (share 20) "About it" (Just (Common.projectLink project)) (T.lines (Project.projectDescription (DB.entity p)))
      , section (share 8) ("Approved requirements" <> maybe "" (\r -> " (revision " <> maybe "?" number (requirementsNumber (DB.entity r)) <> ")") requirements) (Just (Common.documentsLink project RequirementsSection)) (maybe ["None approved."] (T.lines . requirementsBody . DB.entity) requirements)
      , section (share 8) ("Approved implementation plan" <> maybe "" (\x -> " (revision " <> maybe "?" number (planNumber (DB.entity x)) <> ")") plan) (Just (Common.documentsLink project PlanSection)) (maybe ["None approved."] (planLines . planDocument . DB.entity) plan)
      , section (share 10) "Agreed decisions" (Just (Common.documentsLink project DecisionsSection)) (if L.null decisions then ["None recorded."] else fmap (decisionLine . DB.entity) decisions)
      , section (share 8) "The project now" (Just (Common.projectQueueLink project)) state
      , section (share 10) "Evidence of results (the checks Lockstep ran)" Nothing evidence
      ]
    fixed = L.concatMap fst sections
    fixedOmitted = [name <> ": " <> o | (_, Just o) <- sections]
    heading = "# Project: " <> name <> " (" <> Common.linkText (Common.projectLink project) <> ")"
    -- What is left for the events, after the headings and the line that may say some were left out.
    room = budget - lengthOf (heading : fixed) - 600
    given = fitEvents room (L.take eventLimit events)
    cut = L.length given < L.length events
    to = if cut then maybe from eventSequence (listToMaybe (L.reverse given)) else boundary
    eventsOmitted =
      [ name <> ": " <> number (L.length events - L.length given) <> (if L.length events > eventLimit then " or more" else "") <> " later events, from event " <> maybe "?" (number . eventSequence) (listToMaybe (L.drop (L.length given) events)) <> " on, were not given; this briefing covers " <> name <> " only up to event " <> number to <> ", and they stay outstanding after a check-in."
      | cut
      ]
    text =
      heading
        : ""
        : ("## What happened since the person last caught up (events " <> number (from + 1) <> " to " <> number to <> ")")
        : (if L.null given then [if cut then "(None fitted: see what was not included.)" else "Nothing was recorded since then."] else fmap eventLine given)
          <> ["(More happened after these: this briefing covers only the events listed.)" | cut]
          <> fixed
  pure
    Capture
      { captureProject = project
      , captureFrom = from
      , captureTo = to
      , captureText = text
      , captureOmitted = eventsOmitted <> fixedOmitted
      }
 where
  decisionLine d = "- " <> decisionTitle d <> ": " <> T.take 400 (T.strip (decisionBody d))
  planLines document =
    maybe [] (\s -> [s, ""]) (documentSummary document)
      <> [ "- [" <> unitDocId u <> "] " <> unitDocPhase u <> " / " <> unitDocSubphase u <> ": " <> unitDocTitle u <> ". " <> T.take 400 (unitDocDescription u) <> " Accepted when: " <> T.take 300 (unitDocAcceptance u)
         | u <- documentUnits document
         ]

lengthOf :: [T.Text] -> Int
lengthOf =
  L.sum . fmap ((+ 1) . T.length)

{- | A section in at most the share's characters: its heading (with where it
is in Lockstep), then whole lines (a very long one in pieces) while they fit;
if some did not, it says so, and that is returned to be said again.
-}
section :: Int -> T.Text -> Maybe (B.RelativeURL B.Get) -> [T.Text] -> ([T.Text], Maybe T.Text)
section share title link body =
  let
    heading = "## " <> title <> maybe "" (\l -> " (" <> Common.linkText l <> ")") link
    pieces = L.concatMap (\l -> if T.length l > 1000 then T.chunksOf 1000 l else [l]) body
    (kept, dropped) = fitLines (share - T.length heading - 300) pieces
    note = title <> " was shortened: " <> number dropped <> " of its " <> number (L.length pieces) <> " lines are not included" <> maybe "" (\l -> "; all of it is at " <> Common.linkText l) link <> "."
  in
    ("" : heading : kept <> ["(" <> note <> ")" | dropped > 0], if dropped > 0 then Just note else Nothing)

-- | Whole lines, in order, while they fit (each with its line break); how many did not.
fitLines :: Int -> [T.Text] -> ([T.Text], Int)
fitLines budget =
  go budget []
 where
  go _ kept [] = (L.reverse kept, 0)
  go left kept (l : rest)
    | T.length l + 1 <= left = go (left - T.length l - 1) (l : kept) rest
    | otherwise = (L.reverse kept, 1 + L.length rest)

-- | The first events, in order, whose lines fit the room whole.
fitEvents :: Int -> [ProjectEvent] -> [ProjectEvent]
fitEvents room events =
  L.take (L.length (fst (fitLines room (fmap eventLine events)))) events

-- | An event as the Bard is given it: its number, kind, text and the Lockstep page it is about.
eventLine :: ProjectEvent -> T.Text
eventLine e =
  "- [" <> number (eventSequence e) <> "] " <> eventKindLabel (eventKind e) <> ": " <> eventText e <> " (source: " <> Common.linkText (eventSource e) <> ")"

-- | The Lockstep page an event is about: its run's, else its Work Unit's, else its project's.
eventSource :: ProjectEvent -> B.RelativeURL B.Get
eventSource e =
  case (eventRun e, eventUnit e) of
    (Just run, _) -> Common.runLink (eventProject e) run
    (Nothing, Just unit) -> Common.workUnitLink unit
    (Nothing, Nothing) -> Common.projectLink (eventProject e)

number :: Integral a => a -> T.Text
number n =
  T.pack (show (toInteger n))

-- | The project's state as captured: its Work Units by column, and what waits for a person.
projectState :: O.MonadOrville m => ProjectId -> m [T.Text]
projectState project = do
  units <- O.findEntitiesBy DB.workUnitTable (O.where_ (O.fieldEquals DB.workUnitProjectField project))
  notices <- O.findEntitiesBy DB.noticeTable (O.where_ (O.fieldEquals DB.noticeProjectField project))
  let
    title u = WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity u))
    inColumn c = [title u | u <- units, WorkUnit.workUnitColumn (DB.entity u) == c]
  pure $
    [ "- " <> columnLabel c <> " (" <> number (L.length (inColumn c)) <> "): " <> T.intercalate "; " (L.take 12 (inColumn c))
    | c <- [minBound .. maxBound]
    , not (L.null (inColumn c))
    ]
      <> ["", "Waiting for a person (unresolved Inbox entries; whether each still needs a response is on its page):"]
      <> [ "- " <> noticeTitle n
         | n <- fmap DB.entity notices
         , isNothing (noticeResolvedAt n)
         ]

{- | What Lockstep itself ran for the results the events name and the latest
accepted ones (at most eight runs): each run's page, its Work Unit, its stage,
its result, and every check of its latest attempt with its outcome.
-}
projectEvidence :: O.MonadOrville m => ProjectId -> [ProjectEvent] -> m [T.Text]
projectEvidence project events = do
  units <- O.findEntitiesBy DB.workUnitTable (O.where_ (O.fieldEquals DB.workUnitProjectField project))
  accepted <-
    O.findEntitiesBy DB.runTable $
      O.where_ (O.andExpr (O.fieldEquals DB.runProjectField project) (O.fieldEquals DB.runStageField Accepted))
        <> O.orderBy (O.orderByField DB.runStageSinceField O.descendingOrder)
        <> O.limit 5
  named <- catMaybes <$> traverse (O.findEntity DB.runTable) (L.nub [r | e <- L.reverse events, eventKind e == ResultReady, Just r <- [eventRun e]])
  let
    runs = L.take 8 (L.nubBy (\a b -> DB.entityKey a == DB.entityKey b) (named <> accepted))
    title r = maybe "a Work Unit" (WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity) (L.find ((== E.runUnitId (DB.entity r)) . DB.entityKey) units)
  fmap L.concat . for runs $ \r -> do
    checks <- O.findEntitiesBy DB.checkResultTable (O.where_ (O.fieldEquals DB.checkRunField (DB.entityKey r)))
    let
      run = DB.entity r
      latest = L.foldl' max 0 (fmap (E.checkAttempt . DB.entity) checks)
      result = maybe (maybe "none yet" commitIdText (E.runCandidate run)) commitIdText (E.runAccepted run)
    pure $
      ("- " <> title r <> " (" <> Common.linkText (Common.runLink project (DB.entityKey r)) <> "): " <> stageLabel (E.runStage run) <> "; result " <> result)
        : [ "  - check " <> E.checkName c <> ": " <> E.checkOutcomeText (E.checkOutcome c)
          | c <- fmap DB.entity checks
          , E.checkAttempt c == latest
          ]

-- | The person cancels a briefing they asked for that is not finished.
cancelBriefing :: O.MonadOrville m => HumanId -> BriefingId -> m (Either T.Text ())
cancelBriefing human key =
  O.withTransaction $ do
    found <- lockedBriefing key
    case found of
      Just b
        | briefingHuman (DB.entity b) == human && briefingOpen (briefingState (DB.entity b)) -> do
            now <- liftIO Time.getCurrentTime
            Right ()
              <$ O.updateEntity
                DB.briefingTable
                key
                (DB.entity b) {briefingState = BriefingCancelled, briefingDetail = "Cancelled by you.", briefingFinishedAt = Just now}
      _ -> pure (Left "That briefing cannot be cancelled.")

lockedBriefing :: O.MonadOrville m => BriefingId -> m (Maybe (DB.Entity Briefing))
lockedBriefing key =
  O.findFirstEntityBy DB.briefingTable $
    O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) key)
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

{- | The person acknowledges a complete catch-up briefing of theirs: their
checkpoint of each project it covered moves to that project's cover, unless
it is already there or beyond; a project it did not cover is not moved. A
person's check-ins are taken one at a time (their row's lock): two first
check-ins never both find no checkpoint.
-}
acknowledgeBriefing :: O.MonadOrville m => HumanId -> BardScope -> BriefingId -> m (Either T.Text ())
acknowledgeBriefing human scope key =
  O.withTransaction $ do
    void . O.findFirstEntityBy DB.humanTable $
      O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) human)
        <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)
    found <- O.findEntity DB.briefingTable key
    case fmap DB.entity found of
      Just b
        | briefingHuman b /= human || briefingProject b /= scopeProject scope -> pure (Left "That briefing is not yours here.")
        | briefingState b /= BriefingComplete -> pure (Left "Only a complete briefing can be acknowledged.")
        | not (T.null (briefingTopic b)) -> pure (Left "A focused briefing covers one topic, not everything that changed, so it cannot be acknowledged as caught up.")
        | otherwise -> do
            proven <- coversOf key
            case proven of
              Nothing -> pure (Left legacyRefusal)
              Just covers -> Right () <$ checkIn covers
      Nothing -> pure (Left "That briefing no longer exists.")
 where
  checkIn covers =
    for_ covers $ \(project, to) -> do
      existing <-
        O.findFirstEntityBy DB.checkpointTable $
          O.where_ (O.andExpr (O.fieldEquals DB.checkpointHumanField human) (O.fieldEquals DB.checkpointProjectField project))
            <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)
      case existing of
        Nothing -> O.insertEntity DB.checkpointTable (Checkpoint human project to (Just key))
        Just c
          | checkpointSequence (DB.entity c) >= to -> pure ()
          | otherwise -> O.updateEntity DB.checkpointTable (DB.entityKey c) (DB.entity c) {checkpointSequence = to, checkpointBriefing = Just key}

-- | Why a briefing captured before covers were kept cannot be checked in.
legacyRefusal :: T.Text
legacyRefusal =
  "This briefing was captured before Lockstep recorded which events each briefing was given in full, so it cannot show that nothing was left out. It stays readable, but it cannot be checked in: ask for a fresh briefing."

{- | Each project the briefing covered and its last event given whole, from
its covers; or Nothing for a briefing captured before covers were kept. Such
a briefing's source could have been cut after its boundary was chosen, so
its boundary does not prove what it was given, and it is never used for a
check-in.
-}
coversOf :: O.MonadOrville m => BriefingId -> m (Maybe [(ProjectId, Int64)])
coversOf key = do
  covers <- O.findEntitiesBy DB.briefingCoverTable (O.where_ (O.fieldEquals DB.coverBriefingField key))
  pure $
    case covers of
      [] -> Nothing
      _ -> Just [(coverProject c, coverTo c) | c <- fmap DB.entity covers]

-- | What a project's Bard panel shows one person.
data BardView
  = BardView
  { bardCheckpoint :: Int64
  , bardSince :: [ProjectEvent]
  -- ^ what was recorded after their checkpoint (at most 'eventLimit')
  , bardBriefings :: [DB.Entity Briefing]
  -- ^ theirs, newest first
  }

loadBard :: O.MonadOrville m => HumanId -> ProjectId -> m BardView
loadBard human project = do
  from <- maybe 0 (checkpointSequence . DB.entity) <$> checkpointOf human project
  boundary <- currentBoundary
  since <- eventsBetween project from boundary
  briefings <- briefingsIn human (OneProject project)
  pure (BardView from (L.take eventLimit since) briefings)

briefingsIn :: O.MonadOrville m => HumanId -> BardScope -> m [DB.Entity Briefing]
briefingsIn human scope =
  O.findEntitiesBy DB.briefingTable $
    O.where_ (O.andExpr (O.fieldEquals DB.briefingHumanField human) (inScope scope))
      <> O.orderBy (O.orderByField DB.insertedAtField O.descendingOrder)
      <> O.limit 20

-- | What the Bard of all projects shows one person.
data AllBardView
  = AllBardView
  { allSince :: [(DB.Entity Project.Project, Int)]
  -- ^ each project, with how many events were recorded after their checkpoint there (at most 'eventLimit')
  , allBriefings :: [DB.Entity Briefing]
  -- ^ theirs of all projects, newest first
  }

loadAllBard :: O.MonadOrville m => HumanId -> WorkspaceId -> m AllBardView
loadAllBard human workspace = do
  projects <- workspaceProjects workspace
  boundary <- currentBoundary
  since <- traverse (\p -> (,) p . min eventLimit . L.length . snd <$> outstanding human boundary (DB.entityKey p)) projects
  AllBardView since <$> briefingsIn human (AllProjects workspace)

-- | The person's briefing in this scope, if it is theirs.
briefingOf :: O.MonadOrville m => HumanId -> BardScope -> BriefingId -> m (Maybe (DB.Entity Briefing))
briefingOf human scope key = do
  found <- O.findEntity DB.briefingTable key
  pure $ case found of
    Just b | briefingHuman (DB.entity b) == human && briefingProject (DB.entity b) == scopeProject scope -> Just b
    _ -> Nothing

-- | What a briefing covered of one project, and where the person's checkpoint there is now.
data Covered
  = Covered
  { coveredProject :: ProjectId
  , coveredName :: T.Text
  , coveredFrom :: Int64
  , coveredTo :: Int64
  , coveredCheckpoint :: Int64
  , coveredProven :: Bool
  -- ^ False for a briefing captured before covers were kept: its boundary is shown, but it proves nothing and is never checked in
  }

briefingCovers :: O.MonadOrville m => HumanId -> DB.Entity Briefing -> m [Covered]
briefingCovers human entity = do
  let
    b = DB.entity entity
  proven <- coversOf (DB.entityKey entity)
  let
    covers = fromMaybe [(project, briefingTo b) | Just project <- [briefingProject b]] proven
  for covers $ \(project, to) -> do
    found <- O.findEntity DB.projectTable project
    at <- maybe 0 (checkpointSequence . DB.entity) <$> checkpointOf human project
    stored <- O.findFirstEntityBy DB.briefingCoverTable (O.where_ (O.andExpr (O.fieldEquals DB.coverBriefingField (DB.entityKey entity)) (O.fieldEquals DB.coverProjectField project)))
    pure
      Covered
        { coveredProject = project
        , coveredName = maybe "A project that no longer exists" (Project.projectNameToText . Project.projectName . DB.entity) found
        , coveredFrom = maybe (briefingFrom b) (coverFrom . DB.entity) stored
        , coveredTo = to
        , coveredCheckpoint = at
        , coveredProven = isJust proven
        }

-- The worker ----------------------------------------------------------------------------

{- | After a stop: a briefing being written when Lockstep stopped is not
completed (its invocation was settled by 'Lockstep.Engine.recoverRuns'), and
is never written again by itself. Queued ones, never sent, stay queued.
-}
recoverBard :: Engine -> IO ()
recoverBard engine = do
  now <- Time.getCurrentTime
  db engine $ do
    writing <- O.findEntitiesBy DB.briefingTable (O.where_ (O.fieldEquals DB.briefingStateField BriefingWriting))
    for_ writing $ \b ->
      O.updateEntity
        DB.briefingTable
        (DB.entityKey b)
        (DB.entity b)
          { briefingState = BriefingFailed
          , briefingDetail = "Lockstep stopped while this was being written. Nothing is written again by itself: ask again."
          , briefingFinishedAt = Just now
          }

{- | Writes queued briefings, one at a time for the installation, checking
every two seconds; it also settles a Bard invocation left open that it is not
writing. Whether it is writing is decided as the settlement starts, with the
worker's slot held (a worker started, or ending, meanwhile waits for it): an
invocation a worker of this loop owns is never settled from under it, however
the loop's earlier look saw it. One whose end cannot be confirmed stays open,
and so no other Bard is admitted.
-}
runBard :: Engine -> IO ()
runBard engine = do
  writing <- newMVar Nothing
  let
    loop = do
      busy <- readMVar writing
      found <- trySync (db engine nextQueued)
      case (busy, found) of
        (_, Left e) -> engineLog engine ("bard: " <> T.pack (show e))
        (Nothing, Right (Just b)) -> start (DB.entityKey b)
        _ -> pure ()
      modifyMVar_ writing $ \current -> do
        when (isNothing current) $ do
          settled <- trySync settleLeft
          case settled of
            Left e -> engineLog engine ("bard: " <> T.pack (show e))
            Right () -> pure ()
        pure current
      threadDelay 2000000
      loop
    start key =
      modifyMVar_ writing $ \current ->
        case current of
          Just _ -> pure current
          Nothing -> Just <$> Async.async (writeOnce engine key `finally` modifyMVar_ writing (const (pure Nothing)))
    -- The thread is ended and waited for: it does not outlive the service's database pool.
    stopAll = do
      running <- readMVar writing
      for_ running Async.cancel
  loop `finally` stopAll
 where
  nextQueued =
    O.findFirstEntityBy DB.briefingTable $
      O.where_ (O.fieldEquals DB.briefingStateField BriefingQueued)
        <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)
  settleLeft = do
    open <-
      db engine . O.findEntitiesBy DB.invocationTable . O.where_ $
        O.andExpr (O.fieldEquals E.roleField Bard) (O.fieldIn E.invocationStateField (E.InvocationRunning :| [E.InvocationUnsettled]))
    for_ open (void . settleOpen engine)

-- | Sets a queued briefing's detail (why it waits).
waitingBecause :: Engine -> BriefingId -> T.Text -> IO ()
waitingBecause engine key reason =
  db engine . O.withTransaction $ do
    found <- lockedBriefing key
    for_ found $ \b ->
      when (briefingState (DB.entity b) == BriefingQueued && briefingDetail (DB.entity b) /= reason) $
        O.updateEntity DB.briefingTable key (DB.entity b) {briefingDetail = reason}

finishBriefing :: Engine -> BriefingId -> (Briefing -> Briefing) -> IO ()
finishBriefing engine key change = do
  now <- Time.getCurrentTime
  db engine . O.withTransaction $ do
    found <- lockedBriefing key
    for_ found $ \b ->
      when (briefingOpen (briefingState (DB.entity b))) $
        O.updateEntity DB.briefingTable key ((change (DB.entity b)) {briefingFinishedAt = Just now})

-- | The Bard's own lock: one admission at a time, so one Bard invocation at most.
lockBard :: O.MonadOrville m => m ()
lockBard =
  O.executeVoid O.SelectQuery (RawSql.fromString "SELECT pg_advisory_xact_lock(4380002)")

-- | One attempt at a queued briefing: it waits (saying why) until admitted, then is written.
writeOnce :: Engine -> BriefingId -> IO ()
writeOnce engine key = do
  found <- db engine (O.findEntity DB.briefingTable key)
  limit <- db engine installationLimit
  case (found, limit) of
    (Just b, Just l) | briefingState (DB.entity b) == BriefingQueued -> do
      gate <- db engine (gateNow (engineState engine) (DB.entity l))
      case gate of
        Open -> admitAndWrite engine key (DB.entity b)
        closed -> waitingBecause engine key (waitingText (GateClosed closed))
    _ -> pure ()

admitAndWrite :: Engine -> BriefingId -> Briefing -> IO ()
admitAndWrite engine key briefing = do
  {- A project's briefing: its workspace, its Engineer's configuration and
  its Skills. One of all projects: the person's workspace, the installation's
  configuration and Skills (no one project's Engineer speaks for all). -}
  context <-
    db engine $ case briefingProject briefing of
      Just project -> do
        found <- O.findEntity DB.projectTable project
        engineer <- engineerOf project
        instructions <- instructionsOf project Bard
        pure (fmap (\p -> (Project.projectWorkspaceId (DB.entity p), fmap DB.entity engineer, instructions)) found)
      Nothing -> do
        found <- O.findFirstEntityBy DB.workspaceTable (O.where_ (O.fieldEquals DB.workspaceOwnerField (briefingHuman briefing)))
        instructions <- installationInstructions Bard
        pure (fmap (\w -> (DB.entityKey w, Nothing, instructions)) found)
  main <- db engine mainAccount
  case (context, main, noFiles) of
    (Just (workspace, engineer, instructions), Just account, Just view) -> do
      setting <- db engine (effectiveSetting workspace)
      accounts <- db engine providerAccounts
      exchange <- newSubmissionKey
      let
        skills = instructionsText instructions
        roles = effectiveRoles setting accounts engineer (DB.entityKey account)
        config = L.find ((== Bard) . S.configRole) roles
        model = maybe (E.settingModel setting) S.configModel config
        effort = maybe (E.settingEffort setting) S.configEffort config
        accountKey = maybe (DB.entityKey account) S.configAccount config
        options = config >>= S.configOptions
        added = instructionsAdded skills (fromMaybe noOptions options)
        record =
          E.Invocation
            { E.invocationRunId = Nothing
            , E.invocationRole = Bard
            , E.invocationAttempt = 0
            , E.invocationContract = Nothing
            , E.invocationExchange = exchange
            , E.invocationModel = model
            , E.invocationState = E.InvocationRunning
            , E.invocationOutcome = E.OutcomeRunning
            , E.invocationDetail = ""
            , E.invocationInputTokens = Nothing
            , E.invocationOutputTokens = Nothing
            , E.invocationCacheWriteTokens = Nothing
            , E.invocationCacheReadTokens = Nothing
            , E.invocationAnswer = Nothing
            , E.invocationFinishedAt = Nothing
            , E.invocationAccount = Just accountKey
            , E.invocationEffort = effort
            , E.invocationSlot = Nothing
            , E.invocationLease = Nothing
            , E.invocationReported = Just E.UsageNone
            , E.invocationReserved = 0
            , E.invocationPlaceStopped = Nothing
            , E.invocationMessage = Nothing
            , E.invocationRuntime = Nothing
            , E.invocationProvider = ClaudeCode
            , E.invocationOptions = options
            , E.invocationBudgetMicros = Nothing
            , E.invocationCostMicros = Nothing
            , E.invocationInstructions = if T.null added then Nothing else Just added
            }
      -- Checked again and routed as a reply is ('Lockstep.Conversation.prepareChecked'): the same fallback policy.
      chosen <- case maybe [] (configurationProblems accounts) config of
        problems@(_ : _) -> pure (Left (T.unwords problems <> " Change it in Settings, Model configuration."))
        [] -> chooseAccount engine accountKey (config >>= S.configFallback) model
      admitted <- case chosen of
        Left reason -> pure (Left reason)
        Right (sendOn, note) ->
          {- Locks taken in the order a reply's admission takes them: folder
          authorization first ('lockFolders': a folder change is published
          either before this decision, so the gate sees it draining, or after
          the invocation is recorded, so publication sees it running), then the
          Bard's own lock, the briefing, the account and the installation's gate. -}
          db engine . O.withTransaction $ do
            lockFolders
            lockBard
            current <- lockedBriefing key
            open <-
              O.findFirstEntityBy DB.invocationTable . O.where_ $
                O.andExpr (O.fieldEquals E.roleField Bard) (O.fieldIn E.invocationStateField (E.InvocationRunning :| [E.InvocationUnsettled]))
            case (fmap (briefingState . DB.entity) current, open) of
              (Just BriefingQueued, Nothing) -> do
                got <- admitGated (engineState engine) sendOn bardAllowance record {E.invocationDetail = note}
                case got of
                  Left reason -> pure (Left reason)
                  Right invocation -> do
                    for_ current $ \b ->
                      O.updateEntity DB.briefingTable key (DB.entity b) {briefingState = BriefingWriting, briefingDetail = "", briefingInvocation = Just (DB.entityKey invocation)}
                    pure (Right (Just invocation))
              (Just BriefingQueued, Just _) -> pure (Left "Waiting: the Bard is writing another briefing.")
              _ -> pure (Right Nothing)
      case admitted of
        Left reason -> waitingBecause engine key reason
        Right Nothing -> pure ()
        Right (Just invocation) -> do
          reached (engineMachinery engine) Machinery.BardAdmitted
          write engine key briefing view (model, effort, skills) invocation
    _ -> finishBriefing engine key (\b -> b {briefingState = BriefingFailed, briefingDetail = "The project or its provider account no longer exists."})

-- | The model call, its settlement (usage recorded whatever follows), then the briefing published.
write :: Engine -> BriefingId -> Briefing -> CommitView -> (Model, Maybe Effort, T.Text) -> DB.Entity E.Invocation -> IO ()
write engine key briefing view (model, effort, skills) invocation = do
  let
    timeout = 900
    request =
      RoleRequest
        { requestExchange = E.invocationExchangeOf (DB.entity invocation)
        , requestModel = model
        , requestEffort = effort
        , requestOptions = fromMaybe noOptions (E.invocationOptions (DB.entity invocation))
        , requestBudgetMicros = E.invocationBudgetMicros (DB.entity invocation)
        , requestTools = []
        , requestSchema = jsonSchema bardAnswerSchema
        , requestSystem = bardSystem
        , requestInstructions = skills
        , requestPrompt = bardPrompt briefing
        , requestTimeoutSeconds = timeout
        }
    -- What it reserved of its account's allowance (nothing without one): it is not let use more, as no other activity is.
    reserved = fromIntegral (E.invocationReserved (DB.entity invocation)) :: Int
    overReserved usage = reserved > 0 && maybe 0 usageTotal usage > reserved
    over usage = maybe 0 usageTotal usage > bardAllowance || overReserved usage
    shouldCancel usage = do
      now <- db engine (O.findEntity DB.briefingTable key)
      pure (maybe True ((== BriefingCancelled) . briefingState . DB.entity) now || over usage)
  result <- converse (engineMachinery engine) view request shouldCancel
  now <- Time.getCurrentTime
  let
    usage = reportedUsage (roleUsage result)
    complete = reportedComplete (roleUsage result)
    account = E.invocationAccount (DB.entity invocation)
    raw =
      case roleEnding result of
        RoleAnswered value -> Just value
        _ -> Nothing
    (outcome, detail) =
      case roleEnding result of
        RoleIntegration diagnostic (Just d) -> (E.OutcomeUnsettled, diagnostic <> "\n" <> d)
        RoleUnsettled d -> (E.OutcomeUnsettled, d)
        _ | Just d <- costOverrun (DB.entity invocation) (roleCostMicros result) -> (E.OutcomeOverLimit, d)
        _
          | overReserved usage ->
              ( E.OutcomeOverLimit
              , "It reported more usage ("
                  <> number (maybe 0 usageTotal usage)
                  <> " tokens) than the "
                  <> number reserved
                  <> " it reserved of the account's allowance, so it was cancelled and its answer is not used; what it used past that is recorded as reported."
              )
        _ | over usage -> (E.OutcomeOverLimit, "It used more than the briefing's " <> number bardAllowance <> " tokens, so it was cancelled.")
        RoleAnswered _ | not complete -> (E.OutcomeUsageUnknown, "The provider did not report the briefing's whole usage, so it was not used.")
        RoleAnswered _ -> (E.OutcomeAnswered, "")
        RoleMalformed d -> (E.OutcomeMalformed, d)
        RoleCancelled -> (E.OutcomeCancelled, "Cancelled.")
        RoleTimedOut -> (E.OutcomeTimedOut, "The Bard did not finish within " <> number (timeout `div` 60 :: Int) <> " minutes.")
        RoleUncertain d -> (E.OutcomeUncertain, d)
        RoleIntegration d Nothing -> (E.OutcomeFailed, d)
        RoleFailed d -> (E.OutcomeFailed, d)
    limited = outcome == E.OutcomeFailed && rateLimited detail
    signedOut = outcome == E.OutcomeFailed && signInRequired detail
  db engine . O.withTransaction $ do
    for_ account lockAccount
    O.updateEntity DB.invocationTable (DB.entityKey invocation) $
      (withUsage usage (DB.entity invocation))
        { E.invocationState = if outcome == E.OutcomeUnsettled then E.InvocationUnsettled else E.InvocationSettled
        , E.invocationOutcome = storedOutcome (roleEnding result) outcome
        , -- What admission noted (a fallback, and why) is kept first.
          E.invocationDetail = T.unlines (L.filter (not . T.null) [E.invocationDetail (DB.entity invocation)] <> (detail : "" : "Activity:" : roleActivity result))
        , E.invocationAnswer = TE.decodeUtf8With lenientDecode . LBS.toStrict . Aeson.encode <$> raw
        , E.invocationFinishedAt = if outcome == E.OutcomeUnsettled then Nothing else Just now
        , E.invocationReported = Just (E.usageReportOf (roleUsage result))
        , E.invocationCostMicros = roleCostMicros result
        }
    recordIntegrationIncident account (roleEnding result)
    when signedOut (for_ account recordSignInNeeded)
    case account of
      Just _ | signedOut -> pure ()
      Just a | limited -> void (recordProviderLimit a detail)
      Just a | outcome `L.elem` [E.OutcomeAnswered, E.OutcomeMalformed] -> clearProviderLimit a
      _ -> pure ()
  case (outcome, raw) of
    (E.OutcomeAnswered, Just value) ->
      case FA.decode bardAnswerSchema (Aeson.encode value) of
        Left problem -> finishBriefing engine key (\b -> b {briefingState = BriefingFailed, briefingDetail = "The briefing does not have the required shape: " <> T.pack problem})
        Right answer -> finishBriefing engine key (\b -> b {briefingState = BriefingComplete, briefingDetail = "", briefingOutput = Just (bardText (answer :: BardAnswer))})
    (E.OutcomeUnsettled, _) -> finishBriefing engine key (\b -> b {briefingState = BriefingFailed, briefingDetail = "Lockstep could not confirm that the model call ended: " <> detail <> " Nothing new is sent to the provider until it can."})
    _ -> finishBriefing engine key (\b -> b {briefingState = BriefingFailed, briefingDetail = if T.null detail then "The Bard could not write the briefing." else T.take 600 detail})

{- | The Bard reads no files: it is given no tools, and a read it asked for
anyway is refused before anything is read. The view names no repository.
-}
noFiles :: Maybe CommitView
noFiles =
  fmap
    ( \commit ->
        CommitView
          { viewRepository = ""
          , viewCommit = commit
          , viewAuthorized = pure (Left "The Bard reads no files: it writes only from what it was given.")
          }
    )
    (commitIdFromText (T.replicate 40 "0"))

bardSystem :: T.Text
bardSystem =
  T.unlines
    [ "You are the Bard of Lockstep: you teach a person who is returning to a software project (or to all of theirs) what changed while they were away, why it matters, what they can try or review, and what still needs their decision."
    , "You are given a capture of Lockstep's records: the events recorded since the person last caught up, numbered, and for each project its approved requirements and plan, its agreed decisions, its state and the checks Lockstep ran for its results, when the capture was made. Write only from it. Never invent events, results, decisions or confidence; if something is unclear or missing in the capture, say so plainly."
    , "If the capture says something was not included, tell the person what was left out and that it is still outstanding. Cite sources with the Lockstep links given, exactly as given; invent no links."
    , "Name Work Units and result revisions exactly as given. Explain in plain language for someone who may not read code. The capture describes the moment it was made, not now: do not claim it is the live state."
    , "You change nothing: you cannot answer questions for the person, accept work, start work or acknowledge anything. Answer only with the structured output."
    ]

bardPrompt :: Briefing -> T.Text
bardPrompt briefing =
  T.unlines $
    [briefingSources briefing]
      <> ( if T.null (briefingTopic briefing)
             then ["## What to write", "A catch-up briefing covering the events above."]
             else ["## What to write", "A focused briefing on this topic, from the capture above:", briefingTopic briefing]
         )
