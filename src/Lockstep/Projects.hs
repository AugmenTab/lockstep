{- | Projects, their Engineers and repositories.

Creating a project records its configuration, its one Engineer and the
folder the owner authorized, and asks the launcher (through
'Lockstep.Mounts') to give the service access to that folder only. Nothing is
built and no work starts. When the folder becomes visible, 'reconcile' sets the
repository up: a new project's folder gets a repository with an initial commit;
an existing repository is only observed (its files, uncommitted changes and
branch are left exactly as they are). A failure is recorded with its reason and
can be retried.
-}
module Lockstep.Projects
  ( ProjectView (..)
  , listProjects
  , loadProject
  , CreateRefusal (..)
  , createProject
  , saveConfiguration
  , retrySetup
  , syncMounts
  , reconcile
  ) where

import Control.Exception (IOException, try)
import Data.Char qualified as C
import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe, mapMaybe)
import Data.Text qualified as T
import Data.Time qualified as Time
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import System.Directory (doesDirectoryExist, listDirectory)
import System.IO (FilePath)

import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.HostPath (hostPathToFilePath, hostPathToText, hostPathsOverlap)
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.ProjectConfiguration (ProjectConfiguration (..))
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Database qualified as DB
import Lockstep.Effects.Git (WorktreeState (..), observeRepository, observeWorktreeState)
import Lockstep.Effects.GitSupervisor (CommitMeta (..), initializeRepository)
import Lockstep.Kernel.Identity (HumanId, ProjectId, RepositoryId, WorkspaceId)
import Lockstep.Kernel.Repository
  ( OwnedRepository (..)
  , Ownership (..)
  , RegistrationRefusal (..)
  , RegistrationRequest (..)
  , decideRegistration
  , renderRefusal
  )
import Lockstep.Mounts (MountIntent (..), MountRequest (..), MountStatus (..), readStatus, writeDesired)
import Lockstep.Setup (ValidSetup (..))
import Lockstep.WorkQueue (Queue, loadQueue)

-- | A project with its Engineer, repository and queue.
data ProjectView
  = ProjectView
  { viewProject :: DB.Entity Project.Project
  , viewEngineer :: DB.Entity Engineer.Engineer
  , viewRepository :: DB.Entity Repository.Repository
  , viewQueue :: Queue
  }

-- | The workspace's projects, oldest first.
listProjects :: O.MonadOrville m => WorkspaceId -> m [ProjectView]
listProjects workspace = do
  projects <-
    O.findEntitiesBy DB.projectTable $
      O.where_ (O.fieldEquals DB.workspaceIdField workspace)
        <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)
  views <- traverse (withParts . DB.entityKey) projects
  pure (catMaybes views)

loadProject :: O.MonadOrville m => WorkspaceId -> ProjectId -> m (Maybe ProjectView)
loadProject workspace project = do
  found <- O.findEntity DB.projectTable project
  case found of
    Just p | Project.projectWorkspaceId (DB.entity p) == workspace -> withParts project
    _ -> pure Nothing

withParts :: O.MonadOrville m => ProjectId -> m (Maybe ProjectView)
withParts project = do
  mbProject <- O.findEntity DB.projectTable project
  mbEngineer <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project))
  case (mbProject, mbEngineer) of
    (Just p, Just engineer) -> do
      mbRepository <- O.findFirstEntityBy DB.repositoryTable (O.where_ (O.fieldEquals DB.repositoryEngineerField (DB.entityKey engineer)))
      queue <- loadQueue project
      pure (fmap (\repository -> ProjectView p engineer repository queue) mbRepository)
    _ -> pure Nothing

data CreateRefusal
  = -- | The section of the setup form and the reason.
    CreateRefusal Int T.Text

{- | Records the project, its Engineer and its repository, and asks for access
to the folder. The folder may not overlap another project's.
-}
createProject :: O.MonadOrville m => FilePath -> HumanId -> WorkspaceId -> ValidSetup -> m (Either CreateRefusal ProjectId)
createProject stateDirectory human workspace setup = do
  created <-
    O.withTransaction $ do
      existing <- O.findEntitiesBy DB.repositoryTable mempty
      case L.find (hostPathsOverlap (validFolder setup) . Repository.repositoryPath . DB.entity) existing of
        Just clash -> do
          owner <- projectNameOfRepository (DB.entity clash)
          pure . Left $
            CreateRefusal 1 $
              T.pack "This folder overlaps "
                <> owner
                <> T.pack "'s folder ("
                <> hostPathToText (Repository.repositoryPath (DB.entity clash))
                <> T.pack "). Each Engineer is responsible for its own repository."
        Nothing -> do
          project <-
            O.insertAndReturnEntity DB.projectTable $
              Project.Project
                { Project.projectWorkspaceId = workspace
                , Project.projectName = validName setup
                , Project.projectDescription = validDescription setup
                , Project.projectConfiguration = validConfiguration setup
                }
          engineer <- O.insertAndReturnEntity DB.engineerTable (Engineer.Engineer (DB.entityKey project))
          O.insertEntity DB.repositoryTable $
            Repository.Repository
              { Repository.repositoryEngineerId = DB.entityKey engineer
              , Repository.repositoryPath = validFolder setup
              , Repository.repositoryOrigin = validOrigin setup
              , Repository.repositoryAuthorizedBy = human
              , Repository.repositorySetup = Repository.AwaitingAccess
              , Repository.repositoryInspection = Nothing
              }
          pure (Right (DB.entityKey project))
  syncMounts stateDirectory
  pure created

