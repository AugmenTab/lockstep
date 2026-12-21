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

An authorization is committed first and published after: the folder list the
launcher reads is written only from committed records ('publishFolders', also
on every round of 'reconcile'), so an authorization that is rolled back is
never asked for, and one committed just before an interruption still is.

Folder requests are numbered; each setup attempt records the request it waits
for, and an answer to an earlier request is not about it. A ready repository is
recognized again after each restart by the host identity of its Git directory,
as the launcher reports it; until that answer comes it stays as it was. A setup settles
with its repository's row locked and only if the attempt is still current, so
a change of folder or a retry is never undone by an older attempt's result.
A new project's repository is built where it cannot be mistaken for finished,
and its directory's host identity is bound to the project before it is
published ('startRepository'); no other repository is ever written to.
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
  , authorizeProject
  , authorizeChange
  , authorizeRetry
  , recheckFolders
  , recheckProjectFolder
  , askAboutFolderAgain
  , folderAnswered
  , publishFolders
  , Answer (..)
  , settleSetup
  , reconcile
  , sameRepository
  , activeRunExists
  , openRunOwners
  , folderChangeWaiting
  , engineeringEngaged
  , setRepositoryWrite
  , allowVersionControl
  , lockFolders
  , workspaceProjects
  , seenGitDirectory
  ) where

import Control.Applicative ((<|>))
import Control.Concurrent (threadDelay)
import Control.Exception (IOException, try)
import Control.Monad (unless)
import Data.Char qualified as C
import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, isJust, isNothing, mapMaybe)
import Data.Text qualified as T
import Data.Time qualified as Time
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr
import Orville.PostgreSQL.Plan qualified as Plan
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql
import System.Directory (doesDirectoryExist, doesPathExist, listDirectory)
import System.IO (FilePath)
import Text.Show qualified

import Lockstep.Data.BranchName (BranchName, branchNameToText)
import Lockstep.Data.CloneSource (CloneSource, cloneSourceToText)
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.HostPath (HostPath, hostPathToFilePath, hostPathToText, hostPathsOverlap)
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.ProjectConfiguration (ProjectConfiguration (..), RepositoryChoice (..))
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Database qualified as DB
import Lockstep.Effects.Git (WorktreeState (..), observeRepository, observeWorktreeState)
import Lockstep.Effects.GitSupervisor (CommitMeta (..), checkOutPublished, cloneName, cloneRepository, holdsCommit, indexPublished, publishStaged, stageAdoptedFiles, stageRepository, startedBy, startingDirectory, startingName)
import Lockstep.Effects.Inventory (readInventory)
import Lockstep.Effects.Sync (SyncPoint (..), syncPoint)
import Lockstep.Foundation.Filesystem (directoryIdentity)
import Lockstep.Kernel.Engineering (Stage (..))
import Lockstep.Kernel.Identity (HumanId, ProjectId, RepositoryId, WorkspaceId, identityText)
import Lockstep.Kernel.Inventory (FolderInventory (..), approves, excludeLines, maxEntries)
import Lockstep.Kernel.Repository
  ( OwnedRepository (..)
  , Ownership (..)
  , RegistrationRefusal (..)
  , RegistrationRequest (..)
  , RepositoryObservation (..)
  , decideRegistration
  , renderRefusal
  )
import Lockstep.Kernel.Schedule (Intent)
import Lockstep.Mounts (Decisions (..), MountIntent (..), MountRequest (..), MountStatus (..), Staged (..), publishDesired, readDecisions, readDesired, reaskCurrent, renderFolders)
import Lockstep.Runs (RunSummary, latestRun)
import Lockstep.Setup (ValidSetup (..))
import Lockstep.WorkQueue (Queue, loadQueue, queueFrom)

