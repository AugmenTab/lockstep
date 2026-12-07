{- | Projects, their Engineers and repositories.

Creating a project records its configuration, its one Engineer and the
folder the owner authorized, and asks the launcher (through
'Lockstep.Mounts') to give the service access to that folder only. Nothing is
built and no work starts. When the folder becomes visible, 'reconcile' sets the
repository up: a new project's folder gets a repository with an initial commit;
an existing repository is only observed (its files, uncommitted changes and
branch are left exactly as they are). A failure is recorded with its reason and
can be retried, or corrected by choosing another folder, which stops sharing
the old one (its files are never touched).

Authorizing folders is serialized: creating a project, changing its folder,
trying again and publishing the folder list each hold one database lock, so two
requests cannot both pass the overlap check, and the list published last is
never older than the projects committed before it.

Folder requests are numbered; each setup attempt records the request it waits
for, and an answer to an earlier request is not about it. A setup settles
with its repository's row locked and only if the attempt is still current, so
a change of folder or a retry is never undone by an older attempt's result.
A new project's repository is built where it cannot be mistaken for finished
and bound to this repository ('initializeRepository'); no other repository is
ever written to.
-}
module Lockstep.Projects
  ( ProjectView (..)
  , loadProject
  , ProjectSummary (..)
  , listProjectSummaries
  , listProjectQueues
  , CreateRefusal (..)
  , createProject
  , saveConfiguration
  , changeRepository
  , retrySetup
  , syncMounts
  , Answer (..)
  , settleSetup
  , reconcile
  ) where

import Control.Exception (IOException, try)
import Data.Char qualified as C
import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, mapMaybe)
import Data.Text qualified as T
import Data.Time qualified as Time
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr
import Orville.PostgreSQL.Plan qualified as Plan
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql
import System.Directory (doesDirectoryExist, listDirectory)
import System.IO (FilePath)

import Lockstep.Data.BranchName (branchNameToText)
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.HostPath (HostPath, hostPathToFilePath, hostPathToText, hostPathsOverlap)
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.ProjectConfiguration (ProjectConfiguration (..))
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Database qualified as DB
import Lockstep.Effects.Git (WorktreeState (..), observeRepository, observeWorktreeState)
import Lockstep.Effects.GitSupervisor (CommitMeta (..), holdsCommit, initializeRepository, startedBy, startingName)
import Lockstep.Kernel.Identity (HumanId, ProjectId, RepositoryId, WorkspaceId, identityText)
import Lockstep.Kernel.Repository
  ( OwnedRepository (..)
  , Ownership (..)
  , RegistrationRefusal (..)
  , RegistrationRequest (..)
  , RepositoryObservation (..)
  , decideRegistration
  , renderRefusal
  )
import Lockstep.Mounts (Decisions (..), MountIntent (..), MountRequest (..), MountStatus (..), Refresh (..), publishDesired, readDecisions)
import Lockstep.Setup (ValidSetup (..))
import Lockstep.WorkQueue (Queue, loadQueue, queueFrom)

-- | A project with its Engineer, repository and queue.
data ProjectView
  = ProjectView
  { viewProject :: DB.Entity Project.Project
  , viewEngineer :: DB.Entity Engineer.Engineer
  , viewRepository :: DB.Entity Repository.Repository
  , viewQueue :: Queue
  }

-- | The project, if it belongs to the workspace, with its parts.
loadProject :: O.MonadOrville m => WorkspaceId -> ProjectId -> m (Maybe ProjectView)
loadProject workspace project = do
  found <- O.findEntity DB.projectTable project
  case found of
    Just p | Project.projectWorkspaceId (DB.entity p) == workspace -> do
      mbEngineer <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project))
      case mbEngineer of
        Nothing -> pure Nothing
        Just engineer -> do
          mbRepository <- O.findFirstEntityBy DB.repositoryTable (O.where_ (O.fieldEquals DB.repositoryEngineerField (DB.entityKey engineer)))
          queue <- loadQueue project
          pure (fmap (\repository -> ProjectView p engineer repository queue) mbRepository)
    _ -> pure Nothing

-- | What navigation needs of a project: the project and its repository's setup.
data ProjectSummary
  = ProjectSummary
  { summaryProject :: DB.Entity Project.Project
  , summarySetup :: Repository.SetupState
  }

