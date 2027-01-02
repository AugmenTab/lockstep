{-# LANGUAGE TypeFamilies #-}

{- | Talking to a project's Engineer (R4): the project's pages with the
conversation beside them (about the project, a Work Unit, or a result under
review), and what a person does there: send a message, ask for a plan, cancel
or resend a reply, and record what the Engineer proposed as requirements, a
decision or a Work Unit. Nothing is sent to the provider from a request: the
reply waits for the conversation worker ("Lockstep.Conversation").
-}
module Lockstep.Routes.Conversation
  ( ProjectTalk (..)
  , projectTalk
  , UnitTalk (..)
  , unitTalk
  , ReviewTalk (..)
  , reviewTalk
  , TalkPost (..)
  , talkPost
  ) where

import Beeline.Routing qualified as R
import Brigid.HTML.Elements qualified as E
import Brigid.Types qualified as B
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O

import Lockstep.Components.Conversation (Dock (..), conversationDock)
import Lockstep.Components.Page (Active (..))
import Lockstep.Components.Pages (ProjectTab (..), projectPageFrom)
import Lockstep.Conversation (ThreadView (..), cancelReply, convertMessage, loadThread, newSubmissionKey, readableReply, sendAgain, sendMessage, threadOf)
import Lockstep.Data.Conversation (Asked (..), Author (..), Basis (..), Message (..), Proposal (..), ProposalKind (..), Thread (..), emptyBasis)
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as Eng
import Lockstep.Data.Identity (identityValidator)
import Lockstep.Data.Planning (Plan (planNumber), Requirements (..))
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession)
import Lockstep.Kernel.Identity (MessageId (..), ProjectId, RunId, WorkUnitId)
import Lockstep.Kernel.Schedule qualified as Schedule
import Lockstep.Planning (ProposedUnit (..), addProposedUnits, approvedPlan, approvedRequirements, captureRequirements, planDraft, recordDecision, reviewedQueue)
import Lockstep.Projects (ProjectView (..))
import Lockstep.Routes.Common (DocSection (..), TalkAction (..))
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Engineering (reviewContext)
import Lockstep.Routes.Respond (PageResponses, Respond, formHandler, installation, notFound, ownerHandler, ownerPageDocked, redirect, viewName, withProject)
import Lockstep.Runs (projectRuns, runEvidence)
import Lockstep.Session (Owner (..))
import Lockstep.Types (Lockstep)
import Lockstep.Validation qualified as V
import Lockstep.WorkQueue (Queue (..), findOwnedUnit)

-- Pages ---------------------------------------------------------------------------

newtype ProjectTalk
  = ProjectTalk {projectTalkProject :: ProjectId}

projectTalk :: R.Router r => R.Builder r ProjectTalk ProjectTalk
projectTalk =
  Common.projectTalkPath ProjectTalk projectTalkProject

instance Orb.HasHandler ProjectTalk where
  type HandlerResponses ProjectTalk = PageResponses
  type HandlerPermissionAction ProjectTalk = OwnerSession
  type HandlerMonad ProjectTalk = Lockstep

  routeHandler =
    ownerHandler "Talk.Project" $ \req owner ->
      withProject owner (projectTalkProject (Orb.reqRoute req)) $ \view ->
        talkPage Orb.return200 owner view ProjectThread Nothing

newtype UnitTalk
  = UnitTalk {unitTalkUnit :: WorkUnitId}

unitTalk :: R.Router r => R.Builder r UnitTalk UnitTalk
unitTalk =
  Common.unitTalkPath UnitTalk unitTalkUnit

instance Orb.HasHandler UnitTalk where
  type HandlerResponses UnitTalk = PageResponses
  type HandlerPermissionAction UnitTalk = OwnerSession
  type HandlerMonad UnitTalk = Lockstep

  routeHandler =
    ownerHandler "Talk.Unit" $ \req owner -> do
      let
        unit = unitTalkUnit (Orb.reqRoute req)
      owned <- findOwnedUnit (DB.entityKey (ownerWorkspace owner)) unit
      case owned of
        Nothing -> notFound owner
        Just (project, _) ->
          withProject owner (DB.entityKey project) $ \view ->
            talkPage Orb.return200 owner view (UnitThread unit) Nothing

data ReviewTalk
  = ReviewTalk
  { reviewTalkProject :: ProjectId
  , reviewTalkRun :: RunId
  }

reviewTalk :: R.Router r => R.Builder r ReviewTalk ReviewTalk
reviewTalk =
  Common.reviewTalkPath ReviewTalk reviewTalkProject reviewTalkRun

instance Orb.HasHandler ReviewTalk where
  type HandlerResponses ReviewTalk = PageResponses
  type HandlerPermissionAction ReviewTalk = OwnerSession
  type HandlerMonad ReviewTalk = Lockstep

  routeHandler =
    ownerHandler "Talk.Review" $ \req owner -> do
      let
        route = Orb.reqRoute req
      withProject owner (reviewTalkProject route) $ \view -> do
        found <- runEvidence (reviewTalkProject route) (reviewTalkRun route)
        case found of
          Nothing -> notFound owner
          Just _ -> do
            thread <- threadOfRun (reviewTalkProject route) (reviewTalkRun route)
            either (const (notFound owner)) (\t -> talkPage Orb.return200 owner view t Nothing) thread

