{-# LANGUAGE TypeFamilies #-}

{- | The Requirements & plan tab (R4): its sections, and every change a person
makes to the project's requirements, decisions and plan. Each change is
checked again by "Lockstep.Planning" in a transaction with the project
locked; a refused one shows the section again with the reason.
-}
module Lockstep.Routes.Planning
  ( DocumentsGet (..)
  , documentsGet
  , PlanningPost (..)
  , planningPost
  , documentsPage
  ) where

import Beeline.Routing qualified as R
import Brigid.HTML.Elements qualified as E
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O

import Lockstep.Capacity (EngineerState (..), Installation (..), ScheduleView (..))
import Lockstep.Components.Capacity (decisionText, skippedText)
import Lockstep.Components.Page (Active (..))
import Lockstep.Components.Pages (ProjectTab (..), projectPage)
import Lockstep.Conversation (newSubmissionKey)
import Lockstep.Data.Identity (identityValidator)
import Lockstep.Data.Planning (ApprovalMode (..), DependencyDoc (..), DependencyKindDoc (..), PlanUnitDoc (..))
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession)
import Lockstep.Kernel.Identity (DecisionId (..), PlanId (..), ProjectId, RequirementsId (..), WorkUnitId (..), parseIdentity)
import Lockstep.Planning
  ( approvePlan
  , approveRequirements
  , discardPlan
  , discardRequirements
  , importPlan
  , loadDocuments
  , maxRequirementsLength
  , rebasePlan
  , recordDecision
  , removePlanUnit
  , reviewedQueue
  , savePlanUnit
  , saveRequirements
  , startPlanDraft
  , startStaged
  , withdrawDecision
  )
import Lockstep.Projects (ProjectView (..))
import Lockstep.Routes.Common (DocSection (..), PlanningAction (..))
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Respond (PageResponses, Respond, installation, ownerHandler, ownerPage, readSizedForm, redirect, viewName, withProject)
import Lockstep.Session (Owner (..))
import Lockstep.Types (Lockstep)
import Lockstep.Validation qualified as V

data DocumentsGet
  = DocumentsGet
  { documentsProject :: ProjectId
  , documentsSection :: DocSection
  }

documentsGet :: R.Router r => R.Builder r DocumentsGet DocumentsGet
documentsGet =
  Common.documentsPath DocumentsGet documentsProject documentsSection

instance Orb.HasHandler DocumentsGet where
  type HandlerResponses DocumentsGet = PageResponses
  type HandlerPermissionAction DocumentsGet = OwnerSession
  type HandlerMonad DocumentsGet = Lockstep

  routeHandler =
    ownerHandler "Planning.Documents" $ \req owner ->
      let
        route = Orb.reqRoute req
      in
        withProject owner (documentsProject route) $ \view ->
          documentsPage Orb.return200 owner view (documentsSection route) Nothing

-- | The tab's section, with the result of a change when there is one.
documentsPage :: (E.HTML -> Respond) -> Owner -> ProjectView -> DocSection -> Maybe (Bool, T.Text) -> Respond
documentsPage status owner view section message = do
  docs <- loadDocuments (DB.entityKey (viewProject view))
  found <- installation
  let
    implications = case found >>= L.find ((== DB.entityKey (viewProject view)) . DB.entityKey . stateProject) . viewEngineers . installationSchedule of
      Nothing -> [T.pack "Schedule unavailable. Check capacity before starting."]
      Just state -> decisionText state : (maybe [] pure (stateIncident state) <> skippedText state)
  submission <- liftIO newSubmissionKey
  status
    =<< ownerPage
      owner
      (ActiveProject (DB.entityKey (viewProject view)))
      (viewName view)
      [T.pack "Projects", viewName view, T.pack "Requirements & plan"]
      Nothing
      (projectPage view (DocumentsTab docs section submission implications) message)

data PlanningPost
  = PlanningPost
  { planningProject :: ProjectId
  , planningAction :: PlanningAction
  }

planningPost :: R.Router r => R.Builder r PlanningPost PlanningPost
planningPost =
  Common.planningPath PlanningPost planningProject planningAction