-- | A project with its Engineer, repository and queue.
data ProjectView
  = ProjectView
  { viewProject :: DB.Entity Project.Project
  , viewEngineer :: DB.Entity Engineer.Engineer
  , viewRepository :: DB.Entity Repository.Repository
  , viewQueue :: Queue
  , viewInvocationOpen :: Bool
  , viewRun :: Maybe RunSummary
  -- ^ the run waiting for a person or working, else the most recent one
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
          run <- latestRun project
          pending <- L.any ((== project) . E.runProjectId . DB.entity) <$> openRunOwners
          pure (fmap (\repository -> ProjectView p engineer repository queue pending run) mbRepository)
    _ -> pure Nothing

-- | What navigation needs of a project: the project, its repository's setup and what its Engineer does.
data ProjectSummary
  = ProjectSummary
  { summaryProject :: DB.Entity Project.Project
  , summarySetup :: Repository.SetupState
  , summaryIntent :: Intent
  , summaryStages :: [Stage]
  -- ^ where its unfinished runs are (working, paused or waiting for a person)
  }

-- | The workspace's projects, oldest first, in a fixed number of queries.
listProjectSummaries :: O.MonadOrville m => WorkspaceId -> m [ProjectSummary]
listProjectSummaries workspace = do
  projects <- workspaceProjects workspace
  catMaybes <$> Plan.execute (Plan.planList summaryPlan) projects

-- | The summaries with each project's queue, for Home, in a fixed number of queries.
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
    engineerOfProject =
      Plan.focusParam DB.entityKey (Plan.findMaybeOne DB.engineerTable DB.engineerProjectField)
    repositoryOfProject =
      engineerOfProject
        `Plan.chainMaybe` Plan.focusParam DB.entityKey (Plan.findMaybeOne DB.repositoryTable DB.repositoryEngineerField)
    unfinishedRuns =
      Plan.focusParam DB.entityKey $
        Plan.findAllWhere DB.runTable DB.runProjectField (O.fieldIn DB.runStageField (Planning :| [Implementing, Verifying, Reviewing, Accepting, Attention, Paused]))
    summarize p engineer repository runs =
      ProjectSummary p
        <$> fmap (Repository.repositorySetup . DB.entity) repository
        <*> fmap (Engineer.engineerIntent . DB.entity) engineer
        <*> pure (fmap (E.runStage . DB.entity) runs)
  in
    summarize <$> Plan.askParam <*> engineerOfProject <*> repositoryOfProject <*> unfinishedRuns

queuePlan :: Plan.Plan scope (DB.Entity Project.Project) Queue
queuePlan =
  queueFrom
    <$> Plan.askParam
    <*> Plan.focusParam DB.entityKey (Plan.findAll DB.workUnitTable DB.workUnitProjectField)
    <*> Plan.focusParam DB.entityKey (Plan.findAll DB.dependencyTable DB.dependencyProjectField)

data CreateRefusal
  = -- | The section of the setup form and the reason.
    CreateRefusal Int T.Text

{- | Records the project, its Engineer and its repository, and, once that is
committed, asks for access to the folder. The folder may not overlap another
project's.
-}
createProject :: O.MonadOrville m => FilePath -> HumanId -> WorkspaceId -> ValidSetup -> m (Either CreateRefusal ProjectId)
createProject stateDirectory human workspace setup = do
  created <- authorizeProject human workspace setup
  syncPoint AuthorizationCommitted
  publishFolders stateDirectory
  pure created

{- | The authorization of a new project's folder, in one transaction: the
project, its Engineer and its repository, waiting for a new request. Nothing
is published; 'publishFolders' does that from what was committed.
-}
authorizeProject :: O.MonadOrville m => HumanId -> WorkspaceId -> ValidSetup -> m (Either CreateRefusal ProjectId)
authorizeProject human workspace setup =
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
        -- Last in the installation's priority order; not authorized to engineer until its person starts it.
        others <- O.findEntitiesBy DB.engineerTable mempty
        let
          lowest = L.foldl' max 0 (fmap ((+ 1) . Engineer.engineerPriority . DB.entity) others)
        engineer <- O.insertAndReturnEntity DB.engineerTable (Engineer.newEngineer (DB.entityKey project) lowest)
        request <- newRequest
        O.insertEntity DB.repositoryTable $
          Repository.Repository
            { Repository.repositoryEngineerId = DB.entityKey engineer
            , Repository.repositoryPath = validFolder setup
            , Repository.repositoryOrigin = validOrigin setup
            , Repository.repositoryAuthorizedBy = human
            , Repository.repositorySetup = Repository.AwaitingAccess
            , Repository.repositoryInspection = Nothing
            , Repository.repositoryAwaits = request
            , Repository.repositoryGrant = Repository.FolderGrant 0
            , Repository.repositoryGitIdentity = Nothing
            , Repository.repositoryStaged = Nothing
            , Repository.repositoryWriteGrant = Nothing
            , Repository.repositoryDevelopmentHead = Nothing
            , Repository.repositorySeenGitDirectory = Nothing
            , Repository.repositoryCandidateGitDirectory = Nothing
            }
        syncPoint AuthorizationOpen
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

A run is bound to the configuration it started with (R2-B7), so while the
project's Engineer is working or waiting for a person only the name and
description may change; the check and the change are made with folders
locked, as a run starts and as it writes, so neither comes between them.
-}
saveConfiguration :: O.MonadOrville m => ProjectId -> Project.ProjectName -> T.Text -> ProjectConfiguration -> m (Either T.Text ())
saveConfiguration project name description config =
  O.withTransaction $ do
    lockFolders
    found <- O.findEntity DB.projectTable project
    engaged <- engineeringEngaged project
    case found of
      Nothing -> pure (Right ())
      Just p -> do
        let
          saved = Project.projectConfiguration (DB.entity p)
          kept =
            config
              { configKind = configKind saved
              , configRepository = configRepository saved
              , configBaseBranch = configBaseBranch saved
              , configCloneSource = configCloneSource saved
              }
        if engaged && kept /= saved
          then pure (Left (T.pack "The Engineer is working on this project, or waiting for your answer about it, with these settings. Stop that run before changing them (the name and description can still be changed)."))
          else do
            O.updateFields
              DB.projectTable
              ( O.setField Project.projectNameField name
                  :| [ O.setField Project.projectDescriptionField description
                     , O.setField DB.projectConfigurationField kept
                     ]
              )
              (Just (O.fieldEquals projectKeyField project))
            pure (Right ())

{- | Puts the project's repository in another folder, or changes whether
Lockstep creates it or adopts an existing one: correcting a wrong choice. The
old folder is no longer shared (nothing in it is changed or removed) and the
repository is set up again in the new one. Saving the same folder again
authorizes it afresh: the directory now there (another repository, or a link
that now leads elsewhere) is accepted as the project's.

The repository's row is locked, so a setup in progress finishes first and the
change is never undone by its result. The new request is published once the
change is committed.
-}
changeRepository :: O.MonadOrville m => FilePath -> ProjectId -> RepositoryId -> ValidSetup -> m (Either CreateRefusal ())
changeRepository stateDirectory project repository setup = do
  changed <- authorizeChange project repository setup
  publishFolders stateDirectory
  pure changed

-- | The change of a repository's folder, in one transaction; nothing is published.
authorizeChange :: O.MonadOrville m => ProjectId -> RepositoryId -> ValidSetup -> m (Either CreateRefusal ())
authorizeChange project repository setup =
  O.withTransaction $ do
    lockFolders
    clash <- folderClash (Just repository) (validFolder setup)
    -- Checked here, with folders locked, as a run starts (R2-B7): never between the check and the change.
    engaged <- engineeringEngaged project
    case clash of
      Just refusal -> pure (Left refusal)
      Nothing | engaged -> pure (Left (CreateRefusal 1 (T.pack "The Engineer is working in this repository, or waiting for your answer about it. Stop that run first.")))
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
                  , configCloneSource = configCloneSource chosen
                  }
                :| []
            )
            (Just (O.fieldEquals projectKeyField project))
        current <- lockRepository repository
        for_ current $ \r -> do
          request <- newRequest
          O.updateEntity DB.repositoryTable repository $
            (DB.entity r)
              { Repository.repositoryPath = validFolder setup
              , Repository.repositoryOrigin = validOrigin setup
              , Repository.repositorySetup = Repository.AwaitingAccess
              , Repository.repositoryInspection = Nothing
              , Repository.repositoryAwaits = request
              , Repository.repositoryGrant = Repository.nextFolderGrant (Repository.repositoryGrant (DB.entity r))
              , Repository.repositoryGitIdentity = Nothing
              , Repository.repositoryStaged = Nothing
              , -- Another folder or repository: writing to it needs its own permission, and
                -- Lockstep's development branch starts again from what it holds.
                Repository.repositoryWriteGrant = Nothing
              , Repository.repositoryDevelopmentHead = Nothing
              , Repository.repositorySeenGitDirectory = Nothing
              , Repository.repositoryCandidateGitDirectory = Nothing
              }
        pure (Right ())

