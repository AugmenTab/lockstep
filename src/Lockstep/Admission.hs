{- | Whether a project's repository may be engineered now: the gate a run
passes when it starts, and again when it writes (the Supervisor's acceptance).

Each time, everything is checked as it is at that moment, never as it was
recorded once:

* the project's configuration is usable;
* the repository was set up and is ready, and Lockstep may write to it (a
  repository Lockstep created, or an existing one whose owner allowed it);
* the launcher's current answer shares exactly this folder, holding the Git
  directory recognized when it was set up (its host identity);
* the folder still holds that repository (the same Git directory, which holds
  the commit seen then: 'sameRepository');
* the project's development branch is where Lockstep last put it. On the
  first run it is made, at the base branch's commit (or @HEAD@'s), and
  recorded; a branch of that name Lockstep has no record of making is never
  taken over, wherever it points.

Every caller first has the launcher measure the folder afresh
('Lockstep.Projects.askAboutFolderAgain'), so even the first write (making
the branch) is bound to the folder as it is then.
-}
module Lockstep.Admission
  ( Admitted (..)
  , admit
  , admitMoved
  ) where

import Data.Map.Strict qualified as Map
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import System.Directory (doesDirectoryExist)
import System.IO (FilePath)

import Lockstep.Data.BranchName (branchNameToText)
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.HostPath (hostPathToFilePath)
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.ProjectConfiguration (ProjectConfiguration (..), configurationProblem)
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Database qualified as DB
import Lockstep.Effects.Git (observeRepository)
import Lockstep.Effects.GitSupervisor (branchCommit, branchHead, createBranch)
import Lockstep.Kernel.GitBasis (CommitId, commitIdFromText, commitIdText, developmentBranch)
import Lockstep.Kernel.Identity (ProjectId)
import Lockstep.Mounts (Decisions (..), MountStatus (..), readDecisions)
import Lockstep.Projects (sameRepository)

-- | An admitted repository: its row, its folder as the service sees it, and its development branch's commit.
data Admitted
  = Admitted
  { admittedProject :: DB.Entity Project.Project
  , admittedRepository :: DB.Entity Repository.Repository
  , admittedPath :: FilePath
  , admittedHead :: CommitId
  }

admit :: O.MonadOrville m => FilePath -> ProjectId -> m (Either T.Text Admitted)
admit stateDirectory project =
  admitWith stateDirectory project developmentHead

{- | Admission of a repository whose development branch a run already moved
from its basis to its candidate, before the service could record it (a
recovery, R2-B7): everything 'admit' checks of the repository and its folder,
and the branch must hold exactly that candidate while the recorded head is
still that basis. The admitted head is the candidate.
-}
admitMoved :: O.MonadOrville m => FilePath -> ProjectId -> CommitId -> CommitId -> m (Either T.Text Admitted)
admitMoved stateDirectory project basis candidate =
  admitWith stateDirectory project $ \p r path _ -> do
    current <- liftIO (branchHead path developmentBranch)
    pure $ case (Repository.repositoryDevelopmentHead (DB.entity r), current) of
      (Just recorded, Right (Just h))
        | recorded == basis && h == commitIdText candidate -> Right (Admitted p r path candidate)
      _ -> Left (T.pack "The development branch is not where this run's acceptance left it.")

admitWith ::
  O.MonadOrville m =>
  FilePath ->
  ProjectId ->
  (DB.Entity Project.Project -> DB.Entity Repository.Repository -> FilePath -> ProjectConfiguration -> m (Either T.Text Admitted)) ->
  m (Either T.Text Admitted)
admitWith stateDirectory project headCheck = do
  found <- O.findEntity DB.projectTable project
  engineer <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project))
  repository <-
    maybe
      (pure Nothing)
      (\e -> O.findFirstEntityBy DB.repositoryTable (O.where_ (O.fieldEquals DB.repositoryEngineerField (DB.entityKey (e :: DB.Entity Engineer.Engineer)))))
      engineer
  case (found, repository) of
    (Just p, Just r) -> checkRepository stateDirectory p r headCheck
    _ -> pure (Left (T.pack "The project or its repository no longer exists."))