-- | The workspace's projects, oldest first, in three queries whatever their number.
listProjectSummaries :: O.MonadOrville m => WorkspaceId -> m [ProjectSummary]
listProjectSummaries workspace = do
  projects <- workspaceProjects workspace
  catMaybes <$> Plan.execute (Plan.planList summaryPlan) projects

-- | The summaries with each project's queue, for Home, in five queries.
listProjectQueues :: O.MonadOrville m => WorkspaceId -> m [(ProjectSummary, Queue)]
listProjectQueues workspace = do
  projects <- workspaceProjects workspace
  catMaybes <$> Plan.execute (Plan.planList ((\s q -> fmap (\summary -> (summary, q)) s) <$> summaryPlan <*> queuePlan)) projects

workspaceProjects :: O.MonadOrville m => WorkspaceId -> m [DB.Entity Project.Project]
workspaceProjects workspace =
  O.findEntitiesBy DB.projectTable $
    O.where_ (O.fieldEquals DB.workspaceIdField workspace)
      <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)

summaryPlan :: Plan.Plan scope (DB.Entity Project.Project) (Maybe ProjectSummary)
summaryPlan =
  let
    repositoryOfProject =
      Plan.focusParam DB.entityKey (Plan.findMaybeOne DB.engineerTable DB.engineerProjectField)
        `Plan.chainMaybe` Plan.focusParam DB.entityKey (Plan.findMaybeOne DB.repositoryTable DB.repositoryEngineerField)
  in
    (\p r -> ProjectSummary p . Repository.repositorySetup . DB.entity <$> r) <$> Plan.askParam <*> repositoryOfProject

queuePlan :: Plan.Plan scope (DB.Entity Project.Project) Queue
queuePlan =
  queueFrom
    <$> Plan.askParam
    <*> Plan.focusParam DB.entityKey (Plan.findAll DB.workUnitTable DB.workUnitProjectField)
    <*> Plan.focusParam DB.entityKey (Plan.findAll DB.dependencyTable DB.dependencyProjectField)

data CreateRefusal
  = -- | The section of the setup form and the reason.
    CreateRefusal Int T.Text

{- | Records the project, its Engineer and its repository, and asks for access
to the folder. The folder may not overlap another project's.
-}
createProject :: O.MonadOrville m => FilePath -> HumanId -> WorkspaceId -> ValidSetup -> m (Either CreateRefusal ProjectId)
createProject stateDirectory human workspace setup =
  O.withTransaction $ do
    lockFolders
    clash <- folderClash Nothing (validFolder setup)
    case clash of
      Just refusal -> pure (Left refusal)
      Nothing -> do
        project <-
          O.insertAndReturnEntity DB.projectTable $
            Project.Project
              { Project.projectWorkspaceId = workspace
              , Project.projectName = validName setup
              , Project.projectDescription = validDescription setup
              , Project.projectConfiguration = validConfiguration setup
              , Project.projectQueueRevision = Project.initialQueueRevision
              }
        engineer <- O.insertAndReturnEntity DB.engineerTable (Engineer.Engineer (DB.entityKey project))
        repository <-
          O.insertAndReturnEntity DB.repositoryTable $
            Repository.Repository
              { Repository.repositoryEngineerId = DB.entityKey engineer
              , Repository.repositoryPath = validFolder setup
              , Repository.repositoryOrigin = validOrigin setup
              , Repository.repositoryAuthorizedBy = human
              , Repository.repositorySetup = Repository.AwaitingAccess
              , Repository.repositoryInspection = Nothing
              , Repository.repositoryAwaits = Repository.MountGeneration 0
              , Repository.repositoryGrant = Repository.FolderGrant 0
              }
        awaitAnswer stateDirectory (DB.entityKey repository)
        pure (Right (DB.entityKey project))

-- | Another project's folder that overlaps this one, as a refusal of the Repository section.
folderClash :: O.MonadOrville m => Maybe RepositoryId -> HostPath -> m (Maybe CreateRefusal)
folderClash own folder = do
  existing <- O.findEntitiesBy DB.repositoryTable mempty
  case L.find (\r -> Just (DB.entityKey r) /= own && hostPathsOverlap folder (Repository.repositoryPath (DB.entity r))) existing of
    Nothing -> pure Nothing
    Just clash -> do
      owner <- projectNameOfRepository (DB.entity clash)
      pure . Just $
        CreateRefusal 1 $
          T.pack "This folder overlaps "
            <> owner
            <> T.pack "'s folder ("
            <> hostPathToText (Repository.repositoryPath (DB.entity clash))
            <> T.pack "). Each Engineer is responsible for its own repository."