{- | Sets a failed repository up again: once committed, a new request for the
folders, so the launcher checks the folder afresh, and the setup waits for its
answer (not an earlier refusal).
-}
retrySetup :: O.MonadOrville m => FilePath -> RepositoryId -> m ()
retrySetup stateDirectory repository = do
  authorizeRetry repository
  publishFolders stateDirectory

-- | The retry, in one transaction; nothing is published.
authorizeRetry :: O.MonadOrville m => RepositoryId -> m ()
authorizeRetry repository =
  O.withTransaction $ do
    lockFolders
    found <- lockRepository repository
    for_ found $ \r ->
      case Repository.repositorySetup (DB.entity r) of
        Repository.SetupFailed _ -> do
          request <- newRequest
          O.updateFields
            DB.repositoryTable
            ( O.setField Repository.setupStatusField Repository.StatusAwaitingAccess
                :| [O.setField Repository.mountGenerationField request]
            )
            (Just (O.fieldEquals repositoryKeyField repository))
        _ -> pure ()

{- | As the service starts: every repository waits for a new answer about its
folder, so a ready one is recognized again (or not) from the folder as it is
now; until then it stays as it was, except that what this service saw of its
Git directory before is forgotten ('Repository.SeenGitDirectory'): nothing
reads it without the launcher until an answer confirms it again. Then the
request is published.
-}
recheckFolders :: O.MonadOrville m => FilePath -> m ()
recheckFolders stateDirectory = do
  O.withTransaction $ do
    lockFolders
    request <- newRequest
    O.updateFields
      DB.repositoryTable
      ( O.setField Repository.mountGenerationField request
          :| [O.setField DB.repositorySeenGitDirectoryField Nothing, O.setField DB.repositoryCandidateGitDirectoryField Nothing]
      )
      Nothing
  publishFolders stateDirectory

{- | Before Lockstep writes in a repository (R2-B7): it waits for a new answer
about the project's folder, so the launcher measures the Git directory there
afresh (its host identity: another directory put in its place, even a clone
sharing every commit, differs). Only the same folders are asked about, which
the launcher answers without restarting the service. Admission then refuses
until that answer is in, and after it unless it names the recognized directory.
-}
recheckProjectFolder :: O.MonadOrville m => FilePath -> ProjectId -> m ()
recheckProjectFolder stateDirectory project = do
  O.withTransaction $ do
    lockFolders
    engineer <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project))
    for_ engineer $ \e -> do
      request <- newRequest
      O.updateFields
        DB.repositoryTable
        (O.setField Repository.mountGenerationField request :| [])
        (Just (O.fieldEquals DB.repositoryEngineerField (DB.entityKey e)))
  publishFolders stateDirectory

{- | 'recheckProjectFolder', then waits (up to 60 s) for the launcher's
answer. Admission refuses until it is in, so a caller that goes on without it
is refused, never admitted on an earlier answer.
-}
askAboutFolderAgain :: O.MonadOrville m => FilePath -> ProjectId -> m ()
askAboutFolderAgain stateDirectory project = do
  recheckProjectFolder stateDirectory project
  let
    wait tries = do
      answered <- folderAnswered stateDirectory project
      unless (answered || tries <= (0 :: Int)) (liftIO (threadDelay 500000) >> wait (tries - 1))
  wait 120

-- | Whether the launcher has answered the request the project's repository waits for.
folderAnswered :: O.MonadOrville m => FilePath -> ProjectId -> m Bool
folderAnswered stateDirectory project = do
  engineer <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project))
  repository <- maybe (pure Nothing) repositoryOfEngineer engineer
  decisions <- liftIO (readDecisions stateDirectory)
  pure $ case (repository, decisions) of
    (Just r, Decided generation _) -> generation >= Repository.repositoryAwaits (DB.entity r)
    _ -> False
 where
  repositoryOfEngineer e =
    O.findFirstEntityBy DB.repositoryTable (O.where_ (O.fieldEquals DB.repositoryEngineerField (DB.entityKey e)))

{- | A new request's number. Taken with folders locked, so a request published
later (also with folders locked) is never numbered below it.
-}
newRequest :: O.MonadOrville m => m Repository.MountGeneration
newRequest =
  Repository.MountGeneration <$> O.sequenceNextValue DB.mountRequestSequence

{- | Publishes the folders the committed repositories need, as a new request
when the current one does not serve them (see 'publishDesired'); the launcher
applies it. Called after every authorization commits and on every round of
'reconcile', so an authorization committed just before an interruption is
still published; an authorization that was not committed never is.

While an engineering run is active, a request for other folders than the
current one is not published: the launcher applies a change of folders by
restarting the service, which would interrupt the run. It is published by the
first round after the run ends. A request for the same folders (asking about
them again, as after a restart) is published as usual: the launcher answers it
without restarting anything; so is asking again about the current folders
alone, when some repository awaits a newer answer ('reaskCurrent'), so a
project's folder can be measured afresh (as every Start and Resume does)
while another project's folder change waits. A run starts with folders locked
too, so it never starts between the check and the publication.
-}
publishFolders :: O.MonadOrville m => FilePath -> m ()
publishFolders stateDirectory =
  O.withTransaction $ do
    lockFolders
    active <- activeRunExists
    repositories <- O.findEntitiesBy DB.repositoryTable mempty
    current <- liftIO (readDesired stateDirectory)
    let
      requests = fmap folderRequest repositories
      sameFolders = fmap snd current == Just (renderFolders requests)
      awaited = L.foldl' max (Repository.MountGeneration 0) (fmap (Repository.repositoryAwaits . DB.entity) repositories)
    if not active || sameFolders
      then publishDesired stateDirectory awaited newRequest requests
      else reaskCurrent stateDirectory awaited

