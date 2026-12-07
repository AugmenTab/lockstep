{- | The Git observation boundary (contract C-P2.1 I3, I4; DG-03 D-3.2a
amended, D-3.7). Runs read-only @git@ commands in this process's filesystem
view and turns the answers into a validated 'RepositoryObservation' or a typed
refusal. Paths are never case-folded: aliases are detected by the physical
identity (device, inode) of the directories, so one directory with two
spellings on a case-insensitive filesystem is one repository, and two
directories on a case-sensitive one are two.

The repository is the owner's, not Lockstep's, so its configuration is not
trusted: every command runs through 'protectedGit', with the repository's
file-system monitor, hooks, content filters and other configured programs
switched off, a fixed environment and a time limit.
-}
module Lockstep.Effects.Git
  ( observeRepository
  , WorktreeState (..)
  , observeWorktreeState
  ) where

import Control.Exception (IOException, try)
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import System.Directory (canonicalizePath, doesDirectoryExist, doesPathExist)
import System.IO (FilePath)
import System.Posix.Files (deviceID, fileID, getFileStatus, getSymbolicLinkStatus, isDirectory)
import Text.Show (show)

import Lockstep.Effects.GitSupervisor (filtersOff, protectedGit)
import Lockstep.Kernel.Repository
  ( AuthoritativeRemote (..)
  , PhysicalId (..)
  , RegistrationRefusal (..)
  , RemoteConfig (..)
  , RemoteIdentity (..)
  , RemoteLocator (..)
  , RepositoryObservation (..)
  , selectAuthoritative
  , settleAuthoritative
  )

-- | One step of the observation; a refusal stops it.
type Observe a = IO (Either RegistrationRefusal a)

{- | Observes the main worktree at the path. The optional remote name is the
operator's choice of authoritative remote (I4).
-}
observeRepository :: FilePath -> Maybe T.Text -> IO (Either RegistrationRefusal RepositoryObservation)
observeRepository path choice = do
  exists <- doesPathExist path
  isDir <- doesDirectoryExist path
  if not exists
    then pure (Left PathNotFound)
    else
      if not isDir
        then pure (Left NotADirectory)
        else do
          -- A directory that changes while it is observed is a refusal, not a crash.
          observed <- tryIO (observeDirectory path choice)
          pure $
            case observed of
              Right result -> result
              Left err -> Left (GitFailed (T.take 200 (T.pack ("filesystem: " <> show err))))

tryIO :: IO a -> IO (Either IOException a)
tryIO =
  try

observeDirectory :: FilePath -> Maybe T.Text -> Observe RepositoryObservation
observeDirectory path choice =
  chain (git path ["rev-parse", "--is-bare-repository", "--is-inside-git-dir", "--is-shallow-repository"]) $ \flags ->
    case flags of
      [bare, insideGitDir, shallow]
        | bare == "true" -> pure (Left BareRepository)
        | insideGitDir == "true" -> pure (Left NotTopLevel)
        | otherwise -> observeWorktree path choice (shallow == "true")
      _ -> pure (Left (GitFailed (T.pack "unexpected rev-parse output")))

