{-# LANGUAGE TypeFamilies #-}

{- | Creating a project (guided or direct), the project's pages, its
configuration editor and repository setup recovery.

Creating a project records it, its Engineer and its repository, and asks for
access to the chosen folder; it starts no engineering. The repository is
prepared in the background once the folder is available (see
"Lockstep.Projects").
-}
module Lockstep.Routes.Projects
  ( NewProject (..)
  , newProject
  , NewProjectMode (..)
  , newProjectMode
  , SetupGet (..)
  , setupGet
  , SetupPost (..)
  , setupPost
  , ProjectOverview (..)
  , projectOverview
  , ProjectQueue (..)
  , projectQueue
  , ProjectSettings (..)
  , projectSettings
  , ConfigurationGet (..)
  , configurationGet
  , ConfigurationPost (..)
  , configurationPost
  , RepositoryRetry (..)
  , repositoryRetry
  , RepositoryWrite (..)
  , repositoryWrite
  , RepositoryVersionControl (..)
  , repositoryVersionControl
  ) where

import Beeline.Routing qualified as R
import Brigid.HTML.Elements qualified as E
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified

import Lockstep.Components.Page (Active (..))
import Lockstep.Components.Pages (ProjectTab (..), projectPage)
import Lockstep.Components.Setup (SetupTarget (..), setupPage)
import Lockstep.Data.Engineering qualified as Eng
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.Workspace qualified as Workspace
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession)
import Lockstep.Kernel.Engineering (Stage (..), stageActive)
import Lockstep.Kernel.Identity (ProjectId)
import Lockstep.Projects (CreateRefusal (..), ProjectView (..), allowVersionControl, changeRepository, createProject, retrySetup, saveConfiguration, setRepositoryWrite)
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Respond (PageResponses, Respond, engineerSettings, formHandler, hostHome, installation, ownerHandler, ownerPage, redirect, stateDirectory, viewName, withProject)
import Lockstep.Runs (RunSummary (..))
import Lockstep.Session (Owner (..))
import Lockstep.Settings (saveGeneral)
import Lockstep.Setup
  ( SetupAction (..)
  , SetupDraft (..)
  , SetupMode (..)
  , SetupSubmission (..)
  , completeSetup
  , draftConfiguration
  , draftFromProject
  , emptyDraft
  , setupSubmissionValidator
  , stepProblem
  )
import Lockstep.Types (Lockstep)
import Lockstep.Validation qualified as V

-- New project ------------------------------------------------------------------

data NewProject = NewProject

newProject :: R.Router r => R.Builder r NewProject NewProject
newProject =
  Common.newProjectPath NewProject

instance Orb.HasHandler NewProject where
  type HandlerResponses NewProject = PageResponses
  type HandlerPermissionAction NewProject = OwnerSession
  type HandlerMonad NewProject = Lockstep

  routeHandler =
    ownerHandler "Projects.New" $ \_ owner ->
      let
        mode =
          case Workspace.workspaceSetupPreference (DB.entity (ownerWorkspace owner)) of
            Workspace.AlwaysDirect -> Direct
            _ -> Guided
      in
        setupResponse Orb.return200 owner mode 0 emptyDraft Nothing

newtype NewProjectMode
  = NewProjectMode {newProjectModeMode :: SetupMode}

newProjectMode :: R.Router r => R.Builder r NewProjectMode NewProjectMode
newProjectMode =
  Common.newProjectModePath NewProjectMode newProjectModeMode

instance Orb.HasHandler NewProjectMode where
  type HandlerResponses NewProjectMode = PageResponses
  type HandlerPermissionAction NewProjectMode = OwnerSession
  type HandlerMonad NewProjectMode = Lockstep

  routeHandler =
    ownerHandler "Projects.NewMode" $ \req owner ->
      setupResponse Orb.return200 owner (newProjectModeMode (Orb.reqRoute req)) 0 emptyDraft Nothing

-- | The setup form's address, opened directly (a reload): start setup again.
data SetupGet = SetupGet

setupGet :: R.Router r => R.Builder r SetupGet SetupGet
setupGet =
  Common.setupPath SetupGet

instance Orb.HasHandler SetupGet where
  type HandlerResponses SetupGet = PageResponses
  type HandlerPermissionAction SetupGet = OwnerSession
  type HandlerMonad SetupGet = Lockstep

  routeHandler =
    ownerHandler "Projects.Setup.Get" $ \_ _ -> redirect Common.newProjectLink

data SetupPost = SetupPost

setupPost :: R.Router r => R.Builder r SetupPost SetupPost
setupPost =
  Common.setupPath SetupPost