-- | The review thread of a run of this project.
threadOfRun :: ProjectId -> RunId -> Lockstep (Either T.Text Thread)
threadOfRun project run = do
  found <- O.findEntity DB.runTable run
  case found of
    Just r -> threadOf project (Just (runUnit r)) (Just run)
    Nothing -> pure (Left (T.pack "That result is not this project's."))
 where
  runUnit =
    Eng.runUnitId . DB.entity

-- | The thread's page (the Overview, the queue, or the result) with the conversation beside it.
talkPage :: (E.HTML -> Respond) -> Owner -> ProjectView -> Thread -> Maybe (Bool, T.Text) -> Respond
talkPage status owner view thread message = do
  let
    project = DB.entityKey (viewProject view)
    unitTitle u =
      maybe (T.pack "A Work Unit") (WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity) (L.find ((== u) . DB.entityKey) (queueUnits (viewQueue view)))
  (tab, focus, close) <-
    case thread of
      ProjectThread -> do
        found <- installation
        pure (OverviewTab found, T.pack "Project conversation", Common.projectLink project)
      UnitThread u -> do
        found <- installation
        pure (QueueTab found, T.pack "Work Unit · " <> unitTitle u, Common.workUnitLink u)
      ReviewThread u r -> do
        runs <- projectRuns project
        evidence <- runEvidence project r
        context <- reviewContext owner project evidence
        pure (ReviewTab runs evidence context, T.pack "Review · " <> unitTitle u, Common.runLink project r)
  ThreadView messages <- loadThread project thread
  submission <- liftIO newSubmissionKey
  requirements <- approvedRequirements project
  plan <- approvedPlan project
  draft <- planDraft project
  let
    dock =
      Dock
        { dockProject = project
        , dockProjectName = viewName view
        , dockThread = thread
        , dockFocus = focus
        , dockLink = threadLink project thread
        , dockClose = close
        , dockCaptured = [(key, index) | unit <- queueUnits (viewQueue view), WorkUnit.ConversationSource _ key index <- [WorkUnit.workUnitSource (DB.entity unit)]]
        , dockMessages = messages
        , dockSubmission = submission
        , dockNow =
            emptyBasis
              { basisRequirements = requirementsNumber . DB.entity =<< requirements
              , basisPlan = planNumber . DB.entity =<< plan
              }
        , dockMessage = message
        , dockPaused = Engineer.engineerIntent (DB.entity (viewEngineer view)) == Schedule.Paused
        , dockIntentRevision = Engineer.engineerIntentRevision (DB.entity (viewEngineer view))
        , dockQueueRevision = let Project.QueueRevision n = queueRevision (viewQueue view) in n
        , dockDraft = draft
        }
  status
    =<< ownerPageDocked
      owner
      (ActiveProject project)
      (viewName view)
      [T.pack "Projects", viewName view, T.pack "Talk to Engineer"]
      Nothing
      (Just (conversationDock dock))
      (projectPageFrom (threadLink project thread) Nothing view tab Nothing)

threadLink :: ProjectId -> Thread -> B.RelativeURL B.Get
threadLink project thread =
  case thread of
    ProjectThread -> Common.projectTalkLink project
    UnitThread u -> Common.unitTalkLink u
    ReviewThread _ r -> Common.reviewTalkLink project r

-- Changes -------------------------------------------------------------------------

data TalkPost
  = TalkPost
  { talkProject :: ProjectId
  , talkAction :: TalkAction
  }

talkPost :: R.Router r => R.Builder r TalkPost TalkPost
talkPost =
  Common.talkPath TalkPost talkProject talkAction

data TalkForm
  = TalkForm
  { formUnit :: Maybe WorkUnitId
  , formIntent :: Maybe Int32
  , formQueue :: Maybe Int32
  , formResume :: T.Text
  , formRun :: Maybe RunId
  , formBody :: T.Text
  , formSubmission :: T.Text
  , formMessage :: Maybe MessageId
  , formProposal :: Maybe Int
  , formTitle :: T.Text
  , formAcceptance :: T.Text
  }