{- | Saves the editable configuration. The repository (kind, folder, branch)
is fixed once the project exists.
-}
saveConfiguration :: O.MonadOrville m => ProjectId -> Project.ProjectName -> T.Text -> ProjectConfiguration -> m ()
saveConfiguration project name description config = do
  found <- O.findEntity DB.projectTable project
  for_ found $ \p -> do
    let
      saved = Project.projectConfiguration (DB.entity p)
      kept =
        config
          { configKind = configKind saved
          , configRepository = configRepository saved
          , configBaseBranch = configBaseBranch saved
          }
    O.updateFields
      DB.projectTable
      ( O.setField Project.projectNameField name
          :| [ O.setField Project.projectDescriptionField description
             , O.setField DB.projectConfigurationField kept
             ]
      )
      (Just (O.fieldEquals projectKeyField project))

-- | Sets a failed repository up again.
retrySetup :: O.MonadOrville m => FilePath -> RepositoryId -> m ()
retrySetup stateDirectory repository = do
  found <- O.findEntity DB.repositoryTable repository
  for_ found $ \r ->
    case Repository.repositorySetup (DB.entity r) of
      Repository.SetupFailed _ -> do
        O.updateEntity DB.repositoryTable repository ((DB.entity r) {Repository.repositorySetup = Repository.AwaitingAccess, Repository.repositoryInspection = Nothing})
        syncMounts stateDirectory
      _ -> pure ()

-- | Writes the folders every repository needs; the launcher applies the list.
syncMounts :: O.MonadOrville m => FilePath -> m ()
syncMounts stateDirectory = do
  repositories <- O.findEntitiesBy DB.repositoryTable mempty
  let
    request r =
      MountRequest
        { mountPath = Repository.repositoryPath r
        , mountAccess = Repository.originAccess (Repository.repositoryOrigin r)
        , mountIntent =
            case Repository.repositoryOrigin r of
              Repository.CreatedByLockstep -> MountCreate
              Repository.AdoptedExisting -> MountAdopt
        }
  liftIO (writeDesired stateDirectory (fmap (request . DB.entity) repositories))

{- | Sets up every repository whose folder the launcher has made available, and
records the launcher's refusals.
-}
reconcile :: O.MonadOrville m => FilePath -> m ()
reconcile stateDirectory = do
  statuses <- liftIO (readStatus stateDirectory)
  waiting <-
    O.findEntitiesBy DB.repositoryTable $
      O.where_ (O.fieldEquals Repository.setupStatusField Repository.StatusAwaitingAccess)
  for_ waiting $ \r -> do
    let
      path = Repository.repositoryPath (DB.entity r)
    visible <- liftIO (doesDirectoryExist (hostPathToFilePath path))
    case Map.lookup path statuses of
      Just (MountRefused reason) -> recordFailure r reason
      Just MountReady | visible -> setUp r
      _ -> pure ()

setUp :: O.MonadOrville m => DB.Entity Repository.Repository -> m ()
setUp r = do
  let
    repository = DB.entity r
    path = hostPathToFilePath (Repository.repositoryPath repository)
  project <- projectOfRepository repository
  prepared <-
    case Repository.repositoryOrigin repository of
      Repository.AdoptedExisting -> pure (Right ())
      Repository.CreatedByLockstep -> liftIO (createRepository path project)
  case prepared of
    Left reason -> recordFailure r reason
    Right () -> do
      observed <- liftIO (observeRepository path Nothing)
      state <- liftIO (observeWorktreeState path)
      case (observed, state) of
        (Left refusal, _) -> recordFailure r =<< refusalText refusal
        (_, Left refusal) -> recordFailure r =<< refusalText refusal
        (Right observation, Right worktree) -> do
          others <- O.findEntitiesBy DB.repositoryTable mempty
          let
            owned other = do
              inspection <- Repository.repositoryInspection (DB.entity other)
              if DB.entityKey other == DB.entityKey r
                then Nothing
                else Just (OwnedRepository (Ownership (DB.entityKey other) (Repository.repositoryEngineerId (DB.entity other))) (Repository.inspectionObservation inspection))
            request = RegistrationRequest (DB.entityKey r) (Repository.repositoryEngineerId repository) observation
          case decideRegistration (mapMaybe owned others) request of
            Left refusal -> recordFailure r =<< refusalText refusal
            Right _ ->
              O.updateEntity DB.repositoryTable (DB.entityKey r) $
                repository
                  { Repository.repositorySetup = Repository.SetupReady
                  , Repository.repositoryInspection =
                      Just
                        Repository.Inspection
                          { Repository.inspectionObservation = observation
                          , Repository.inspectionBranch = worktreeBranch worktree
                          , Repository.inspectionHead = worktreeHead worktree
                          , Repository.inspectionDirty = worktreeDirty worktree
                          }
                  }

