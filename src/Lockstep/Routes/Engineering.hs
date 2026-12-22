{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeFamilies #-}

{- | Engineering, as a person drives it: Start the Engineer on the project's
first eligible Ready Work Unit, Pause or Stop it, answer it and resume, see
the runs and their evidence, download a run's artifact, and accept
technically accepted work into Done or send it back with a correction.

Every action is checked again on the server by the Supervisor's own rules
("Lockstep.Engine"); a refused one shows the page again with the reason.
-}
module Lockstep.Routes.Engineering
  ( EngineeringPost (..)
  , engineeringPost
  , EveryonePost (..)
  , everyonePost
  , PriorityPost (..)
  , priorityPost
  , EngineerConfigurationPost (..)
  , engineerConfigurationPost
  , UnitActionPost (..)
  , unitActionPost
  , ProjectReview (..)
  , projectReview
  , RunGet (..)
  , runGet
  , RunArtifact (..)
  , runArtifact
  , WorkDecisionPost (..)
  , workDecisionPost
  , reviewContext
  , reviewResponse
  ) where

import Beeline.Routing qualified as R
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Render.ByteString (renderLazyHTML)
import Brigid.Types qualified as B
import Control.Exception (IOException, try)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BS8
import Data.ByteString.Lazy qualified as LBS
import Data.CaseInsensitive qualified as CI
import Data.Char qualified as Char
import Data.List qualified as L
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time qualified as Time
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O

import Lockstep.Capacity (configurationProblems, configureDefaults, effectiveRoles, mainAccount, providerAccounts)
import Lockstep.Components.Attributes (classes)
import Lockstep.Components.Page (Active (..))
import Lockstep.Components.Pages (ProjectTab (..), projectPage, projectPageFrom)
import Lockstep.Components.Review (ReviewContext (..))
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as Eng
import Lockstep.Data.Identity (identityValidator)
import Lockstep.Data.Notice (episodeFromText)
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Database qualified as DB
import Lockstep.Engine
  ( Decided (..)
  , UsageConsent (..)
  , acceptWork
  , approveRevision
  , attentionRunOf
  , cancelUnit
  , controlEngineer
  , correctWork
  , effectiveSetting
  , movePriority
  , pauseAll
  , resumeAll
  , resumeRun
  , retryUnit
  , stopQuestion
  )
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession, mkOwnerSession)
import Lockstep.Kernel.Engineering (Role (..))
import Lockstep.Kernel.GitBasis (CommitId, commitIdFromText)
import Lockstep.Kernel.Identity (ProjectId, RunId, WorkUnitId (..))
import Lockstep.Kernel.Schedule (Allocation (..))
import Lockstep.Kernel.Schedule qualified as Schedule
import Lockstep.Projects (ProjectView (..), loadProject)
import Lockstep.Review (loadResult, reviewable)
import Lockstep.Routes.Common (EngineeringAction (..), EveryoneAction (..), PriorityMove (..), UnitAction (..), WorkDecision (..))
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Overrides (RoleFields, defaultValidator, roleFieldsValidator, roleOverrides, wholeNumber)
import Lockstep.Routes.Respond (PageResponses, Respond, engineerSettings, formHandler, installation, notFound, ownerHandler, ownerPage, redirect, stateDirectory, viewName, withProject)
import Lockstep.Runs (RunEvidence (..), RunSummary (..), artifactPath, projectRuns, runArtifactOf, runEvidence, sha256Hex)
import Lockstep.Session (Owner (..))
import Lockstep.Types (Lockstep)
import Lockstep.Validation qualified as V
import Lockstep.WorkQueue (Queue (..), findOwnedUnit)

-- Start, Stop, Pause, Resume ----------------------------------------------------

data EngineeringPost
  = EngineeringPost
  { engineeringProject :: ProjectId
  , engineeringAction :: EngineeringAction
  }

engineeringPost :: R.Router r => R.Builder r EngineeringPost EngineeringPost
engineeringPost =
  Common.engineeringPath EngineeringPost engineeringProject engineeringAction