{- | The owner allows Lockstep to write in an adopted repository, or no longer
does. What Lockstep writes there is only ever its own branch
(@refs/heads/lockstep/*@) and the objects it needs: never the owner's
checkout, index, uncommitted changes or other refs, and nothing is pushed.
The grant is recorded with who gave it; the folder is asked for again with the
new access, and the repository waits for the launcher's answer about it
(engineering is admitted only with that answer, for the same directory and Git
directory). Refused while the project's Engineer is working or waiting for a
person: applying a change of access restarts the service.
-}
setRepositoryWrite :: O.MonadOrville m => FilePath -> HumanId -> RepositoryId -> Bool -> m (Either T.Text ())
setRepositoryWrite stateDirectory human repository allowed = do
  changed <-
    O.withTransaction $ do
      lockFolders
      found <- lockRepository repository
      case found of
        Nothing -> pure (Left (T.pack "This repository is not part of your workspace."))
        Just r -> do
          let
            current = DB.entity r
          project <- projectOfRepository current
          engaged <- maybe (pure False) (engineeringEngaged . DB.entityKey) project
          case () of
            _
              | Repository.repositoryOrigin current /= Repository.AdoptedExisting ->
                  pure (Left (T.pack "Lockstep created this repository, so it always writes its own branch here."))
              | engaged ->
                  pure (Left (T.pack "The Engineer is working in this repository, or waiting for your answer about it. Stop that run first."))
              | otherwise -> do
                  request <- newRequest
                  O.updateEntity DB.repositoryTable (DB.entityKey r) $
                    current
                      { Repository.repositoryWriteGrant = if allowed then Just human else Nothing
                      , Repository.repositoryAwaits = request
                      }
                  pure (Right ())
  when (isRight changed) (publishFolders stateDirectory)
  pure changed

{- | The owner allows Lockstep to start version control in an adopted folder
without Git (R4), having reviewed what it holds: the review shown (the
request it was made for) must still be the current one. Lockstep may then
write in the folder: its new @.git@ (a first commit of the reviewed files,
left-out entries excluded) and afterwards its own development branch, as
'setRepositoryWrite' allows; the files themselves are never changed. The
folder is asked for again with that access, and the repository is started
from the answer. Refused while the project's Engineer is engaged.
-}
allowVersionControl :: O.MonadOrville m => FilePath -> HumanId -> RepositoryId -> Int64 -> m (Either T.Text ())
allowVersionControl stateDirectory human repository shown = do
  changed <-
    O.withTransaction $ do
      lockFolders
      found <- lockRepository repository
      case found of
        Nothing -> pure (Left (T.pack "This repository is not part of your workspace."))
        Just r -> do
          let
            current = DB.entity r
          project <- projectOfRepository current
          engaged <- maybe (pure False) (engineeringEngaged . DB.entityKey) project
          case Repository.repositorySetup current of
            Repository.NeedsVersionControl reviewed
              | Repository.repositoryAwaits current /= Repository.MountGeneration shown ->
                  pure (Left (T.pack "The folder was reviewed again after this page was shown. Review what it holds now, then allow it again."))
              | engaged ->
                  pure (Left (T.pack "The Engineer is working on this project, or waiting for your answer about it. Stop that run first."))
              | otherwise -> do
                  request <- newRequest
                  O.updateEntity DB.repositoryTable (DB.entityKey r) $
                    current
                      { Repository.repositorySetup = Repository.StartingVersionControl reviewed
                      , Repository.repositoryWriteGrant = Just human
                      , Repository.repositoryAwaits = request
                      }
                  pure (Right ())
            _ -> pure (Left (T.pack "This folder is not waiting for version control to be started."))
  when (isRight changed) (publishFolders stateDirectory)
  pure changed

-- | Whether the project has a run working, waiting for a person or paused.
engineeringEngaged :: O.MonadOrville m => ProjectId -> m Bool
engineeringEngaged project =
  isJust
    <$> O.findFirstEntityBy
      DB.runTable
      ( O.where_
          ( O.andExpr
              (O.fieldEquals DB.runProjectField project)
              (O.fieldIn DB.runStageField (Planning :| [Implementing, Verifying, Reviewing, Accepting, Attention, Paused]))
          )
      )

{- | Whether the folders the committed repositories need differ from the
ones last published: a change of folders waits ('publishFolders' defers it
while anything executes), and applying it restarts the service. The scheduler
drains for it: nothing new starts until it is applied.
-}
folderChangeWaiting :: O.MonadOrville m => FilePath -> m Bool
folderChangeWaiting stateDirectory = do
  repositories <- O.findEntitiesBy DB.repositoryTable mempty
  current <- liftIO (readDesired stateDirectory)
  pure (fmap snd current /= Just (renderFolders (fmap folderRequest repositories)))

{- | Whether anything may still be executing: a run in an active stage (it
holds its project's repository), or an invocation not known to have ended
(R2-B6), whatever its run's stage. While so, nothing restarts the service.
-}
activeRunExists :: O.MonadOrville m => m Bool
activeRunExists = do
  run <- O.findFirstEntityBy DB.runTable (O.where_ (O.fieldIn DB.runStageField (Planning :| [Implementing, Verifying, Reviewing, Accepting])))
  invocation <- O.findFirstEntityBy DB.invocationTable (O.where_ openInvocation)
  pure (isJust run || isJust invocation)

{- | Writer ownership outlives a stopped run until process termination is
confirmed. Conversation invocations have no run and do not own the writer.
-}
openRunOwners :: O.MonadOrville m => m [DB.Entity E.Run]
openRunOwners = do
  open <- O.findEntitiesBy DB.invocationTable (O.where_ openInvocation)
  catMaybes <$> traverse (O.findEntity DB.runTable) (mapMaybe (E.invocationRunId . DB.entity) open)

openInvocation :: Expr.BooleanExpr
openInvocation =
  O.fieldIn E.invocationStateField (E.InvocationRunning :| [E.InvocationUnsettled])

folderRequest :: DB.Entity Repository.Repository -> MountRequest
folderRequest r =
  let
    repository = DB.entity r
  in
    MountRequest
      { mountPath = Repository.repositoryPath repository
      , mountAccess = if Repository.writable repository then Repository.ReadWrite else Repository.ReadOnly
      , mountIntent =
          case Repository.repositoryOrigin repository of
            Repository.CreatedByLockstep -> MountCreate
            Repository.AdoptedExisting -> MountAdopt
      , mountGrant = Repository.grantToken (DB.entityKey r) (Repository.repositoryGrant repository)
      }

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
current request ('settleSetup'), then publishes what the committed
repositories need, if it has not been published.
-}
reconcile :: O.MonadOrville m => FilePath -> m ()
reconcile stateDirectory = do
  decisions <- liftIO (readDecisions stateDirectory)
  repositories <- O.findEntitiesBy DB.repositoryTable mempty
  for_ repositories $ \r ->
    settleSetup stateDirectory r $
      case decisions of
        Decided generation byPath -> Answer generation <$> Map.lookup (Repository.repositoryPath (DB.entity r)) byPath
        Undecided -> Nothing
  publishFolders stateDirectory

{- | Sets the repository up when the launcher made its folder available, and
records refusals. A ready repository is settled from the answer to the
request it waits for (after a restart, a new one), never while that answer is
pending: a folder that is no longer available (a drive that is not connected,
a folder that was moved) is reported so it can be tried again, and another Git
directory in the folder than the one recognized ('Repository.GitIdentity')
needs the folder to be authorized again.

What was read (the row and the answer) may be out of date by the time this
runs: the row is locked and read again, nothing happens unless it is still the
same setup attempt (folder, authorization, request awaited, state), and an
answer to a request older than the one the attempt waits for is ignored. A
change of folder or a retry waits for the lock, so this result cannot undo it.
-}
settleSetup :: O.MonadOrville m => FilePath -> DB.Entity Repository.Repository -> Maybe Answer -> m ()
settleSetup stateDirectory seen answer = do
  followUp <-
    O.withTransaction $ do
      -- In the order authorizations take them: folders, then the row.
      lockFolders
      current <- lockRepository (DB.entityKey seen)
      case current of
        Nothing -> pure NothingMore
        Just r -> do
          let
            repository = DB.entity r
            path = Repository.repositoryPath repository
            decision =
              case answer of
                Just (Answer generation status) | generation >= Repository.repositoryAwaits repository -> Just status
                _ -> Nothing
          if setupAttempt (DB.entity seen) /= setupAttempt repository
            then pure NothingMore
            else case Repository.repositorySetup repository of
              Repository.AwaitingAccess -> do
                visible <- liftIO (doesDirectoryExist (hostPathToFilePath path))
                case decision of
                  Just (MountRefused reason) -> NothingMore <$ recordFailure r reason
                  Just (MountReady git staged) | visible -> setUp r git staged
                  _ -> pure NothingMore
              -- Allowed by its owner: the folder's repository is started from what they reviewed.
              Repository.StartingVersionControl reviewed -> do
                visible <- liftIO (doesDirectoryExist (hostPathToFilePath path))
                case decision of
                  Just (MountRefused reason) -> NothingMore <$ recordFailure r reason
                  Just (MountReady git staged) | visible -> startRepository r git staged (Just reviewed)
                  _ -> pure NothingMore
              -- Waits for its owner's review.
              Repository.NeedsVersionControl _ -> pure NothingMore
              Repository.SetupReady ->
                NothingMore <$ case decision of
                  Just (MountRefused reason) -> recordFailure r (T.pack "The folder is no longer available. " <> reason)
                  Just (MountReady git _) -> do
                    present <- liftIO (doesPathExist (hostPathToFilePath path <> "/.git"))
                    seenHere <- liftIO (seenGitDirectory path)
                    case (Repository.repositoryGitIdentity repository, git) of
                      _ | not present -> recordFailure r (T.pack "The folder is not available, or no longer holds the repository. Connect the drive or restore the folder, then try again.")
                      (Just recognized, Just seenNow) | recognized /= seenNow -> recordFailure r differentRepository
                      (Nothing, Just seenNow) -> confirmSeen r repository {Repository.repositoryGitIdentity = Just seenNow} seenHere
                      (Just _, Just _)
                        | isNothing (Repository.repositorySeenGitDirectory repository) -> confirmSeen r repository seenHere
                      _ -> pure ()
                  Nothing -> pure ()
              Repository.SetupFailed _ -> pure NothingMore
  case followUp of
    NothingMore -> pure ()
    {- Filled at once if it can be; whether it was is decided at the next answer
    ('startRepository'), which fills what is still missing first. -}
    PublishStaged path token fill -> do
      published <- liftIO (publishStaged path token)
      when (isRight published) (void (liftIO (fillPublished fill path)))
    CloneInto r path token source branch -> do
      -- Bound to the folder's authorization this attempt was made under: the launcher clones only into the directory bound to it.
      cloned <- liftIO (cloneRepository stateDirectory path (Repository.grantToken (DB.entityKey r) (Repository.repositoryGrant (DB.entity r))) token (cloneSourceToText source) (branchNameToText <$> branch))
      O.withTransaction $ do
        lockFolders
        current <- lockRepository (DB.entityKey r)
        for_ current $ \now ->
          -- Recorded only for the same setup attempt, not yet built: a change or retry meanwhile begins again.
          when
            ( setupAttempt (DB.entity now) == setupAttempt (DB.entity r)
                && isNothing (Repository.repositoryStaged (DB.entity now))
                && isNothing (Repository.repositoryGitIdentity (DB.entity now))
            )
            $ case cloned of
              Left reason ->
                recordFailure now (T.pack "Lockstep could not clone the repository (" <> reason <> T.pack "). Check the address, and that Git on this computer can clone it: for a private repository, sign in to its host there (for example with gh auth login). Then choose Try again.")
              Right () -> do
                made <- liftIO (directoryIdentity (startingDirectory path token))
                case made of
                  Nothing -> recordFailure now (T.pack "Lockstep could not prepare the cloned repository in the folder. Choose Try again.")
                  Just identity -> waitForAnswer now (DB.entity now) {Repository.repositoryStaged = Just (Repository.StagedDirectory identity)}

-- | What identifies one attempt at setting a repository up: a change or retry makes another.
setupAttempt :: Repository.Repository -> (HostPath, Repository.RepositoryOrigin, Repository.FolderGrant, Repository.MountGeneration, Repository.SetupStatus)
setupAttempt x =
  ( Repository.repositoryPath x
  , Repository.repositoryOrigin x
  , Repository.repositoryGrant x
  , Repository.repositoryAwaits x
  , Repository.setupStatus (Repository.repositorySetup x)
  )

{- | An answer confirming the recognized Git directory, taken while this
service does not yet know which directory it sees there
('Repository.SeenGitDirectory'). It confirms what the service sees now only if
the service saw that same directory before the answered request was made
('Repository.repositoryCandidateGitDirectory'): the launcher then measured
that directory too, since it stayed in place throughout. Otherwise what is
seen now becomes the candidate and the folder is asked about again. A directory
replaced after the launcher answered is so never taken as confirmed by that
answer. Where the service cannot see the directory at all, nothing is
confirmed and nothing is asked again: nothing reads the repository without
the launcher ('Lockstep.Conversation').
-}
confirmSeen :: O.MonadOrville m => DB.Entity Repository.Repository -> Repository.Repository -> Maybe Repository.SeenGitDirectory -> m ()
confirmSeen r changed seenHere =
  case (Repository.repositoryCandidateGitDirectory changed, seenHere) of
    (_, Nothing) ->
      O.updateEntity DB.repositoryTable (DB.entityKey r) changed {Repository.repositorySeenGitDirectory = Nothing, Repository.repositoryCandidateGitDirectory = Nothing}
    (Just before, Just now)
      | before == now ->
          O.updateEntity DB.repositoryTable (DB.entityKey r) changed {Repository.repositorySeenGitDirectory = Just now, Repository.repositoryCandidateGitDirectory = Nothing}
    (_, Just now) ->
      waitForAnswer r changed {Repository.repositorySeenGitDirectory = Nothing, Repository.repositoryCandidateGitDirectory = Just now}

-- | Records the repository as changed, waiting for the launcher's answer to a new request.
waitForAnswer :: O.MonadOrville m => DB.Entity Repository.Repository -> Repository.Repository -> m ()
waitForAnswer r changed = do
  request <- newRequest
  O.updateEntity DB.repositoryTable (DB.entityKey r) changed {Repository.repositoryAwaits = request}

{- | What a settled setup leaves to do once its transaction is committed:
publishing the repository Lockstep built, now that its directory's host
identity is recorded (so a crash between the two finds the binding), and
checking a published clone out; or cloning a remote repository, which can take
minutes and so is never done while the folders are locked.
-}
data FollowUp
  = NothingMore
  | PublishStaged FilePath T.Text Fill
  | CloneInto (DB.Entity Repository.Repository) FilePath T.Text CloneSource (Maybe BranchName)

{- | What a published repository still needs in its folder: a clone's working
tree is checked out; an adopted folder's files are already there, so only its
index is made; a new repository's empty tree needs nothing.
-}
data Fill
  = NothingToFill
  | CheckOut
  | IndexOnly

{- | Gives a published repository what its folder still needs: done, or why
not. Repeated at the answer after publication until it is done, and the
repository is ready only then ('startRepository').
-}
fillPublished :: Fill -> FilePath -> IO (Either T.Text ())
fillPublished fill path =
  case fill of
    NothingToFill -> pure (Right ())
    CheckOut -> checkOutPublished path
    IndexOnly -> indexPublished path

fillFailed :: Fill -> T.Text -> T.Text
fillFailed fill reason =
  case fill of
    CheckOut
      | T.pack "checkout-path-linked" `T.isPrefixOf` reason ->
          T.pack "The repository was cloned, but a folder on the way to some of its files is a link ("
            <> reason
            <> T.pack "). Lockstep never reads or writes through a link: move the link aside (what it points to is left as it is), then choose Try again."
    CheckOut
      | T.pack "checkout-index-diverged" `T.isPrefixOf` reason ->
          T.pack "The repository was cloned, but its index no longer matches the cloned commit ("
            <> reason
            <> T.pack "). Lockstep does not change what is staged: restore the index to the cloned commit (for example with git reset), then choose Try again."
    CheckOut ->
      T.pack "The repository was cloned, but its files could not all be checked out into the folder ("
        <> reason
        <> T.pack "). Lockstep never overwrites a file that is already there: move away the files named (or restore them as cloned), then choose Try again."
    _ -> T.pack "The repository was made, but Lockstep could not prepare its index in the folder (" <> reason <> T.pack "). Choose Try again."

differentRepository :: T.Text
differentRepository =
  T.pack "The folder now holds a different repository than the one this project was set up with. "
    <> T.pack "If that is the repository you want, save the project's configuration again to authorize it; otherwise restore the original repository and try again."

{- | Sets the repository up: a new project's folder first gets its repository
('startRepository'); then the repository is observed, and if it was seen
before it must be the same repository (the same Git directory on the host,
which holds the commit it had); then its ownership is decided, and only then
is its worktree read. Nothing in the folder is written to, except to create a
new project's repository.
-}
setUp :: O.MonadOrville m => DB.Entity Repository.Repository -> Maybe Repository.GitIdentity -> Maybe Staged -> m FollowUp
setUp r git staged =
  case (Repository.repositoryInspection (DB.entity r), Repository.repositoryOrigin (DB.entity r)) of
    (Nothing, Repository.CreatedByLockstep) -> startRepository r git staged Nothing
    _ -> NothingMore <$ inspect r git

{- | A new project's repository, bound to the start that built it before
anything can take its place. Each step is one answer of the launcher's:

1. The folder (empty, or holding only this start's unfinished build) gets the
   repository, built in its starting directory and not yet published; the
   directory is identified as the service sees it, and a new answer is asked
   for.
2. The answer names that starting directory and its host identity. If the
   directory the service sees is still the one it built, that host identity is
   recorded as the repository's 'Repository.GitIdentity', and once that is
   committed the directory is renamed to @.git@ (a rename keeps the identity).
3. The answer after that must find @.git@ with that very identity; only then
   is the repository observed and recorded as ready. Anything else in its place
   (another repository, even a copy) is refused.

An interrupted start resumes from what was recorded: an unbound build is
begun again; a bound one that was not renamed yet is renamed, if the answer
still finds it.
-}
startRepository :: O.MonadOrville m => DB.Entity Repository.Repository -> Maybe Repository.GitIdentity -> Maybe Staged -> Maybe FolderInventory -> m FollowUp
startRepository r git staged adopting = do
  let
    repository = DB.entity r
    path = hostPathToFilePath (Repository.repositoryPath repository)
    token = identityText (DB.entityKey r)
    starting = startingDirectory path token
    ours (Staged name _) = name == T.pack (startingName token)
    askAgain = waitForAnswer r
  project <- projectOfRepository repository
  let
    config = Project.projectConfiguration . DB.entity <$> project
    branch = maybe (T.pack "main") branchNameToText (config >>= configBaseBranch)
    -- A remote repository's clone, or an adopted folder's files, rather than a new empty repository.
    cloneFrom = config >>= \c -> if configRepository c == RemoteRepository && isNothing adopting then configCloneSource c else Nothing
    fill
      | isJust adopting = IndexOnly
      | isJust cloneFrom = CheckOut
      | otherwise = NothingToFill
    built made =
      case made of
        Left reason -> NothingMore <$ recordFailure r reason
        Right () -> do
          identified <- liftIO (directoryIdentity starting)
          case identified of
            Nothing -> NothingMore <$ recordFailure r (T.pack "Lockstep could not prepare the repository in the folder. Choose Try again.")
            Just identity -> NothingMore <$ askAgain repository {Repository.repositoryStaged = Just (Repository.StagedDirectory identity)}
  published <- liftIO (doesPathExist (path <> "/.git"))
  case (Repository.repositoryGitIdentity repository, published) of
    (Just bound, True) ->
      case git of
        Just seenNow | seenNow == bound -> do
          -- A published repository gets what it still needs now, and is ready only once it has it all.
          filled <- liftIO (fillPublished fill path)
          case filled of
            Left reason -> NothingMore <$ recordFailure r (fillFailed fill reason)
            Right () -> NothingMore <$ inspect r git
        Just _ -> NothingMore <$ recordFailure r replacedWhileStarting
        Nothing -> NothingMore <$ askAgain repository
    (Just bound, False) ->
      case staged of
        Just s@(Staged _ identity) | ours s && identity == bound -> PublishStaged path token fill <$ askAgain repository
        _ -> NothingMore <$ recordFailure r replacedWhileStarting
    (Nothing, _) -> do
      seenHere <- liftIO (directoryIdentity starting)
      case (Repository.repositoryStaged repository, staged) of
        (Just (Repository.StagedDirectory recorded), Just s@(Staged _ identity))
          | ours s && seenHere == Just recorded && not published ->
              PublishStaged path token fill
                <$ askAgain repository {Repository.repositoryGitIdentity = Just identity, Repository.repositoryStaged = Nothing}
        _ ->
          case adopting of
            Just reviewed
              | published -> NothingMore <$ recordFailure r gitAppeared
              | otherwise -> built =<< liftIO (adoptFiles path token branch reviewed)
            Nothing -> do
              ready <- liftIO (startable path token)
              case (ready, cloneFrom) of
                (Left reason, _) -> NothingMore <$ recordFailure r reason
                (Right (), Just source) -> pure (CloneInto r path token source (config >>= configBaseBranch))
                (Right (), Nothing) -> built =<< liftIO (createRepository path token project)

{- | The adopted folder's repository, built from its files as its owner
reviewed them (R4): refused, with nothing left behind, if the folder changed
since, or if anything else would be committed.
-}
adoptFiles :: FilePath -> T.Text -> T.Text -> FolderInventory -> IO (Either T.Text ())
adoptFiles path token branch reviewed = do
  now <- Time.getCurrentTime
  let
    meta = CommitMeta {metaMessage = T.pack "Start version control (Lockstep)\n\nThe folder's files as its owner reviewed them; likely secrets, generated content, large files and nested repositories are left out (.git/info/exclude).\n", metaEpoch = floor (utcTimeToPOSIXSeconds now)}
    check staged = do
      current <- readInventory path
      pure (either (const False) (\found -> approves reviewed found staged) current)
  made <- stageAdoptedFiles path token branch (excludeLines reviewed) check meta
  pure $ case made of
    Right _ -> Right ()
    Left code
      | code == T.pack "not-approved" -> Left changedSinceReview
      | otherwise -> Left (T.pack "Lockstep could not start version control in the folder (" <> code <> T.pack "). Nothing in it was changed. Choose Try again.")

changedSinceReview :: T.Text
changedSinceReview =
  T.pack "The folder's contents changed after you reviewed them, so version control was not started and nothing in the folder was changed. Choose Try again to review them again."

gitAppeared :: T.Text
gitAppeared =
  T.pack "The folder now has a Git repository of its own, so Lockstep did not start another. Choose Try again to adopt that repository as it is."

replacedWhileStarting :: T.Text
replacedWhileStarting =
  T.pack "Something else took the place of the repository Lockstep was creating in this folder, so it was not used. "
    <> T.pack "Choose a new, empty folder for the project (or empty this one), then save the project's configuration again."

-- | The repository as it is now: observed, recognized and registered (see 'setUp').
inspect :: O.MonadOrville m => DB.Entity Repository.Repository -> Maybe Repository.GitIdentity -> m ()
inspect r git = do
  let
    repository = DB.entity r
    path = hostPathToFilePath (Repository.repositoryPath repository)
  observed <- liftIO (observeRepository path Nothing)
  gitThere <- liftIO (doesPathExist (path <> "/.git"))
  case observed of
    -- An adopted folder without Git: its owner reviews what is there before anything is written (R4).
    Left NotAGitRepository
      | Repository.repositoryOrigin repository == Repository.AdoptedExisting && not gitThere -> do
          inventory <- liftIO (readInventory path)
          case inventory of
            Left reason -> recordFailure r reason
            Right found
              | inventoryComplete found -> O.updateEntity DB.repositoryTable (DB.entityKey r) repository {Repository.repositorySetup = Repository.NeedsVersionControl found}
              | otherwise -> recordFailure r tooManyEntries
    Left refusal -> recordFailure r =<< refusalText refusal
    Right observation -> do
      same <- liftIO (sameRepository path observation (Repository.repositoryInspection repository))
      let
        sameGitDirectory =
          case (Repository.repositoryGitIdentity repository, git) of
            (Just recognized, Just seenNow) -> recognized == seenNow
            _ -> True
      if same && sameGitDirectory
        then register r observation git
        else recordFailure r differentRepository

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

{- | Records the repository as ready, recognized from now on by its Git
directory's host identity. A repository the launcher saw no Git directory in
(a new project's, created after its answer) waits for a new request, whose
answer names it.
-}
register :: O.MonadOrville m => DB.Entity Repository.Repository -> RepositoryObservation -> Maybe Repository.GitIdentity -> m ()
register r observation git = do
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
        Right worktree -> do
          let
            recognized = git <|> Repository.repositoryGitIdentity repository
          {- The Git directory as this service sees it now: a candidate, confirmed
          only by the answer to the new request made with it ('confirmSeen'). An
          answer that did not name the Git directory is asked again too. -}
          candidate <- maybe (pure Nothing) (const (liftIO (seenGitDirectory (Repository.repositoryPath repository)))) git
          awaits <-
            if isNothing recognized || isJust candidate
              then newRequest
              else pure (Repository.repositoryAwaits repository)
          O.updateEntity DB.repositoryTable (DB.entityKey r) $
            repository
              { Repository.repositorySetup = Repository.SetupReady
              , Repository.repositoryGitIdentity = recognized
              , Repository.repositorySeenGitDirectory = Nothing
              , Repository.repositoryCandidateGitDirectory = candidate
              , Repository.repositoryAwaits = awaits
              , Repository.repositoryInspection =
                  Just
                    Repository.Inspection
                      { Repository.inspectionObservation = observation
                      , Repository.inspectionBranch = worktreeBranch worktree
                      , Repository.inspectionHead = worktreeHead worktree
                      , Repository.inspectionDirty = worktreeDirty worktree
                      }
              }

{- | A new project's folder must be empty; its repository, with one empty
commit, is built in its starting directory ('stageRepository') and left
there for 'startRepository' to bind and publish. What an interrupted start of
this repository left (the token is the repository's id) that was never bound
is begun again. Anything else, including any other repository and a
repository this start published but never bound, is refused and never
written to.
-}
createRepository :: FilePath -> T.Text -> Maybe (DB.Entity Project.Project) -> IO (Either T.Text ())
createRepository path token project = do
  let
    config = Project.projectConfiguration . DB.entity <$> project
    branch = maybe (T.pack "main") branchNameToText (config >>= configBaseBranch)
  ready <- startable path token
  either (pure . Left) (const (start branch)) ready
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
    made <- stageRepository path token branch meta
    pure (either (Left . gitProblem) (const (Right ())) made)

{- | Whether a new repository (built or cloned) may be started in the folder:
it is empty, or holds only this start's unfinished build. Anything else,
including any other repository and one this start published but never bound,
is refused and never written to.
-}
startable :: FilePath -> T.Text -> IO (Either T.Text ())
startable path token = do
  listed <- try (listDirectory path)
  let
    notEmpty = Left (T.pack "The folder is not empty. Choose a new or empty folder, or adopt it as an existing project instead.")
    -- An earlier clone attempt's directory, which the launcher removes once that attempt has ended ('cloneRepository').
    attempt entry = cloneName (T.unpack token <> "-") `L.isPrefixOf` entry
    contents = L.filter (not . attempt) <$> listed
  case contents of
    Left (_ :: IOException) -> pure (Left (T.pack "Lockstep cannot read the project folder."))
    Right [] -> pure (Right ())
    Right [entry] | entry == startingName token -> pure (Right ())
    Right [entry] | entry == ".git" -> do
      ours <- startedBy path token
      pure $
        if ours
          then Left (T.pack "This folder holds a repository Lockstep began but could not confirm as the one it built, so it is not used. Empty the folder or choose another, then save the project's configuration again.")
          else notEmpty
    Right _ -> pure notEmpty

-- | The folder's Git directory as this service sees it now ('Repository.SeenGitDirectory').
seenGitDirectory :: HostPath -> IO (Maybe Repository.SeenGitDirectory)
seenGitDirectory path =
  fmap Repository.SeenGitDirectory <$> directoryIdentity (hostPathToFilePath path <> "/.git")

recordFailure :: O.MonadOrville m => DB.Entity Repository.Repository -> T.Text -> m ()
recordFailure r reason =
  O.updateEntity DB.repositoryTable (DB.entityKey r) ((DB.entity r) {Repository.repositorySetup = Repository.SetupFailed reason})

-- | The refusal as a sentence, naming the project that owns a conflicting repository.
tooManyEntries :: T.Text
tooManyEntries =
  T.pack "This folder is not under version control and holds more than "
    <> T.pack (Text.Show.show maxEntries)
    <> T.pack " files and folders, or more than 1 GiB in the files a first commit would hold, more than Lockstep reviews before starting version control. Start Git in it yourself (git init, then a first commit), then choose Try again to adopt it as an existing repository."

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