observeWorktree :: FilePath -> Maybe T.Text -> Bool -> Observe RepositoryObservation
observeWorktree path choice shallow =
  chain (git path ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-dir", "--git-common-dir"]) $ \dirs ->
    case dirs of
      [top, gitDir, commonDir] -> do
        pathId <- physicalOf path
        topId <- physicalOf top
        gitDirId <- physicalOf gitDir
        commonId <- physicalOf commonDir
        if pathId /= topId
          then pure (Left NotTopLevel)
          else
            if gitDirId /= commonId
              then pure (Left LinkedWorktree)
              else chain (git path ["rev-parse", "--show-superproject-working-tree"]) $ \super ->
                if not (L.null (L.filter (not . L.null) super))
                  then pure (Left Submodule)
                  else do
                    ownGitDir <- ownGitDirectory (top <> "/.git") commonId
                    if not ownGitDir
                      then pure (Left UnsupportedGitLayout)
                      else
                        if shallow
                          then pure (Left ShallowRepository)
                          else do
                            canonical <- canonicalizePath commonDir
                            observeRemotes top choice canonical commonId
      _ -> pure (Left (GitFailed (T.pack "unexpected rev-parse output")))

-- | @<top>/.git@ must be a real directory (not a file or symlink) that is the common directory.
ownGitDirectory :: FilePath -> PhysicalId -> IO Bool
ownGitDirectory dotGit commonId = do
  status <- tryIO (getSymbolicLinkStatus dotGit)
  case status of
    Right s | isDirectory s -> (== commonId) <$> physicalOf dotGit
    _ -> pure False

observeRemotes :: FilePath -> Maybe T.Text -> FilePath -> PhysicalId -> Observe RepositoryObservation
observeRemotes top choice canonical commonId =
  chain (git top ["remote"]) $ \names ->
    chain (fmap sequenceA (traverse (remoteConfig top) (L.filter (not . L.null) names))) $ \configs ->
      case selectAuthoritative choice configs of
        Left refusal ->
          pure (Left refusal)
        Right selection -> do
          settled <-
            case selection of
              Nothing -> pure (Right Nothing)
              Just (name, locators) -> do
                identities <- traverse (resolveLocator top name) locators
                pure (fmap Just (sequenceA identities >>= settleAuthoritative name))
          pure $ do
            authoritative <- settled
            let
              others = L.sort (L.filter (\n -> Just n /= fmap authoritativeName authoritative) (fmap remoteName configs))
            pure
              RepositoryObservation
                { observedCommonDir = T.pack canonical
                , observedPhysical = commonId
                , observedAuthoritative = authoritative
                , observedOtherRemotes = others
                }

remoteConfig :: FilePath -> String -> Observe RemoteConfig
remoteConfig top name =
  chain (git top ["remote", "get-url", "--all", name]) $ \fetch ->
    chain (git top ["remote", "get-url", "--push", "--all", name]) $ \push ->
      pure
        ( Right
            RemoteConfig
              { remoteName = T.pack name
              , remoteFetchUrls = fmap T.pack (L.filter (not . L.null) fetch)
              , remotePushUrls = fmap T.pack (L.filter (not . L.null) push)
              }
        )

{- | A network locator is already an identity. A local one is resolved relative
to the top level and identified by its Git common directory, which must be
the named directory itself (a bare repository or a .git directory) or a main
worktree's top level: a plain directory inside some other repository does not
count.
-}
resolveLocator :: FilePath -> T.Text -> RemoteLocator -> Observe RemoteIdentity
resolveLocator top name locator =
  case locator of
    NetworkLocator host path ->
      pure (Right (NetworkIdentity host path))
    LocalLocator raw -> do
      let
        unresolvable = Left (RemoteUnresolvable name)
        target = if T.pack "/" `T.isPrefixOf` raw then T.unpack raw else top <> "/" <> T.unpack raw
      isDir <- doesDirectoryExist target
      if not isDir
        then pure unresolvable
        else do
          answer <- git target ["rev-parse", "--path-format=absolute", "--git-common-dir", "--show-toplevel"]
          targetId <- physicalOf target
          case answer of
            Right (commonDir : rest) -> do
              commonId <- physicalOf commonDir
              topIds <- traverse physicalOf (L.take 1 (L.filter (not . L.null) rest))
              if targetId == commonId || targetId `L.elem` topIds
                then do
                  canonical <- canonicalizePath commonDir
                  pure (Right (LocalIdentity commonId (T.pack canonical)))
                else pure unresolvable
            _ -> pure unresolvable

physicalOf :: FilePath -> IO PhysicalId
physicalOf path = do
  status <- getFileStatus path
  pure (PhysicalId (toInteger (deviceID status)) (toInteger (fileID status)))

-- | The checked-out branch (none when detached), the HEAD commit (none before the first commit) and whether anything is uncommitted.
data WorktreeState
  = WorktreeState
  { worktreeBranch :: Maybe T.Text
  , worktreeHead :: Maybe T.Text
  , worktreeDirty :: Bool
  }

{- | Reads the worktree's state without changing anything: no optional locks,
so the index is not refreshed, and untracked files count as changes. Every
content filter the repository names is switched off, so files are compared as
raw bytes. Changes inside submodules' own worktrees are not looked at (that
would run Git in the submodule under its own configuration); a submodule moved
to another commit still counts.
-}
observeWorktreeState :: FilePath -> IO (Either RegistrationRefusal WorktreeState)
observeWorktreeState dir = do
  let
    optional args = either (const Nothing) (fmap (T.strip . T.pack) . L.find (not . L.null)) <$> git dir args
  branch <- optional ["symbolic-ref", "--quiet", "--short", "HEAD"]
  headCommit <- optional ["rev-parse", "--quiet", "--verify", "HEAD^{commit}"]
  neutral <- filtersOff dir
  status <-
    case neutral of
      Left code -> pure (Left (GitFailed code))
      Right off -> git dir (off <> ["status", "--porcelain", "--untracked-files=normal", "--ignore-submodules=dirty"])
  pure $ case status of
    Left refusal -> Left refusal
    Right changes ->
      Right
        WorktreeState
          { worktreeBranch = branch
          , worktreeHead = headCommit
          , worktreeDirty = not (L.all L.null changes)
          }

-- | Runs the next step only when the previous one succeeded.
chain :: Observe a -> (a -> Observe b) -> Observe b
chain step next = do
  result <- step
  case result of
    Left refusal -> pure (Left refusal)
    Right value -> next value

{- | Runs Git through 'protectedGit' and returns its stdout lines. A missing
git, a timeout, "not a git repository" and other failures are distinct
refusals.
-}
git :: FilePath -> [String] -> Observe [String]
git dir args = do
  result <- protectedGit dir args
  pure $
    case result of
      Right out -> Right (L.lines (T.unpack (TE.decodeUtf8With lenientDecode out)))
      Left code
        | T.pack "git-unavailable" `T.isPrefixOf` code -> Left GitUnavailable
        | code == T.pack "git-timed-out" -> Left GitTimedOut
        | T.pack "not a git repository" `T.isInfixOf` code -> Left NotAGitRepository
        | otherwise -> Left (GitFailed (failureLine code))

failureLine :: T.Text -> T.Text
failureLine code =
  let
    line = fromMaybe code (T.stripPrefix (T.pack "git-failed: ") code)
  in
    T.take 200 (fromMaybe line (T.stripPrefix (T.pack "fatal: ") line))