{- | The person's answer (Resume only), the run an answer, approval or stop is
about and the Contract revision an approval is about, as the page showed them,
and whether the person authorizes a new allowance although some of the run's
usage is unknown (Resume and Approve).
-}
data EngineeringForm
  = EngineeringForm
  { formIntentRevision :: Maybe Int32
  , formAnswer :: T.Text
  , formShownRun :: Maybe RunId
  , formShownRevision :: Maybe Int32
  , formRenewUsage :: Bool
  , formEpisode :: Maybe Time.UTCTime
  -- ^ when the question answered began, as the page showed it
  , formReturn :: T.Text
  -- ^ the originating page, matched against routes owned by the server
  }

instance Orb.HasHandler EngineeringPost where
  type HandlerRequestBody EngineeringPost = EngineeringForm
  type HandlerResponses EngineeringPost = PageResponses
  type HandlerPermissionAction EngineeringPost = OwnerSession
  type HandlerMonad EngineeringPost = Lockstep

  routeHandler =
    formHandler
      "Engineering.Action"
      ( EngineeringForm
          <$> V.optional F.revisionField V.integral
          <*> V.optionalText F.answerField
          <*> V.optional F.runField identityValidator
          <*> V.optional F.contractRevisionField V.integral
          <*> V.checkbox F.renewUsageField
          <*> V.optional F.episodeField (V.text `V.chain` V.eitherValidator episodeFromText)
          <*> V.optionalText F.returnField
      )
      $ \req owner -> do
        let
          route = Orb.reqRoute req
          body = Orb.reqBody req
          project = engineeringProject route
          consent = if formRenewUsage body then AuthorizeDespiteUnknown else KeepUsageGate
          human = DB.entityKey (ownerHuman owner)
          workspace = DB.entityKey (ownerWorkspace owner)
          outdated = T.pack "This run is not waiting for you now (the page was out of date). Look at it again, then decide."
          -- Only a run of this project that waits for the person (R2-B8): a stale page changes nothing.
          waiting act = do
            found <- attentionRunOf project (formShownRun body)
            maybe (pure (Left outdated)) (act . DB.entityKey) found
        withProject owner project $ \view -> do
          let
            control intent = maybe (pure (Left outdated)) (\revision -> controlEngineer human project (Just revision) intent) (formIntentRevision body)
            start
              | Repository.repositorySetup (DB.entity (viewRepository view)) == Repository.SetupReady = control Schedule.Running
              | otherwise = pure (Left (T.pack "The repository must be ready before the Engineer can start."))
          outcome <-
            case engineeringAction route of
              StartAction -> start
              ContinueAction -> start
              PauseAction -> control Schedule.Paused
              StopAction -> control Schedule.Idle
              StopRunAction ->
                case (formShownRun body, formEpisode body) of
                  (Just key, Just episode) -> stopQuestion project key episode
                  _ -> pure (Left outdated)
              ResumeAction ->
                case (formShownRun body, formIntentRevision body, formEpisode body) of
                  (Just _, Just revision, Just episode) -> waiting (\run -> resumeRun workspace human run revision episode (formAnswer body) consent)
                  _ -> pure (Left outdated)
              ApproveAction ->
                case (formShownRun body, formShownRevision body, formIntentRevision body, formEpisode body) of
                  (Just _, Just shown, Just revision, Just episode) -> waiting (\run -> approveRevision workspace human run revision episode shown consent)
                  _ -> pure (Left (T.pack "The revision you approved is not the one waiting now (the page was out of date). Look at the run again, then decide."))
          case outcome of
            Right () -> redirect (controlDestination view (formReturn body))
            Left reason -> withProject owner project $ \fresh ->
              controlRefusal (controlDestination view (formReturn body)) Orb.return409 owner fresh reason

-- Never redirect to a submitted URL. Only select a known local destination.
controlDestination :: ProjectView -> T.Text -> B.RelativeURL B.Get
controlDestination view origin
  | origin == T.pack "inbox" = Common.inboxLink
  | otherwise =
      fromMaybe (Common.projectLink project) $
        L.find
          ((== origin) . Common.linkText)
          ( [Common.engineersLink, Common.projectQueueLink project, Common.projectReviewLink project, Common.projectSettingsLink project, Common.projectTalkLink project, Common.bardLink project]
              <> fmap (Common.documentsLink project) [minBound .. maxBound]
              <> fmap (Common.unitTalkLink . DB.entityKey) (queueUnits (viewQueue view))
              <> maybe [] (runLinks . DB.entityKey . summaryRun) (viewRun view)
          )
 where
  runLinks key = [Common.runLink project key, Common.reviewTalkLink project key]
  project = DB.entityKey (viewProject view)