checkRepository ::
  O.MonadOrville m =>
  FilePath ->
  DB.Entity Project.Project ->
  DB.Entity Repository.Repository ->
  (DB.Entity Project.Project -> DB.Entity Repository.Repository -> FilePath -> ProjectConfiguration -> m (Either T.Text Admitted)) ->
  m (Either T.Text Admitted)
checkRepository stateDirectory p r headCheck = do
  let
    repository = DB.entity r
    config = Project.projectConfiguration (DB.entity p)
    path = hostPathToFilePath (Repository.repositoryPath repository)
  decisions <- liftIO (readDecisions stateDirectory)
  present <- liftIO (doesDirectoryExist path)
  let
    shared =
      case (decisions, Repository.repositoryGitIdentity repository) of
        (Decided generation byPath, Just recognized) ->
          generation >= Repository.repositoryAwaits repository
            && case Map.lookup (Repository.repositoryPath repository) byPath of
              Just (MountReady (Just seenNow) _) -> seenNow == recognized
              _ -> False
        _ -> False
    refuse = pure . Left . T.pack
  case () of
    _
      | Just (_, problem) <- configurationProblem config -> pure (Left (T.pack "The project's configuration cannot be used: " <> problem))
      | Repository.repositorySetup repository /= Repository.SetupReady ->
          refuse "The project's repository is not ready. Open the project to see why."
      | not (Repository.writable repository) ->
          refuse "Lockstep may only read this repository. To let the Engineer work, allow Lockstep to write its own branches in the project's settings."
      | not shared || not present ->
          refuse "The project folder is not shared with Lockstep as it was set up (it may be moving, disconnected or replaced). Wait a moment and try again, or open the project to see its state."
      | otherwise -> do
          observed <- liftIO (observeRepository path Nothing)
          same <- liftIO (either (const (pure False)) (\o -> sameRepository path o (Repository.repositoryInspection repository)) observed)
          if not same
            then refuse "The folder no longer holds the repository this project was set up with."
            else headCheck p r path config

developmentHead :: O.MonadOrville m => DB.Entity Project.Project -> DB.Entity Repository.Repository -> FilePath -> ProjectConfiguration -> m (Either T.Text Admitted)
developmentHead p r path config = do
  let
    repository = DB.entity r
    admitted = Right . Admitted p r path
    branchName = T.unpack developmentBranch
  current <- liftIO (branchHead path developmentBranch)
  case (Repository.repositoryDevelopmentHead repository, current) of
    (_, Left code) -> pure (Left (T.pack "Git could not read the development branch (" <> code <> T.pack ")."))
    (Just recorded, Right (Just h))
      | h == commitIdText recorded -> pure (admitted recorded)
      | otherwise -> pure (Left (T.pack ("The branch " <> branchName <> " was moved outside Lockstep. Lockstep only builds on the commit it accepted last, so it will not continue until the branch is back there.")))
    (Just _, Right Nothing) -> pure (Left (T.pack ("The branch " <> branchName <> " is missing from the repository. Restore it to continue.")))
    (Nothing, Right existing) -> do
      let
        base =
          case configBaseBranch config of
            Just b -> Just (branchNameToText b)
            Nothing -> Repository.inspectionBranch =<< Repository.repositoryInspection repository
      start <- liftIO (maybe (pure (Right Nothing)) (branchCommit path) base)
      case (start >>= maybe (Left (T.pack "no-commit")) Right, existing) of
        -- Lockstep has recorded no branch of its own, so one of that name is not its own, wherever it points.
        (_, Just _) -> pure (Left (T.pack ("A branch " <> branchName <> " already exists that Lockstep has no record of making. Rename or delete it so Lockstep can make its own.")))
        (Left _, _) -> pure (Left (T.pack "The repository has no commit on its base branch to start from."))
        (Right s, Nothing) ->
          case commitIdFromText s of
            Nothing -> pure (Left (T.pack "The base branch's commit could not be read."))
            Just commit -> do
              made <- liftIO (createBranch path developmentBranch s)
              case made of
                Left code -> pure (Left (T.pack "Git could not make the development branch (" <> code <> T.pack ")."))
                Right () -> do
                  O.updateEntity DB.repositoryTable (DB.entityKey r) repository {Repository.repositoryDevelopmentHead = Just commit}
                  pure (admitted commit)