-- | Every field a planning form sends; each action reads the ones it needs.
data PlanningForm
  = PlanningForm
  { formIntent :: Maybe Int32
  , formUnits :: [WorkUnitId]
  , formResume :: T.Text
  , formQueue :: Maybe Int32
  , formDraft :: Maybe T.Text
  , formEdits :: Maybe Int32
  , formBody :: T.Text
  , formFileName :: T.Text
  , formTitle :: T.Text
  , formDecision :: Maybe T.Text
  , formSupersedes :: Maybe T.Text
  , formIndex :: Maybe Int
  , formUnitKey :: T.Text
  , formPhase :: T.Text
  , formSubphase :: T.Text
  , formDescription :: T.Text
  , formAcceptance :: T.Text
  , formRequires :: [T.Text]
  , formRequiresApproval :: [T.Text]
  , formShownRequirements :: Maybe Int32
  , formShownDecisions :: [T.Text]
  }

instance Orb.HasHandler PlanningPost where
  type HandlerRequestBody PlanningPost = Orb.NoRequestBody
  type HandlerResponses PlanningPost = PageResponses
  type HandlerPermissionAction PlanningPost = OwnerSession
  type HandlerMonad PlanningPost = Lockstep

  routeHandler =
    ownerHandler "Planning.Change" $ \req owner -> do
      let
        route = Orb.reqRoute req
        action = planningAction route
        -- Four UTF-8 bytes per character, percent-encoded, plus form metadata.
        documentBudget = Just (12 * maxRequirementsLength + 4096)
        budget = case action of
          SaveRequirementsAction -> documentBudget
          ApproveRequirementsAction -> documentBudget
          _ -> Nothing
      readSizedForm budget planningForm $ \form ->
        withProject owner (planningProject route) $ \view ->
          change owner view action form

planningForm :: V.Validator Orb.Form PlanningForm
planningForm =
  PlanningForm
    <$> V.optional F.revisionField V.integral
    <*> V.withDefault [] (V.optional F.unitField (V.list identityValidator))
    <*> V.optionalText F.confirmField
    <*> V.optional F.queueRevisionField V.integral
    <*> V.optional F.draftField V.text
    <*> V.optional F.editsField V.integral
    <*> V.optionalText F.bodyField
    <*> V.optionalText F.fileNameField
    <*> V.optionalText F.titleField
    <*> V.optional F.decisionField V.text
    <*> V.optional F.supersedesField V.text
    <*> V.optional F.indexField V.integral
    <*> V.optionalText F.unitKeyField
    <*> V.optionalText F.phaseField
    <*> V.optionalText F.subphaseField
    <*> V.optionalText F.descriptionField
    <*> V.optionalText F.acceptanceField
    <*> V.withDefault [] (V.optional F.requiresField (V.list V.text))
    <*> V.withDefault [] (V.optional F.requiresApprovalField (V.list V.text))
    <*> V.optional F.shownRequirementsField V.integral
    <*> V.withDefault [] (V.optional F.shownDecisionField (V.list V.text))

stale :: T.Text
stale =
  T.pack "This page was out of date. Look at it again, then make your change."

sectionOf :: PlanningAction -> DocSection
sectionOf action =
  case action of
    SaveRequirementsAction -> RequirementsSection
    ApproveRequirementsAction -> RequirementsSection
    DiscardRequirementsAction -> RequirementsSection
    RecordDecisionAction -> DecisionsSection
    WithdrawDecisionAction -> DecisionsSection
    _ -> PlanSection