overviewWith :: (E.HTML -> Respond) -> Owner -> ProjectView -> T.Text -> Respond
overviewWith status owner view = controlRefusal (Common.projectLink (DB.entityKey (viewProject view))) status owner view

controlRefusal :: B.RelativeURL B.Get -> (E.HTML -> Respond) -> Owner -> ProjectView -> T.Text -> Respond
controlRefusal origin status owner view reason = do
  found <- installation
  let
    queueOrigins = Common.projectQueueLink (DB.entityKey (viewProject view)) : fmap (Common.unitTalkLink . DB.entityKey) (queueUnits (viewQueue view))
    tab = if L.any ((== Common.linkText origin) . Common.linkText) queueOrigins then QueueTab found else OverviewTab found
  status
    =<< ownerPage
      owner
      (ActiveProject (DB.entityKey (viewProject view)))
      (viewName view)
      [T.pack "Projects", viewName view]
      Nothing
      (projectPageFrom origin (Just reason) view tab (Just (True, reason)))

-- Every Engineer ------------------------------------------------------------------

newtype EveryonePost
  = EveryonePost {everyoneAction :: EveryoneAction}

everyonePost :: R.Router r => R.Builder r EveryonePost EveryonePost
everyonePost =
  Common.everyonePath EveryonePost everyoneAction

instance Orb.HasHandler EveryonePost where
  type HandlerRequestBody EveryonePost = ()
  type HandlerResponses EveryonePost = PageResponses
  type HandlerPermissionAction EveryonePost = OwnerSession
  type HandlerMonad EveryonePost = Lockstep

  routeHandler =
    formHandler "Engineering.Everyone" (V.valid ()) $ \req owner -> do
      let
        human = DB.entityKey (ownerHuman owner)
      case everyoneAction (Orb.reqRoute req) of
        PauseAllAction -> pauseAll human
        ResumeAllAction -> resumeAll human
      redirect Common.engineersLink

data PriorityPost
  = PriorityPost
  { priorityProject :: ProjectId
  , priorityMove :: PriorityMove
  }

priorityPost :: R.Router r => R.Builder r PriorityPost PriorityPost
priorityPost =
  Common.priorityPath PriorityPost priorityProject priorityMove

instance Orb.HasHandler PriorityPost where
  type HandlerRequestBody PriorityPost = ()
  type HandlerResponses PriorityPost = PageResponses
  type HandlerPermissionAction PriorityPost = OwnerSession
  type HandlerMonad PriorityPost = Lockstep

  routeHandler =
    formHandler "Engineering.Priority" (V.valid ()) $ \req owner -> do
      let
        route = Orb.reqRoute req
      withProject owner (priorityProject route) $ \_ -> do
        movePriority (priorityProject route) (priorityMove route == PriorityUp)
        redirect Common.engineersLink

-- One Engineer's configuration ------------------------------------------------------

newtype EngineerConfigurationPost
  = EngineerConfigurationPost {configurationProject :: ProjectId}

engineerConfigurationPost :: R.Router r => R.Builder r EngineerConfigurationPost EngineerConfigurationPost
engineerConfigurationPost =
  Common.engineerConfigurationPath EngineerConfigurationPost configurationProject

-- | Each activity's model, and the development VM's size, as typed.
data EngineerForm
  = EngineerForm
  { engineerDefault :: RoleFields
  , engineerRoles :: RoleFields
  , engineerCpus :: T.Text
  , engineerMemory :: T.Text
  , engineerDisk :: T.Text
  }