instance Orb.HasHandler SetupPost where
  type HandlerRequestBody SetupPost = SetupSubmission
  type HandlerResponses SetupPost = PageResponses
  type HandlerPermissionAction SetupPost = OwnerSession
  type HandlerMonad SetupPost = Lockstep

  routeHandler =
    formHandler "Projects.Setup.Post" setupSubmissionValidator $ \req owner ->
      submitSetup owner (Orb.reqBody req)

{- | One step of the setup form. Moving on checks the current step; creating
checks everything, then the folder against the other projects' folders.
-}
submitSetup :: Owner -> SetupSubmission -> Respond
submitSetup owner submission = do
  home <- hostHome
  let
    mode = submissionMode submission
    step = submissionStep submission
    draft = submissionDraft submission
    workspace = DB.entity (ownerWorkspace owner)
    again = setupResponse Orb.return200 owner
  case submissionAction submission of
    SwitchMode -> again (if mode == Guided then Direct else Guided) step draft Nothing
    PreviousStep -> again mode (max 0 (step - 1)) draft Nothing
    GoToStep target -> again mode (min target step) draft Nothing
    NextStep ->
      case stepProblem home step draft of
        Just problem -> setupResponse Orb.return422 owner mode step draft (Just (step, problem))
        Nothing -> again mode (min 4 (step + 1)) draft Nothing
    CreateProject ->
      case completeSetup home (Workspace.workspaceProjectsDirectory workspace) draft of
        Left (section, problem) -> setupResponse Orb.return422 owner mode (stepFor mode section step) draft (Just (section, problem))
        Right valid -> do
          directory <- stateDirectory
          created <- createProject directory (DB.entityKey (ownerHuman owner)) (DB.entityKey (ownerWorkspace owner)) valid
          case created of
            Left (CreateRefusal section problem) ->
              setupResponse Orb.return409 owner mode (stepFor mode section step) draft (Just (section, problem))
            Right project -> do
              when (draftRemember draft) $
                saveGeneral
                  owner
                  (Workspace.workspaceProjectsDirectory workspace)
                  (if mode == Guided then Workspace.AlwaysGuided else Workspace.AlwaysDirect)
              redirect (Common.projectLink project)

-- | Guided setup shows the step with the problem; the direct editor shows every section.
stepFor :: SetupMode -> Int -> Int -> Int
stepFor mode section step =
  if mode == Guided then section else step

setupResponse :: (E.HTML -> Respond) -> Owner -> SetupMode -> Int -> SetupDraft -> Maybe (Int, T.Text) -> Respond
setupResponse status owner mode step draft problem =
  status
    =<< ownerPage
      owner
      ActiveNone
      (T.pack "New project")
      [T.pack "Projects", T.pack "New project"]
      Nothing
      (setupPage Creating mode step draft problem)

-- Project pages ----------------------------------------------------------------

newtype ProjectOverview
  = ProjectOverview {overviewProject :: ProjectId}

projectOverview :: R.Router r => R.Builder r ProjectOverview ProjectOverview
projectOverview =
  Common.projectPath ProjectOverview overviewProject

instance Orb.HasHandler ProjectOverview where
  type HandlerResponses ProjectOverview = PageResponses
  type HandlerPermissionAction ProjectOverview = OwnerSession
  type HandlerMonad ProjectOverview = Lockstep

  routeHandler =
    ownerHandler "Projects.Overview" $ \req owner ->
      projectTab owner (overviewProject (Orb.reqRoute req)) . OverviewTab =<< installation

newtype ProjectQueue
  = ProjectQueue {queueProject :: ProjectId}

projectQueue :: R.Router r => R.Builder r ProjectQueue ProjectQueue
projectQueue =
  Common.projectQueuePath ProjectQueue queueProject

instance Orb.HasHandler ProjectQueue where
  type HandlerResponses ProjectQueue = PageResponses
  type HandlerPermissionAction ProjectQueue = OwnerSession
  type HandlerMonad ProjectQueue = Lockstep

  routeHandler =
    ownerHandler "Projects.Queue" $ \req owner ->
      projectTab owner (queueProject (Orb.reqRoute req)) . QueueTab =<< installation

newtype ProjectSettings
  = ProjectSettings {settingsProject :: ProjectId}

projectSettings :: R.Router r => R.Builder r ProjectSettings ProjectSettings
projectSettings =
  Common.projectSettingsPath ProjectSettings settingsProject

instance Orb.HasHandler ProjectSettings where
  type HandlerResponses ProjectSettings = PageResponses
  type HandlerPermissionAction ProjectSettings = OwnerSession
  type HandlerMonad ProjectSettings = Lockstep

  routeHandler =
    ownerHandler "Projects.Settings" $ \req owner ->
      projectTab owner (settingsProject (Orb.reqRoute req)) . SettingsTab =<< engineerSettings owner