change :: Owner -> ProjectView -> PlanningAction -> PlanningForm -> Respond
change owner view action form = do
  outcome <- O.withTransaction $ do
    valid <- if action `L.elem` [ApproveStartAction, StartStagedAction, ApprovePlanAction] then reviewedQueue project (formIntent form) (formQueue form) (action == ApprovePlanAction || formResume form == T.pack "resume") else pure True
    if valid then perform action else pure (Left stale)
  case outcome of
    Right () ->
      redirect $
        if action == ApproveStartAction
          then Common.projectLink project
          else Common.documentsLink project (sectionOf action)
    Left reason -> withProject owner project $ \fresh -> documentsPage Orb.return409 owner fresh (sectionOf action) (Just (True, reason))
 where
  project = DB.entityKey (viewProject view)
  human = DB.entityKey (ownerHuman owner)
  -- The draft as the page showed it.
  shown :: (T.Text -> Maybe k) -> Maybe (k, Int32)
  shown parse = do
    key <- parse =<< formDraft form
    edits <- formEdits form
    pure (key, edits)
  withShown :: (T.Text -> Maybe k) -> ((k, Int32) -> Lockstep (Either T.Text a)) -> Lockstep (Either T.Text ())
  withShown parse act =
    maybe (pure (Left stale)) (fmap void . act) (shown parse)
  source =
    if T.null (T.strip (formFileName form)) then T.pack "Written in Lockstep" else T.pack "Imported from " <> T.take 200 (formFileName form)
  -- Native form submission expands textarea line breaks to CRLF.
  submittedRequirements = T.replace (T.pack "\r\n") (T.pack "\n") (formBody form)
  perform a =
    case a of
      SaveRequirementsAction ->
        void <$> saveRequirements human project (shown parseIdentity) submittedRequirements source
      ApproveRequirementsAction ->
        withShown parseIdentity $ \(key, edits) -> do
          -- What the page shows is what is approved: its text is saved first.
          saved <- saveRequirements human project (Just (key, edits)) submittedRequirements source
          case saved of
            Left reason -> pure (Left reason)
            Right _ -> approveRequirements human project key (edits + 1)
      DiscardRequirementsAction ->
        withShown parseIdentity (uncurry (discardRequirements project))
      RecordDecisionAction ->
        let
          -- Blank: a new decision, replacing none.
          supersedes = parseIdentity . T.strip =<< formSupersedes form
        in
          void <$> recordDecision human project (formTitle form) (formBody form) Nothing supersedes
      WithdrawDecisionAction ->
        maybe (pure (Left stale)) (withdrawDecision human project) (parseIdentity =<< formDecision form)
      StartPlanAction ->
        void <$> startPlanDraft human project
      SavePlanUnitAction ->
        withShown parseIdentity (\(key, edits) -> savePlanUnit project key edits (formIndex form) unitDoc)
      RemovePlanUnitAction ->
        case formIndex form of
          Just index -> withShown parseIdentity (\(key, edits) -> removePlanUnit project key edits index)
          Nothing -> pure (Left stale)
      ImportPlanAction ->
        void <$> importPlan human project (if T.null (T.strip (formFileName form)) then T.pack "pasted JSON" else T.take 200 (formFileName form)) (formBody form)
      RebasePlanAction ->
        -- Exactly the requirements revision and the decisions the page showed, or nothing.
        case traverse parseIdentity (formShownDecisions form) of
          Nothing -> pure (Left stale)
          Just decisions' -> withShown parseIdentity (\(key, edits) -> rebasePlan project key edits (formShownRequirements form) decisions')
      ApprovePlanAction ->
        withShown parseIdentity (\(key, edits) -> approvePlan human project key edits ApproveQueue)
      StartStagedAction -> startStaged human project (formDraft form >>= parseIdentity) (formUnits form)
      ApproveStartAction ->
        withShown parseIdentity (\(key, edits) -> approvePlan human project key edits ApproveStart)
      DiscardPlanAction ->
        withShown parseIdentity (uncurry (discardPlan human project))
  unitDoc =
    PlanUnitDoc
      { unitDocId = T.strip (formUnitKey form)
      , unitDocPhase = T.strip (formPhase form)
      , unitDocSubphase = T.strip (formSubphase form)
      , unitDocTitle = T.strip (formTitle form)
      , unitDocDescription = T.strip (formDescription form)
      , unitDocAcceptance = T.strip (formAcceptance form)
      , unitDocDependencies =
          -- A unit chosen as both needs a person's acceptance (the stronger one).
          [DependencyDoc k HumanDoc | k <- L.nub (formRequiresApproval form)]
            <> [DependencyDoc k TechnicalDoc | k <- L.nub (formRequires form), k `L.notElem` formRequiresApproval form]
      }