instance Orb.HasHandler EngineerConfigurationPost where
  type HandlerRequestBody EngineerConfigurationPost = EngineerForm
  type HandlerResponses EngineerConfigurationPost = PageResponses
  type HandlerPermissionAction EngineerConfigurationPost = OwnerSession
  type HandlerMonad EngineerConfigurationPost = Lockstep

  routeHandler =
    formHandler
      "Engineering.Configuration"
      ( EngineerForm
          <$> defaultValidator
          <*> roleFieldsValidator
          <*> V.optionalText F.cpusField
          <*> V.optionalText F.memoryField
          <*> V.optionalText F.diskField
      )
      $ \req owner -> do
        let
          project = configurationProject (Orb.reqRoute req)
          form = Orb.reqBody req
        withProject owner project $ \view -> do
          accounts <- providerAccounts
          main <- mainAccount
          setting <- effectiveSetting (DB.entityKey (ownerWorkspace owner))
          let
            engineer = DB.entity (viewEngineer view)
            checked = do
              defaults <- roleOverrides (fmap DB.entityKey accounts) (engineerDefault form)
              (overrides, size) <- (,) <$> roleOverrides (fmap DB.entityKey accounts) (engineerRoles form) <*> ownSize form
              -- Each activity as this Engineer's next run would get it: its provider must offer what it asks for.
              case L.concatMap (configurationProblems accounts) (maybe [] (effectiveRoles setting accounts (Just engineer {Engineer.engineerDefaults = defaults, Engineer.engineerOverrides = overrides}) . DB.entityKey) main) of
                [] -> Right (defaults, overrides, size)
                problems -> Left (T.unwords problems)
          case checked of
            Right (defaults, overrides, size) -> do
              configureDefaults project defaults overrides size
              redirect (Common.projectSettingsLink project)
            Left reason -> do
              inherited <- engineerSettings owner
              Orb.return422
                =<< ownerPage
                  owner
                  (ActiveProject project)
                  (viewName view)
                  [T.pack "Projects", viewName view]
                  Nothing
                  (projectPage view (SettingsTab inherited) (Just (True, reason)))

-- | The development VM's own size: all three given, or none.
ownSize :: EngineerForm -> Either T.Text (Maybe Allocation)
ownSize form
  | L.all (T.null . T.strip) [engineerCpus form, engineerMemory form, engineerDisk form] = Right Nothing
  | otherwise = do
      size <-
        Allocation
          <$> wholeNumber "Development VM CPUs" 1 8 (engineerCpus form)
          <*> wholeNumber "Development VM memory" 1024 16384 (engineerMemory form)
          <*> wholeNumber "Development VM disk" 8 256 (engineerDisk form)
      pure (Just size)

-- One Work Unit ------------------------------------------------------------------------

data UnitActionPost
  = UnitActionPost
  { unitActionUnit :: WorkUnitId
  , unitActionChoice :: UnitAction
  }

unitActionPost :: R.Router r => R.Builder r UnitActionPost UnitActionPost
unitActionPost =
  Common.unitActionPath UnitActionPost unitActionUnit unitActionChoice

instance Orb.HasHandler UnitActionPost where
  type HandlerRequestBody UnitActionPost = ()
  type HandlerResponses UnitActionPost = PageResponses
  type HandlerPermissionAction UnitActionPost = OwnerSession
  type HandlerMonad UnitActionPost = Lockstep

  routeHandler =
    formHandler "Engineering.Unit" (V.valid ()) $ \req owner -> do
      let
        route = Orb.reqRoute req
        unit = unitActionUnit route
      owned <- findOwnedUnit (DB.entityKey (ownerWorkspace owner)) unit
      case owned of
        Nothing -> notFound owner
        Just (project, _) -> do
          outcome <-
            case unitActionChoice route of
              CancelUnitAction -> cancelUnit unit
              RetryUnitAction -> retryUnit unit
          case outcome of
            Right () -> redirect (Common.projectQueueLink (DB.entityKey project))
            Left reason -> withProject owner (DB.entityKey project) $ \view -> overviewWith Orb.return409 owner view reason

-- Review & delivery ---------------------------------------------------------------

newtype ProjectReview
  = ProjectReview {reviewProject :: ProjectId}

projectReview :: R.Router r => R.Builder r ProjectReview ProjectReview
projectReview =
  Common.projectReviewPath ProjectReview reviewProject

instance Orb.HasHandler ProjectReview where
  type HandlerResponses ProjectReview = PageResponses
  type HandlerPermissionAction ProjectReview = OwnerSession
  type HandlerMonad ProjectReview = Lockstep

  routeHandler =
    ownerHandler "Engineering.Review" $ \req owner ->
      reviewResponse Orb.return200 owner (reviewProject (Orb.reqRoute req)) Nothing Nothing

data RunGet
  = RunGet
  { runGetProject :: ProjectId
  , runGetRun :: RunId
  }

runGet :: R.Router r => R.Builder r RunGet RunGet
runGet =
  Common.runPath RunGet runGetProject runGetRun