-- | Serializes folder authorization for the rest of the transaction.
lockFolders :: O.MonadOrville m => m ()
lockFolders =
  O.executeVoid O.SelectQuery (RawSql.fromString "SELECT pg_advisory_xact_lock(4380001)")

{- | Saves the configuration that does not concern the repository: name,
description, work sources and Engineer defaults. The repository (kind,
folder, branch) changes only through 'changeRepository'.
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

{- | Puts the project's repository in another folder, or changes whether
Lockstep creates it or adopts an existing one: correcting a wrong choice. The
old folder is no longer shared (nothing in it is changed or removed) and the
repository is set up again in the new one. Saving the same folder again
authorizes it afresh: the directory now there (another repository, or a link
that now leads elsewhere) is accepted as the project's.

The repository's row is locked, so a setup in progress finishes first and the
change is never undone by its result.
-}
changeRepository :: O.MonadOrville m => FilePath -> ProjectId -> RepositoryId -> ValidSetup -> m (Either CreateRefusal ())
changeRepository stateDirectory project repository setup =
  O.withTransaction $ do
    lockFolders
    clash <- folderClash (Just repository) (validFolder setup)
    case clash of
      Just refusal -> pure (Left refusal)
      Nothing -> do
        found <- O.findEntity DB.projectTable project
        for_ found $ \p -> do
          let
            saved = Project.projectConfiguration (DB.entity p)
            chosen = validConfiguration setup
          O.updateFields
            DB.projectTable
            ( O.setField
                DB.projectConfigurationField
                saved
                  { configKind = configKind chosen
                  , configRepository = configRepository chosen
                  , configBaseBranch = configBaseBranch chosen
                  }
                :| []
            )
            (Just (O.fieldEquals projectKeyField project))
        current <- lockRepository repository
        for_ current $ \r -> do
          O.updateEntity DB.repositoryTable repository $
            (DB.entity r)
              { Repository.repositoryPath = validFolder setup
              , Repository.repositoryOrigin = validOrigin setup
              , Repository.repositorySetup = Repository.AwaitingAccess
              , Repository.repositoryInspection = Nothing
              , Repository.repositoryGrant = Repository.nextFolderGrant (Repository.repositoryGrant (DB.entity r))
              }
          awaitAnswer stateDirectory repository
        pure (Right ())

{- | Sets a failed repository up again: a new request for the folders, so the
launcher checks the folder afresh, and the setup waits for its answer (not an
earlier refusal).
-}
retrySetup :: O.MonadOrville m => FilePath -> RepositoryId -> m ()
retrySetup stateDirectory repository =
  O.withTransaction $ do
    lockFolders
    found <- lockRepository repository
    for_ found $ \r ->
      case Repository.repositorySetup (DB.entity r) of
        Repository.SetupFailed _ -> do
          O.updateFields
            DB.repositoryTable
            (O.setField Repository.setupStatusField Repository.StatusAwaitingAccess :| [])
            (Just (O.fieldEquals repositoryKeyField repository))
          awaitAnswer stateDirectory repository
        _ -> pure ()

-- | Publishes the folders every repository needs; the launcher applies the list.
syncMounts :: O.MonadOrville m => FilePath -> Refresh -> m ()
syncMounts stateDirectory refresh =
  O.withTransaction $ do
    lockFolders
    void (publishFolders stateDirectory refresh)

{- | Publishes a new request for the folders, and makes the repository's setup
wait for its answer (or a later one). Folders are locked.
-}
awaitAnswer :: O.MonadOrville m => FilePath -> RepositoryId -> m ()
awaitAnswer stateDirectory repository = do
  generation <- publishFolders stateDirectory AskAgain
  O.updateFields
    DB.repositoryTable
    (O.setField Repository.mountGenerationField generation :| [])
    (Just (O.fieldEquals repositoryKeyField repository))

-- | The current request's generation, after publishing (folders are locked).
publishFolders :: O.MonadOrville m => FilePath -> Refresh -> m Repository.MountGeneration
publishFolders stateDirectory refresh = do
  repositories <- O.findEntitiesBy DB.repositoryTable mempty
  let
    request r =
      let
        repository = DB.entity r
      in
        MountRequest
          { mountPath = Repository.repositoryPath repository
          , mountAccess = Repository.originAccess (Repository.repositoryOrigin repository)
          , mountIntent =
              case Repository.repositoryOrigin repository of
                Repository.CreatedByLockstep -> MountCreate
                Repository.AdoptedExisting -> MountAdopt
          , mountGrant = Repository.grantToken (DB.entityKey r) (Repository.repositoryGrant repository)
          }
  publishDesired stateDirectory refresh (Repository.MountGeneration <$> O.sequenceNextValue DB.mountRequestSequence) (fmap request repositories)

-- | The repository, its row locked for the rest of the transaction.
lockRepository :: O.MonadOrville m => RepositoryId -> m (Maybe (DB.Entity Repository.Repository))
lockRepository repository =
  O.findFirstEntityBy DB.repositoryTable $
    O.where_ (O.fieldEquals repositoryKeyField repository)
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

-- | The launcher's answer about one folder, and the generation of the request it answered.
data Answer
  = Answer Repository.MountGeneration MountStatus

{- | Settles every repository's setup from the launcher's answer to the
current request ('settleSetup').
-}
reconcile :: O.MonadOrville m => FilePath -> m ()
reconcile stateDirectory = do
  decisions <- liftIO (readDecisions stateDirectory)
  repositories <- O.findEntitiesBy DB.repositoryTable mempty
  for_ repositories $ \r ->
    settleSetup r $
      case decisions of
        Decided generation byPath -> Answer generation <$> Map.lookup (Repository.repositoryPath (DB.entity r)) byPath
        Undecided -> Nothing

{- | Sets the repository up when the launcher made its folder available, and
records refusals; a ready repository whose folder is no longer available (a
drive that is not connected, a folder that was moved) is reported so it can be
tried again.

What was read (the row and the answer) may be out of date by the time this
runs: the row is locked and read again, nothing happens unless it is still the
same setup attempt (folder, authorization, request awaited, state), and an
answer to a request older than the one the attempt waits for is ignored. A
change of folder or a retry waits for the lock, so this result cannot undo it.
-}
settleSetup :: O.MonadOrville m => DB.Entity Repository.Repository -> Maybe Answer -> m ()
settleSetup seen answer =
  O.withTransaction $ do
    current <- lockRepository (DB.entityKey seen)
    for_ current $ \r -> do
      let
        repository = DB.entity r
        path = Repository.repositoryPath repository
        attempt x =
          ( Repository.repositoryPath x
          , Repository.repositoryOrigin x
          , Repository.repositoryGrant x
          , Repository.repositoryAwaits x
          , Repository.setupStatus (Repository.repositorySetup x)
          )
        decision =
          case answer of
            Just (Answer generation status) | generation >= Repository.repositoryAwaits repository -> Just status
            _ -> Nothing
      when (attempt (DB.entity seen) == attempt repository) $
        case Repository.repositorySetup repository of
          Repository.AwaitingAccess -> do
            visible <- liftIO (doesDirectoryExist (hostPathToFilePath path))
            case decision of
              Just (MountRefused reason) -> recordFailure r reason
              Just MountReady | visible -> setUp r
              _ -> pure ()
          Repository.SetupReady -> do
            present <- liftIO (doesDirectoryExist (hostPathToFilePath path <> "/.git"))
            case decision of
              Just (MountRefused reason) -> recordFailure r (T.pack "The folder is no longer available. " <> reason)
              _ | not present -> recordFailure r (T.pack "The folder is not available, or no longer holds the repository. Connect the drive or restore the folder, then try again.")
              _ -> pure ()
          Repository.SetupFailed _ -> pure ()

{- | Sets the repository up: a new project's folder first gets its repository
(unless it was set up before); then the repository is observed, and if it was
seen before it must be the same repository (it holds the commit it had);
then its ownership is decided, and only then is its worktree read.
-}
setUp :: O.MonadOrville m => DB.Entity Repository.Repository -> m ()
setUp r = do
  let
    repository = DB.entity r
    path = hostPathToFilePath (Repository.repositoryPath repository)
  project <- projectOfRepository repository
  prepared <-
    case (Repository.repositoryInspection repository, Repository.repositoryOrigin repository) of
      (Nothing, Repository.CreatedByLockstep) -> liftIO (createRepository path (identityText (DB.entityKey r)) project)
      _ -> pure (Right ())
  case prepared of
    Left reason -> recordFailure r reason
    Right () -> do
      observed <- liftIO (observeRepository path Nothing)
      case observed of
        Left refusal -> recordFailure r =<< refusalText refusal
        Right observation -> do
          same <- liftIO (sameRepository path observation (Repository.repositoryInspection repository))
          if same
            then register r observation
            else
              recordFailure r $
                T.pack "The folder now holds a different repository than the one this project was set up with. "
                  <> T.pack "If that is the repository you want, save the project's configuration again to authorize it; otherwise restore the original repository and try again."

{- | Whether the observed repository is the one seen before, if any: the same
Git directory, holding the commit that was checked out then. One seen without
any commit cannot be recognized.
-}
sameRepository :: FilePath -> RepositoryObservation -> Maybe Repository.Inspection -> IO Bool
sameRepository path observation before =
  case before of
    Nothing -> pure True
    Just previous
      | observedCommonDir (Repository.inspectionObservation previous) /= observedCommonDir observation -> pure False
      | otherwise -> maybe (pure False) (holdsCommit path) (Repository.inspectionHead previous)

register :: O.MonadOrville m => DB.Entity Repository.Repository -> RepositoryObservation -> m ()
register r observation = do
  others <- O.findEntitiesBy DB.repositoryTable mempty
  let
    repository = DB.entity r
    owned other = do
      inspection <- Repository.repositoryInspection (DB.entity other)
      if DB.entityKey other == DB.entityKey r
        then Nothing
        else Just (OwnedRepository (Ownership (DB.entityKey other) (Repository.repositoryEngineerId (DB.entity other))) (Repository.inspectionObservation inspection))
    request = RegistrationRequest (DB.entityKey r) (Repository.repositoryEngineerId repository) observation
  case decideRegistration (mapMaybe owned others) request of
    Left refusal -> recordFailure r =<< refusalText refusal
    Right _ -> do
      state <- liftIO (observeWorktreeState (hostPathToFilePath (Repository.repositoryPath repository)))
      case state of
        Left refusal -> recordFailure r =<< refusalText refusal
        Right worktree ->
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

{- | A new project's folder must be empty; it becomes a repository with one
empty commit. What an interrupted start of this repository left (the token is
the repository's id) is finished: an unfinished build is begun again, a
finished one is accepted as it is. Anything else, including any other
repository, is refused and never written to.
-}
createRepository :: FilePath -> T.Text -> Maybe (DB.Entity Project.Project) -> IO (Either T.Text ())
createRepository path token project = do
  contents <- try (listDirectory path)
  let
    config = Project.projectConfiguration . DB.entity <$> project
    branch = maybe (T.pack "main") branchNameToText (config >>= configBaseBranch)
    notEmpty = Left (T.pack "The folder is not empty. Choose a new or empty folder, or adopt it as an existing project instead.")
  case contents of
    Left (_ :: IOException) -> pure (Left (T.pack "Lockstep cannot read the project folder."))
    Right [] -> start branch
    Right [entry] | entry == startingName token -> start branch
    Right [entry] | entry == ".git" -> do
      ours <- startedBy path token
      pure (if ours then Right () else notEmpty)
    Right _ -> pure notEmpty
 where
  gitProblem code =
    T.pack "Git could not create the repository (" <> code <> T.pack ")."
  start branch = do
    now <- Time.getCurrentTime
    let
      name = maybe (T.pack "the project") (Project.projectNameToText . Project.projectName . DB.entity) project
      meta =
        CommitMeta
          { metaMessage = T.pack "Start " <> name <> T.pack "\n\nCreated by Lockstep.\n"
          , metaEpoch = floor (utcTimeToPOSIXSeconds now)
          }
    made <- initializeRepository path token branch meta
    pure (either (Left . gitProblem) (const (Right ())) made)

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

repositoryKeyField :: O.FieldDefinition O.NotNull RepositoryId
repositoryKeyField =
  O.coerceField DB.entityIdField