-- | A new project's folder must be empty; it becomes a repository with one empty commit.
createRepository :: FilePath -> Maybe (DB.Entity Project.Project) -> IO (Either T.Text ())
createRepository path project = do
  contents <- try (listDirectory path)
  case contents of
    Left (_ :: IOException) -> pure (Left (T.pack "Lockstep cannot read the project folder."))
    Right (_ : _) ->
      pure (Left (T.pack "The folder is not empty. Choose a new or empty folder, or continue an existing project instead."))
    Right [] -> do
      now <- Time.getCurrentTime
      let
        config = Project.projectConfiguration . DB.entity <$> project
        branch = fromMaybe (T.pack "main") (config >>= configBaseBranch)
        name = maybe (T.pack "the project") (Project.projectNameToText . Project.projectName . DB.entity) project
        meta =
          CommitMeta
            { metaMessage = T.pack "Start " <> name <> T.pack "\n\nCreated by Lockstep.\n"
            , metaEpoch = floor (utcTimeToPOSIXSeconds now)
            }
      made <- initializeRepository path branch meta
      pure $ case made of
        Left code -> Left (T.pack "Git could not create the repository (" <> code <> T.pack ").")
        Right _ -> Right ()

recordFailure :: O.MonadOrville m => DB.Entity Repository.Repository -> T.Text -> m ()
recordFailure r reason =
  O.updateEntity DB.repositoryTable (DB.entityKey r) ((DB.entity r) {Repository.repositorySetup = Repository.SetupFailed reason})

-- | The refusal as a sentence, naming the project that owns a conflicting repository.
refusalText :: O.MonadOrville m => RegistrationRefusal -> m T.Text
refusalText refusal =
  let
    owner ownership = do
      found <- O.findEntity DB.repositoryTable (ownershipRepository ownership)
      maybe (pure (T.pack "another project")) (projectNameOfRepository . DB.entity) found
  in
    case refusal of
      RepositoryAlreadyOwned ownership -> (\n -> T.pack "This repository is already managed by " <> n <> T.pack ". One Engineer is responsible for each repository.") <$> owner ownership
      AuthoritativeRemoteOwned ownership -> (\n -> T.pack "A clone of this repository is already managed by " <> n <> T.pack ".") <$> owner ownership
      RemoteIsOwnedRepository ownership -> (\n -> T.pack "This repository's remote is managed by " <> n <> T.pack ".") <$> owner ownership
      OwnedRepositoryPushesHere ownership -> (\n -> T.pack "The repository managed by " <> n <> T.pack " uses this one as its remote.") <$> owner ownership
      AuthoritativeRemoteAmbiguous names ->
        pure (T.pack "The repository has several remotes (" <> T.intercalate (T.pack ", ") names <> T.pack "), and choosing the project's own remote is not available yet.")
      _ -> pure (sentence (renderRefusal refusal))

sentence :: T.Text -> T.Text
sentence t =
  case T.uncons t of
    Just (c, rest) -> T.cons (C.toUpper c) rest <> T.pack "."
    Nothing -> t

projectOfRepository :: O.MonadOrville m => Repository.Repository -> m (Maybe (DB.Entity Project.Project))
projectOfRepository repository = do
  engineer <- O.findEntity DB.engineerTable (Repository.repositoryEngineerId repository)
  case engineer of
    Nothing -> pure Nothing
    Just e -> O.findEntity DB.projectTable (Engineer.engineerProjectId (DB.entity e))

projectNameOfRepository :: O.MonadOrville m => Repository.Repository -> m T.Text
projectNameOfRepository repository =
  maybe (T.pack "another project") (Project.projectNameToText . Project.projectName . DB.entity) <$> projectOfRepository repository

projectKeyField :: O.FieldDefinition O.NotNull ProjectId
projectKeyField =
  O.coerceField DB.entityIdField