projectTab :: Owner -> ProjectId -> ProjectTab -> Respond
projectTab owner project tab =
  withProject owner project $ \view ->
    Orb.return200
      =<< ownerPage
        owner
        (ActiveProject project)
        (viewName view <> maybe T.empty (T.append (T.pack " · ")) section)
        ([T.pack "Projects", viewName view] <> maybe [] pure section)
        Nothing
        (projectPage view tab Nothing)
 where
  section = case tab of
    QueueTab _ -> Just (T.pack "Work queue")
    SettingsTab _ -> Just (T.pack "Settings")
    _ -> Nothing

-- Configuration ----------------------------------------------------------------

newtype ConfigurationGet
  = ConfigurationGet {configurationGetProject :: ProjectId}

configurationGet :: R.Router r => R.Builder r ConfigurationGet ConfigurationGet
configurationGet =
  Common.projectConfigurationPath ConfigurationGet configurationGetProject

instance Orb.HasHandler ConfigurationGet where
  type HandlerResponses ConfigurationGet = PageResponses
  type HandlerPermissionAction ConfigurationGet = OwnerSession
  type HandlerMonad ConfigurationGet = Lockstep

  routeHandler =
    ownerHandler "Projects.Configuration.Get" $ \req owner ->
      withProject owner (configurationGetProject (Orb.reqRoute req)) $ \view ->
        configurationResponse Orb.return200 owner view (savedDraft view) Nothing

newtype ConfigurationPost
  = ConfigurationPost {configurationPostProject :: ProjectId}

configurationPost :: R.Router r => R.Builder r ConfigurationPost ConfigurationPost
configurationPost =
  Common.projectConfigurationPath ConfigurationPost configurationPostProject

instance Orb.HasHandler ConfigurationPost where
  type HandlerRequestBody ConfigurationPost = SetupSubmission
  type HandlerResponses ConfigurationPost = PageResponses
  type HandlerPermissionAction ConfigurationPost = OwnerSession
  type HandlerMonad ConfigurationPost = Lockstep

  routeHandler =
    formHandler "Projects.Configuration.Post" setupSubmissionValidator $ \req owner ->
      withProject owner (configurationPostProject (Orb.reqRoute req)) $ \view -> do
        home <- hostHome
        directory <- stateDirectory
        let
          saved = savedDraft view
          draft = submissionDraft (Orb.reqBody req)
          project = DB.entityKey (viewProject view)
          projectsDirectory = Workspace.workspaceProjectsDirectory (DB.entity (ownerWorkspace owner))
          -- Choosing another folder, or another way to get the repository, sets it up again;
          -- so does saving after a failed setup, which authorizes the folder as it is now.
          failed =
            case Repository.repositorySetup (DB.entity (viewRepository view)) of
              Repository.SetupFailed _ -> True
              _ -> False
          repositoryChanged =
            failed
              || draftKind draft /= draftKind saved
              || draftRepository draft /= draftRepository saved
              || T.strip (draftLocation draft) /= draftLocation saved
              || T.strip (draftBranch draft) /= draftBranch saved
              || T.strip (draftCloneSource draft) /= draftCloneSource saved
          save name = saveConfiguration project name (T.strip (draftDescription draft)) (draftConfiguration draft)
        case (completeSetup home projectsDirectory draft, Project.projectNameFromText (draftName draft)) of
          (Left problem, _) -> configurationResponse Orb.return422 owner view draft (Just problem)
          (Right _, Left problem) -> configurationResponse Orb.return422 owner view draft (Just (0, T.pack problem))
          (Right valid, Right name)
            | repositoryChanged && engineering view ->
                configurationResponse
                  Orb.return409
                  owner
                  view
                  draft
                  (Just (1, T.pack "The Engineer is working in this repository, or waiting for your answer about it. Stop that run before choosing another folder or repository."))
            | repositoryChanged -> do
                changed <- changeRepository directory project (DB.entityKey (viewRepository view)) valid
                case changed of
                  Left (CreateRefusal section problem) -> configurationResponse Orb.return409 owner view draft (Just (section, problem))
                  Right () -> do
                    saved' <- save name
                    case saved' of
                      Left problem -> configurationResponse Orb.return409 owner view draft (Just (3, problem))
                      Right () -> redirect (Common.projectLink project)
            | otherwise -> do
                saved' <- save name
                case saved' of
                  Left problem -> configurationResponse Orb.return409 owner view draft (Just (3, problem))
                  Right () -> redirect (Common.projectSettingsLink project)

-- | The project has a run working or waiting for a person: its repository stays as it is.
engineering :: ProjectView -> Bool
engineering view =
  case fmap (Eng.runStage . DB.entity . summaryRun) (viewRun view) of
    Just stage -> stageActive stage || stage `L.elem` [Attention, Paused]
    Nothing -> False