instance Orb.HasHandler TalkPost where
  type HandlerRequestBody TalkPost = TalkForm
  type HandlerResponses TalkPost = PageResponses
  type HandlerPermissionAction TalkPost = OwnerSession
  type HandlerMonad TalkPost = Lockstep

  routeHandler =
    formHandler
      "Talk.Change"
      ( TalkForm
          <$> V.optional F.unitField identityValidator
          <*> V.optional F.revisionField V.integral
          <*> V.optional F.queueRevisionField V.integral
          <*> V.optionalText F.confirmField
          <*> V.optional F.runField identityValidator
          <*> V.optionalText F.bodyField
          <*> V.optionalText F.submissionField
          <*> V.optional F.messageField identityValidator
          <*> V.optional F.proposalField V.integral
          <*> V.optionalText F.titleField
          <*> V.optionalText F.acceptanceField
      )
      $ \req owner -> do
        let
          route = Orb.reqRoute req
          form = Orb.reqBody req
          project = talkProject route
          human = DB.entityKey (ownerHuman owner)
        withProject owner project $ \view -> do
          found <- threadOf project (formUnit form) (formRun form)
          case found of
            Left reason -> talkPage Orb.return409 owner view ProjectThread (Just (True, reason))
            Right thread -> do
              let
                back = threadLink project thread
                -- The Work Unit as the person reviewed it in the form.
                formUnit' index = ProposedUnit index (formTitle form) (formBody form) (formAcceptance form)
                refused reason = withProject owner project $ \fresh -> talkPage Orb.return409 owner fresh thread (Just (True, reason))
                -- The message acted on, only of this thread.
                withMessage act =
                  case formMessage form of
                    Nothing -> refused (T.pack "That message is not part of this conversation.")
                    Just key -> do
                      m <- O.findEntity DB.messageTable key
                      case m of
                        Just e | messageProjectId (DB.entity e) == project && messageThread (DB.entity e) == thread -> readableReply e >>= act key . DB.entity
                        _ -> refused (T.pack "That message is not part of this conversation.")
                proposalOf m =
                  case formProposal form of
                    Just i | i >= 0 -> listToMaybe (L.drop i (messageProposals m))
                    _ -> Nothing
                addUnits key start units = do
                  result <- O.withTransaction $ do
                    current <- if start then reviewedQueue project (formIntent form) (formQueue form) (formResume form == T.pack "resume") else pure True
                    if current then addProposedUnits human project key start units else pure (Left (T.pack "Queue or Engineer intent changed. Review before starting."))
                  case result of
                    Left reason -> refused reason
                    Right [] -> redirect (Common.projectQueueLink project)
                    Right skipped ->
                      withProject owner project $ \fresh -> talkPage Orb.return200 owner fresh thread (Just (False, T.pack "Added the remaining Work Units. Already added: " <> T.intercalate (T.pack ", ") skipped))
                addOne start key m =
                  case (messageAuthor m, formProposal form, proposalOf m) of
                    (HumanAuthor _, Nothing, _) -> addUnits key start [formUnit' Nothing]
                    (EngineerAuthor, Just i, Just p) | proposalKind p == ProposeWork -> addUnits key start [formUnit' (Just (fromIntegral i))]
                    _ -> refused (T.pack "That message does not contain the selected Work Unit proposal.")
                outcome :: B.RelativeURL B.Get -> Either T.Text a -> Respond
                outcome go =
                  either refused (const (redirect go))
              case talkAction route of
                SendAction ->
                  outcome back =<< sendMessage human project thread AskedDiscussion (formBody form) (formSubmission form)
                AskPlanAction ->
                  let
                    ask guidance = outcome (Common.projectTalkLink project) =<< sendMessage human project ProjectThread AskedPlan guidance (formSubmission form)
                  in
                    case formMessage form of
                      Nothing -> ask (formBody form)
                      Just _ -> withMessage (\key m -> outcome (Common.projectTalkLink project) =<< convertMessage human project key m (formSubmission form))
                CancelReplyAction ->
                  withMessage (\key _ -> outcome back =<< cancelReply project key)
                SendAgainAction ->
                  withMessage (\key _ -> outcome back =<< sendAgain project key)
                CaptureRequirementAction ->
                  withMessage $ \key m ->
                    let
                      (title, text) =
                        case proposalOf m of
                          Just p | proposalKind p == ProposeRequirement -> (proposalTitle p, proposalText p)
                          _ -> (if T.null (T.strip (formTitle form)) then T.pack "From the conversation" else formTitle form, messageBody m)
                    in
                      outcome (Common.documentsLink project RequirementsSection) =<< captureRequirements human project key title text
                CaptureDecisionAction ->
                  withMessage $ \key m ->
                    case proposalOf m of
                      Just p | proposalKind p == ProposeDecision -> outcome (Common.documentsLink project DecisionsSection) =<< recordDecision human project (proposalTitle p) (proposalText p) (Just key) Nothing
                      _ -> refused (T.pack "That proposal is not a decision.")
                AddWorkAction -> withMessage (addOne False)
                AddStartWorkAction -> withMessage (addOne True)
                AddAllWorkAction -> withMessage (\key m -> addUnits key False (proposedWork m))
                AddAllStartWorkAction ->
                  withMessage $ \key m -> addUnits key True (proposedWork m)

-- | Every Work Unit a reply proposed, in its order.
proposedWork :: Message -> [ProposedUnit]
proposedWork m =
  [ ProposedUnit (Just i) (proposalTitle p) (proposalText p) (fromMaybe T.empty (proposalAcceptance p))
  | (i, p) <- L.zip [0 ..] (messageProposals m)
  , proposalKind p == ProposeWork
  ]

listToMaybe :: [a] -> Maybe a
listToMaybe xs =
  case xs of
    x : _ -> Just x
    [] -> Nothing