instance Orb.HasHandler RunGet where
  type HandlerResponses RunGet = PageResponses
  type HandlerPermissionAction RunGet = OwnerSession
  type HandlerMonad RunGet = Lockstep

  routeHandler =
    ownerHandler "Engineering.Run" $ \req owner -> do
      let
        route = Orb.reqRoute req
      reviewResponse Orb.return200 owner (runGetProject route) (Just (runGetRun route)) Nothing

{- | The runs, and the chosen run's evidence (the newest when none is
chosen); a run of another project is not found.
-}
reviewResponse :: (E.HTML -> Respond) -> Owner -> ProjectId -> Maybe RunId -> Maybe (Bool, T.Text) -> Respond
reviewResponse status owner project chosen message =
  withProject owner project $ \view -> do
    runs <- projectRuns project
    let
      shown =
        case (chosen, runs) of
          (Just key, _) -> Just key
          (Nothing, newest : _) -> Just (DB.entityKey (summaryRun newest))
          (Nothing, []) -> Nothing
    found <- traverse (runEvidence project) shown
    case found of
      Just Nothing -> notFound owner
      _ -> do
        context <- reviewContext owner project (join found)
        status
          =<< ownerPage
            owner
            (ActiveProject project)
            (viewName view)
            [T.pack "Projects", viewName view, T.pack "Review & delivery"]
            Nothing
            (projectPage view (ReviewTab runs (join found) context) message)

{- | What the run's page shows beside its evidence: its result to review, the
results waiting, its deliveries, the Contract it was verified against and the
Reviewer's last answer.
-}
reviewContext :: Owner -> ProjectId -> Maybe RunEvidence -> Lockstep ReviewContext
reviewContext owner project found = do
  let
    run = fmap (summaryRun . evidenceSummary) found
  result <- maybe (pure Nothing) (loadResult (DB.entityKey (ownerHuman owner)) project . DB.entityKey) run
  waiting <- reviewable project
  deliveries <-
    maybe
      (pure [])
      ( \r ->
          O.findEntitiesBy DB.deliveryTable $
            O.where_ (O.fieldEquals DB.deliveryRunField (DB.entityKey r))
              <> O.orderBy (O.orderByField DB.insertedAtField O.descendingOrder)
      )
      run
  let
    contract = fmap Eng.contractBody . listToMaybe . L.reverse . evidenceContracts =<< found
    reviewer =
      listToMaybe
        . L.reverse
        $ [ answer
          | i <- maybe [] evidenceInvocations found
          , Eng.invocationRole i == Reviewer
          , Eng.invocationOutcome i == Eng.OutcomeAnswered
          , Just answer <- [Eng.invocationAnswer i]
          ]
  pure
    ReviewContext
      { contextResult = result
      , contextWaiting = waiting
      , contextDeliveries = deliveries
      , contextContract = contract
      , contextReviewer = reviewer
      , contextArtifact = evidenceArtifact =<< found
      }

-- Accepting or correcting -------------------------------------------------------

data WorkDecisionPost
  = WorkDecisionPost
  { decisionUnit :: WorkUnitId
  , decisionChoice :: WorkDecision
  }

workDecisionPost :: R.Router r => R.Builder r WorkDecisionPost WorkDecisionPost
workDecisionPost =
  Common.workDecisionPath WorkDecisionPost decisionUnit decisionChoice

-- | The result a decision is about (the run and its result revision), and a correction's text.
data DecisionForm
  = DecisionForm
  { formRun :: RunId
  , formResult :: CommitId
  , formCorrection :: T.Text
  }

instance Orb.HasHandler WorkDecisionPost where
  type HandlerRequestBody WorkDecisionPost = DecisionForm
  type HandlerResponses WorkDecisionPost = PageResponses
  type HandlerPermissionAction WorkDecisionPost = OwnerSession
  type HandlerMonad WorkDecisionPost = Lockstep

  routeHandler =
    formHandler
      "Engineering.Decision"
      ( DecisionForm
          <$> V.required F.runField identityValidator
          <*> V.required F.resultField (V.text `V.chain` V.maybeValidator commitIdFromText (T.pack "Not a result revision."))
          <*> V.optionalText F.correctionField
      )
      $ \req owner -> do
        let
          route = Orb.reqRoute req
          body = Orb.reqBody req
          unit = decisionUnit route
          result = Decided (formRun body) (formResult body)
        owned <- findOwnedUnit (DB.entityKey (ownerWorkspace owner)) unit
        case owned of
          Nothing -> notFound owner
          Just (project, _) -> do
            outcome <-
              case decisionChoice route of
                AcceptDecision -> acceptWork (DB.entityKey (ownerHuman owner)) unit result
                CorrectDecision -> correctWork (DB.entityKey (ownerHuman owner)) unit result (formCorrection body)
            case outcome of
              Right () -> redirect (Common.projectQueueLink (DB.entityKey project))
              Left reason -> reviewResponse Orb.return409 owner (DB.entityKey project) Nothing (Just (True, reason))