savedDraft :: ProjectView -> SetupDraft
savedDraft view =
  let
    project = DB.entity (viewProject view)
  in
    draftFromProject
      (Project.projectNameToText (Project.projectName project))
      (Project.projectDescription project)
      (Repository.repositoryPath (DB.entity (viewRepository view)))
      (Project.projectConfiguration project)

configurationResponse :: (E.HTML -> Respond) -> Owner -> ProjectView -> SetupDraft -> Maybe (Int, T.Text) -> Respond
configurationResponse status owner view draft problem =
  let
    project = DB.entityKey (viewProject view)
  in
    status
      =<< ownerPage
        owner
        (ActiveProject project)
        (viewName view)
        [T.pack "Projects", viewName view, T.pack "Configuration"]
        Nothing
        (setupPage (Editing project) Direct 0 draft problem)

-- Repository -------------------------------------------------------------------

newtype RepositoryRetry
  = RepositoryRetry {retryProject :: ProjectId}

repositoryRetry :: R.Router r => R.Builder r RepositoryRetry RepositoryRetry
repositoryRetry =
  Common.repositoryRetryPath RepositoryRetry retryProject

instance Orb.HasHandler RepositoryRetry where
  type HandlerResponses RepositoryRetry = PageResponses
  type HandlerPermissionAction RepositoryRetry = OwnerSession
  type HandlerMonad RepositoryRetry = Lockstep

  routeHandler =
    ownerHandler "Projects.Repository.Retry" $ \req owner ->
      withProject owner (retryProject (Orb.reqRoute req)) $ \view -> do
        directory <- stateDirectory
        retrySetup directory (DB.entityKey (viewRepository view))
        redirect (Common.projectLink (DB.entityKey (viewProject view)))

-- | The owner allows Lockstep to start version control in an adopted folder without Git, having reviewed it.
newtype RepositoryVersionControl
  = RepositoryVersionControl {versionControlProject :: ProjectId}

repositoryVersionControl :: R.Router r => R.Builder r RepositoryVersionControl RepositoryVersionControl
repositoryVersionControl =
  Common.repositoryVersionControlPath RepositoryVersionControl versionControlProject

instance Orb.HasHandler RepositoryVersionControl where
  type HandlerRequestBody RepositoryVersionControl = Int64
  type HandlerResponses RepositoryVersionControl = PageResponses
  type HandlerPermissionAction RepositoryVersionControl = OwnerSession
  type HandlerMonad RepositoryVersionControl = Lockstep

  routeHandler =
    formHandler "Projects.Repository.VersionControl" (V.required F.reviewedField V.integral) $ \req owner ->
      withProject owner (versionControlProject (Orb.reqRoute req)) $ \view -> do
        directory <- stateDirectory
        let
          project = DB.entityKey (viewProject view)
        changed <- allowVersionControl directory (DB.entityKey (ownerHuman owner)) (DB.entityKey (viewRepository view)) (Orb.reqBody req)
        case changed of
          Right () -> redirect (Common.projectLink project)
          Left reason ->
            Orb.return409
              =<< ownerPage owner (ActiveProject project) (viewName view) [T.pack "Projects", viewName view] Nothing (projectPage view (OverviewTab Nothing) (Just (True, reason)))

-- | The owner allows Lockstep to write its own branch in an adopted repository, or stops allowing it.
newtype RepositoryWrite
  = RepositoryWrite {writeProject :: ProjectId}

repositoryWrite :: R.Router r => R.Builder r RepositoryWrite RepositoryWrite
repositoryWrite =
  Common.repositoryWritePath RepositoryWrite writeProject

instance Orb.HasHandler RepositoryWrite where
  type HandlerRequestBody RepositoryWrite = Bool
  type HandlerResponses RepositoryWrite = PageResponses
  type HandlerPermissionAction RepositoryWrite = OwnerSession
  type HandlerMonad RepositoryWrite = Lockstep

  routeHandler =
    formHandler "Projects.Repository.Write" (V.checkbox F.allowWriteField) $ \req owner ->
      withProject owner (writeProject (Orb.reqRoute req)) $ \view -> do
        directory <- stateDirectory
        let
          project = DB.entityKey (viewProject view)
        changed <- setRepositoryWrite directory (DB.entityKey (ownerHuman owner)) (DB.entityKey (viewRepository view)) (Orb.reqBody req)
        case changed of
          Right () -> redirect (Common.projectSettingsLink project)
          Left reason ->
            Orb.return409
              =<< ownerPage
                owner
                (ActiveProject project)
                (viewName view)
                [T.pack "Projects", viewName view]
                Nothing
                . (\setting -> projectPage view (SettingsTab setting) (Just (True, reason)))
              =<< engineerSettings owner