-- The artifact ---------------------------------------------------------------------

data RunArtifact
  = RunArtifact
  { artifactProject :: ProjectId
  , artifactRun :: RunId
  }

runArtifact :: R.Router r => R.Builder r RunArtifact RunArtifact
runArtifact =
  Common.runArtifactPath RunArtifact artifactProject artifactRun

type ArtifactResponses =
  '[ Orb.Response200 LBS.ByteString
   , Orb.Response303 Orb.NoContent
   , Orb.Response404 E.HTML
   , Orb.Response500 Orb.InternalServerError
   ]

instance Orb.HasHandler RunArtifact where
  type HandlerResponses RunArtifact = ArtifactResponses
  type HandlerPermissionAction RunArtifact = OwnerSession
  type HandlerMonad RunArtifact = Lockstep

  routeHandler =
    Orb.Handler
      { Orb.handlerId = "Engineering.Artifact"
      , Orb.requestBody = Orb.EmptyRequestBody
      , Orb.requestQuery = Orb.EmptyRequestQuery
      , Orb.requestHeaders = Orb.EmptyRequestHeaders
      , Orb.handlerResponseBodies =
          Orb.responseBodies
            . Orb.addResponseBody200 (BS8.pack "application/octet-stream") id
            . Orb.addResponseBody303 Orb.textPlain (const mempty)
            . Orb.addResponseBody404 Orb.textHtml renderLazyHTML
            . Orb.addResponseSchema500 Orb.internalServerErrorSchema
            $ Orb.noResponseBodies
      , Orb.mkPermissionAction = mkOwnerSession
      , Orb.handleRequest = \req owner -> do
          let
            route = Orb.reqRoute req
          view <- loadProject (DB.entityKey (ownerWorkspace owner)) (artifactProject route)
          found <- maybe (pure Nothing) (const (O.findEntity DB.runTable (artifactRun route))) view
          directory <- stateDirectory
          recorded <-
            case found of
              Just r | Eng.runProjectId (DB.entity r) == artifactProject route -> runArtifactOf r
              _ -> pure Nothing
          case recorded of
            Just artifact
              | Just path <- artifactPath directory (Eng.artifactRunId artifact) (Eng.artifactSha256 artifact) -> do
                  bytes <- liftIO (try (BS.readFile path))
                  case bytes of
                    -- Served only while they are still the bytes that verification built (R2-B4).
                    Right content
                      | sha256Hex content == Eng.artifactSha256 artifact ->
                          Orb.return200WithHeaders
                            [(CI.mk (BS8.pack "Content-Disposition"), TE.encodeUtf8 (T.pack "attachment; filename=\"" <> safeName (Eng.artifactName artifact) <> T.pack "\""))]
                            (LBS.fromStrict content)
                    Right _ -> Orb.return404 =<< missing owner
                    Left (_ :: IOException) -> Orb.return404 =<< missing owner
            _ -> Orb.return404 =<< missing owner
      }

-- | The file name, in the characters a header can carry as they are.
safeName :: T.Text -> T.Text
safeName name =
  let
    kept = T.filter (\c -> Char.isAsciiLower c || Char.isAsciiUpper c || Char.isDigit c || c `L.elem` ['.', '-', '_']) name
  in
    if T.null kept then T.pack "artifact" else kept

-- | No such artifact: the run has none, it is gone, or the run is not the owner's.
missing :: Owner -> Lockstep E.HTML
missing owner =
  ownerPage
    owner
    ActiveNone
    (T.pack "Not found")
    [T.pack "Not found"]
    Nothing
    [ E.div
        [classes "head"]
        [ E.div
            []
            [ E.h1 [] [E.text (T.pack "No artifact")]
            , E.p [] [E.text (T.pack "This run has no artifact, it is no longer kept, or it is not part of your workspace.")]
            ]
        ]
    ]
