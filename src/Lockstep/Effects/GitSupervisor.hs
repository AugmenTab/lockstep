{- | The Supervisor's Git boundary (contract C-P4.4 G2–G6; DG-17 D-17.2(a)).
Only the Supervisor touches the canonical repository, and only through Git's
plumbing with a private index: the person's working tree, index and checked
out branch are never changed. Every command runs with options that switch off
repository-configured programs (file-system monitor, hooks, credential
helpers, remote protocols, line-ending conversion), a fixed locale and a time
limit; 'observeBasis' also switches off every content filter the
repository's configuration names (C-P4.R1 R-G1), the one command that reads
the person's working tree.

* 'observeBasis': the repository is clean and @HEAD@ is a commit.
* 'createBranch', 'advanceBranch': a Supervisor branch (the project's
  development branch, 'Lockstep.Kernel.GitBasis.developmentBranch'), created
  only if absent, moved only from the expected commit (compare-and-swap).
* 'writeSnapshot': the exact tree of a commit written into an empty directory,
  without @.git@, never through a link, within aggregate limits.
* 'snapshotChanges': what changed in such a directory, refusing anything but
  regular files, read in chunks and within aggregate limits (C-P4.R1 R-S1,
  R-S2).
* 'commitChanges': a commit by the Supervisor's identity on top of a parent,
  deterministic for the same parent, changes, message and time.
-}
module Lockstep.Effects.GitSupervisor
  ( Basis (..)
  , observeBasis
  , commitBasis
  , isAncestor
  , createBranch
  , branchHead
  , branchCommit
  , commitDiff
  , treeEntries
  , writeSnapshot
  , snapshotChanges
  , SnapshotLimits (..)
  , defaultSnapshotLimits
  , writeSnapshotWithin
  , snapshotChangesWithin
  , CommitMeta (..)
  , commitChanges
  , initializeRepository
  , stageRepository
  , cloneRepository
  , cloneRepositoryWith
  , stageAdoptedFiles
  , publishStaged
  , checkOutPublished
  , indexPublished
  , startingDirectory
  , startingName
  , cloneName
  , startedBy
  , holdsCommit
  , advanceBranch
  , blobId
  , commitTime
  , protectedGit
  , protectedGitExit
  , filtersOff
  ) where

import Control.Concurrent (threadDelay)
import Control.Exception (IOException, finally, onException, try)
import Control.Monad (filterM)
import Crypto.Hash (Context, SHA1 (SHA1), hashFinalize, hashInit, hashUpdate, hashWith)
import Crypto.Random (getRandomBytes)
import Data.Bits ((.&.))
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BS8
import Data.Char qualified as Char
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import System.Directory
  ( createDirectory
  , createDirectoryIfMissing
  , doesDirectoryExist
  , doesPathExist
  , getTemporaryDirectory
  , listDirectory
  , removeDirectoryRecursive
  , removeFile
  , renameDirectory
  , renameFile
  )
import System.Environment (lookupEnv)
import System.IO (FilePath, IOMode (ReadMode), hClose, withBinaryFile)
import System.Posix.Files
  ( createSymbolicLink
  , fileMode
  , fileSize
  , getSymbolicLinkStatus
  , intersectFileModes
  , isDirectory
  , isRegularFile
  , isSymbolicLink
  , nullFileMode
  , ownerExecuteMode
  , readSymbolicLink
  , setFdMode
  )
import System.Posix.IO (OpenFileFlags (creat, exclusive, nofollow), OpenMode (WriteOnly), closeFd, defaultFileFlags, fdToHandle, openFd)
import Text.Show (Show, show)

import Lockstep.Effects.Process (RunResult (..), newCancel, runDirect)
import Lockstep.Foundation.Filesystem (linkedOrUnreadable)
import Lockstep.Kernel.GitBasis
  ( Change (..)
  , TreeEntry (..)
  , TreeMode (..)
  , checkChanges
  , isCommitId
  , parseTreeMode
  , pathsFoldTogether
  , supervisorEmail
  , supervisorName
  , treeModeText
  , treePathValid
  )
import Lockstep.Kernel.Inventory (StagedEntry (..))
import Lockstep.Kernel.Runner (Limits (..), RunOutcome (..), RunSpec (..), outcomeName)

-- Running Git ------------------------------------------------------------------

{- | Options that make a repository's own configuration inert for these
commands: no file-system monitor, hooks, untracked cache, signing, line-ending
conversion, remote protocol, SSH command, credential helper, external diff
program or pager (Git also runs with @--no-pager@). A diff's text conversion
is switched off where a diff is made ('commitDiff').
-}
safety :: [String]
safety =
  L.concatMap
    (\o -> ["-c", o])
    [ "core.fsmonitor=false"
    , "core.hooksPath=/dev/null"
    , "core.untrackedCache=false"
    , "commit.gpgSign=false"
    , "core.autocrlf=false"
    , "core.safecrlf=false"
    , "protocol.allow=never"
    , "core.sshCommand=false"
    , "credential.helper="
    , "status.submoduleSummary=false"
    , "diff.external="
    , "core.pager=cat"
    ]

{- | Git with the repository's own programs switched off, as every command
here runs: for reading a repository Lockstep does not control (adoption).
-}
protectedGit :: FilePath -> [String] -> IO (Either T.Text BS.ByteString)
protectedGit =
  git []

-- | 'protectedGit', for a command whose exit status is itself an answer (as @git grep@'s 1: nothing found).
protectedGitExit :: FilePath -> [String] -> IO (Either T.Text (Int, BS.ByteString, BS.ByteString))
protectedGitExit =
  gitExit []

{- | Runs @git -C repo@ with the safety options, never following replacement
refs (@--no-replace-objects@: a commit is read as itself), through the finite runner
(C-P4.2 R2): its own process group, no input, no inherited descriptors, 60 s,
at most 32 MiB of output (so no blob over the snapshot limit is ever held),
and only these variables: a fixed search path, the caller's home (for the
operator's own Git configuration), @LC_ALL=C@, no prompts or optional locks,
and the given extras. Stdout as bytes, or a refusal code.
-}
git :: [(T.Text, T.Text)] -> FilePath -> [String] -> IO (Either T.Text BS.ByteString)
git extra repo args = do
  ran <- gitExit extra repo args
  pure $ do
    (code, out, err) <- ran
    if code == 0 then Right out else Left (T.pack "git-failed: " <> T.take 200 (firstLine err))
 where
  firstLine =
    T.strip . TE.decodeUtf8With lenientDecode . BS8.takeWhile (/= '\n')

{- | 'git', for a command whose exit status is itself the answer: the status,
stdout and stderr when Git exited, a refusal code when it did not.
-}
gitExit :: [(T.Text, T.Text)] -> FilePath -> [String] -> IO (Either T.Text (Int, BS.ByteString, BS.ByteString))
gitExit =
  gitExitWithin 60000

-- | 'gitExit' with its own wall clock limit, in milliseconds.
gitExitWithin :: Int -> [(T.Text, T.Text)] -> FilePath -> [String] -> IO (Either T.Text (Int, BS.ByteString, BS.ByteString))
gitExitWithin millis extra repo args = do
  home <- fromMaybe "/tmp" <$> lookupEnv "HOME"
  cancel <- newCancel
  let
    base =
      [ (T.pack "PATH", T.pack "/usr/local/bin:/usr/bin:/bin")
      , (T.pack "HOME", T.pack home)
      , (T.pack "LC_ALL", T.pack "C")
      , (T.pack "GIT_TERMINAL_PROMPT", T.pack "0")
      , (T.pack "GIT_OPTIONAL_LOCKS", T.pack "0")
      ]
    env = extra <> L.filter (\(k, _) -> k `L.notElem` fmap fst extra) base
  result <-
    runDirect
      cancel
      RunSpec
        { runArgv = fmap T.pack ("git" : "--no-pager" : "--no-replace-objects" : "-C" : repo : safety <> args)
        , runDirectory = T.pack "/"
        , runEnvironment = env
        , runLimits = Limits {limitWallMillis = millis, limitStdoutBytes = 33554432, limitStderrBytes = 65536}
        }
  pure $ case result of
    Left code -> Left (T.pack "git-unavailable " <> code)
    Right r ->
      case resultOutcome r of
        Exited n -> Right (n, resultStdout r, resultStderr r)
        TimedOut -> Left (T.pack "git-timed-out")
        OutputLimit _ -> Left (T.pack "git-output-limit")
        other -> Left (T.pack "git-" <> outcomeName other)

gitText :: FilePath -> [String] -> IO (Either T.Text T.Text)
gitText repo args =
  fmap (T.strip . TE.decodeUtf8With lenientDecode) <$> git [] repo args

-- Basis -------------------------------------------------------------------------

data Basis
  = Basis
  { basisCommit :: T.Text
  , basisTree :: T.Text
  }
  deriving (Eq, Show)

{- | G2: @repository-missing@, @not-a-repository@, @repository-dirty@ (any
staged, changed or untracked file that is not ignored), @no-commit@ (an unborn
@HEAD@); otherwise the commit and tree of @HEAD@.
-}
observeBasis :: FilePath -> IO (Either T.Text Basis)
observeBasis repo = do
  exists <- doesDirectoryExist repo
  if not exists
    then pure (Left (T.pack "repository-missing"))
    else do
      inside <- gitText repo ["rev-parse", "--is-inside-work-tree"]
      case inside of
        Right t | t == T.pack "true" -> do
          neutral <- filtersOff repo
          status <- either (pure . Left) (\off -> git [] repo (off <> ["status", "--porcelain=v1", "-z", "--untracked-files=all", "--ignore-submodules=none"])) neutral
          case status of
            Left code -> pure (Left code)
            Right bytes
              | not (BS.null bytes) -> pure (Left (T.pack "repository-dirty"))
              | otherwise -> do
                  commit <- gitText repo ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"]
                  tree <- gitText repo ["rev-parse", "--verify", "--quiet", "HEAD^{tree}"]
                  pure $ case (commit, tree) of
                    (Right c, Right t') | isCommitId c && isCommitId t' -> Right (Basis c t')
                    _ -> Left (T.pack "no-commit")
        _ -> pure (Left (T.pack "not-a-repository"))

{- | C-P6.5 S8: a commit of the repository as a basis (its commit and tree),
whatever the checkout holds; @commit-invalid@ if it is not a commit there.
-}
commitBasis :: FilePath -> T.Text -> IO (Either T.Text Basis)
commitBasis repo commit
  | not (isCommitId commit) = pure (Left (T.pack "commit-invalid"))
  | otherwise = do
      found <- gitText repo ["rev-parse", "--verify", "--quiet", T.unpack commit <> "^{commit}"]
      tree <- gitText repo ["rev-parse", "--verify", "--quiet", T.unpack commit <> "^{tree}"]
      pure $ case (found, tree) of
        (Right c, Right t) | c == commit && isCommitId t -> Right (Basis c t)
        _ -> Left (T.pack "commit-invalid")

{- | C-P6.5 S8: whether the first commit is an ancestor of the second, or the
same commit (no commit reachable from the first is missing from the second).
-}
isAncestor :: FilePath -> T.Text -> T.Text -> IO (Either T.Text Bool)
isAncestor repo ancestor descendant
  | not (isCommitId ancestor && isCommitId descendant) = pure (Left (T.pack "commit-invalid"))
  | otherwise =
      fmap T.null <$> gitText repo ["rev-list", "--max-count=1", T.unpack ancestor, "^" <> T.unpack descendant, "--"]

{- | C-P4.R1 R-G1: options that switch off every content filter driver named
in the repository's configuration (any scope), so @git status@ compares the
raw bytes and runs no configured program. A driver name Git could not take
back in an option is refused (@repository-filter-unsupported@).
-}
filtersOff :: FilePath -> IO (Either T.Text [String])
filtersOff repo = do
  listed <- git [] repo ["config", "--list", "--name-only", "-z"]
  pure $ do
    bytes <- listed
    -- C-P4.R2 R2-G: a filter key that is not exact UTF-8 could not be named back exactly.
    keys <-
      either
        (const (Left (T.pack "repository-filter-unsupported")))
        Right
        (traverse TE.decodeUtf8' [k | k <- BS.split 0 bytes, BS8.pack "filter." `BS.isPrefixOf` k])
    let
      drivers =
        L.nub
          [ d
          | k <- keys
          , Just rest <- [T.stripPrefix (T.pack "filter.") k]
          , let
              d = T.dropWhileEnd (/= '.') rest
          , not (T.null d)
          ]
      names = fmap (T.dropEnd 1) drivers
    if L.any (\n -> T.null n || T.any (\c -> c == '=' || Char.isControl c) n) names
      then Left (T.pack "repository-filter-unsupported")
      else Right (L.concat [["-c", "filter." <> T.unpack n <> "." <> o] | n <- names, o <- ["clean=", "smudge=", "process=", "required=false"]])

-- | The committer time of a commit, in seconds since the epoch (@commit-invalid@ otherwise).
commitTime :: FilePath -> T.Text -> IO (Either T.Text Integer)
commitTime repo commit
  | not (isCommitId commit) = pure (Left (T.pack "commit-invalid"))
  | otherwise = do
      shown <- gitText repo ["show", "-s", "--format=%ct", T.unpack commit]
      pure $ case shown of
        Right t | not (T.null t) && T.all Char.isDigit t && T.length t <= 18 -> Right (T.foldl' (\acc c -> acc * 10 + toInteger (Char.ord c - Char.ord '0')) 0 t)
        Right _ -> Left (T.pack "commit-invalid")
        Left code -> Left code

{- | R2-B1: the change from one commit to another as Git shows it, with no
program the repository names run on the way: no external diff driver, no text
conversion, no pager, no colour.
-}
commitDiff :: FilePath -> T.Text -> T.Text -> IO (Either T.Text BS.ByteString)
commitDiff repo from to
  | not (isCommitId from && isCommitId to) = pure (Left (T.pack "commit-invalid"))
  | otherwise =
      git [] repo ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "--find-renames", T.unpack from, T.unpack to, "--"]

-- Branches ----------------------------------------------------------------------

zeroId :: String
zeroId =
  L.replicate 40 '0'

{- | The commit a Supervisor branch points at, if it exists (R2-B2): only a
direct ref to a commit is taken. A symbolic ref (which would carry a move on to
the branch it names) is @branch-symbolic@, a ref to anything but a commit
@branch-unexpected@.
-}
branchHead :: FilePath -> T.Text -> IO (Either T.Text (Maybe T.Text))
branchHead repo branch = do
  let
    ref = "refs/heads/" <> T.unpack branch
  valid <- git [] repo ["check-ref-format", ref]
  case valid of
    Left _ -> pure (Left (T.pack "branch-invalid"))
    Right _ -> do
      symbolic <- gitExit [] repo ["symbolic-ref", "--quiet", ref]
      case symbolic of
        Left code -> pure (Left code)
        Right (0, _, _) -> pure (Left (T.pack "branch-symbolic"))
        Right (1, _, _) -> do
          direct <- gitExit [] repo ["rev-parse", "--verify", "--quiet", ref]
          case direct of
            Left code -> pure (Left code)
            Right (0, out, _) -> do
              let
                object = T.strip (TE.decodeUtf8With lenientDecode out)
              kind <- gitText repo ["cat-file", "-t", T.unpack object]
              pure $ case kind of
                Right k | k == T.pack "commit" && isCommitId object -> Right (Just object)
                _ -> Left (T.pack "branch-unexpected")
            Right (1, _, _) -> pure (Right Nothing)
            Right _ -> pure (Left (T.pack "branch-unreadable"))
        Right _ -> pure (Left (T.pack "branch-unreadable"))

{- | The commit a person's branch (a base branch) resolves to, if it exists:
read only, so a symbolic ref is followed.
-}
branchCommit :: FilePath -> T.Text -> IO (Either T.Text (Maybe T.Text))
branchCommit repo branch = do
  valid <- git [] repo ["check-ref-format", "refs/heads/" <> T.unpack branch]
  case valid of
    Left _ -> pure (Left (T.pack "branch-invalid"))
    Right _ -> do
      head' <- gitText repo ["rev-parse", "--verify", "--quiet", "refs/heads/" <> T.unpack branch <> "^{commit}"]
      pure (Right (either (const Nothing) (\c -> if isCommitId c then Just c else Nothing) head'))

checkedOut :: FilePath -> T.Text -> IO Bool
checkedOut repo branch = do
  listing <- gitText repo ["worktree", "list", "--porcelain"]
  pure $ case listing of
    Right text -> T.pack ("branch refs/heads/" <> T.unpack branch) `L.elem` T.lines text
    Left _ -> True

{- | G3: creates the branch at the commit only if it does not exist: a branch
of that name is never taken over, even at the same commit (@branch-exists@),
since nothing in it shows who made it. The creation is Git's
compare-and-swap against no ref at all.
-}
createBranch :: FilePath -> T.Text -> T.Text -> IO (Either T.Text ())
createBranch repo branch commit
  | not (isCommitId commit) = pure (Left (T.pack "commit-invalid"))
  | otherwise = do
      current <- branchHead repo branch
      case current of
        Left code -> pure (Left code)
        Right (Just _) -> pure (Left (T.pack "branch-exists"))
        Right Nothing -> do
          made <- git [] repo ["update-ref", "--no-deref", "-m", "lockstep: development basis", "refs/heads/" <> T.unpack branch, T.unpack commit, zeroId]
          case made of
            Right _ -> pure (Right ())
            Left _ -> pure (Left (T.pack "branch-exists"))

{- | G6: moves the branch from @old@ to @new@ only if it is still a direct ref
at @old@ (@branch-moved@ otherwise; already at @new@ is accepted; a symbolic
or unexpected ref is refused by 'branchHead'), and never a branch that a
worktree has checked out (@branch-checked-out@). The move itself is Git's
compare-and-swap on the ref itself (@--no-deref@), so a ref made symbolic in
the meantime is not followed: the swap fails instead.
-}
advanceBranch :: FilePath -> T.Text -> T.Text -> T.Text -> IO (Either T.Text ())
advanceBranch repo branch old new
  | not (isCommitId old && isCommitId new) = pure (Left (T.pack "commit-invalid"))
  | otherwise = do
      busy <- checkedOut repo branch
      current <- branchHead repo branch
      case current of
        _ | busy -> pure (Left (T.pack "branch-checked-out"))
        Left code -> pure (Left code)
        Right (Just c)
          | c == new -> pure (Right ())
          | c == old -> do
              moved <- git [] repo ["update-ref", "--no-deref", "-m", "lockstep: accepted", "refs/heads/" <> T.unpack branch, T.unpack new, T.unpack old]
              after <- branchHead repo branch
              pure $ case (moved, after) of
                (Right _, Right (Just c')) | c' == new -> Right ()
                (_, Left code) -> Left code
                _ -> Left (T.pack "branch-moved")
        Right _ -> pure (Left (T.pack "branch-moved"))

-- Snapshots ---------------------------------------------------------------------

{- | The tree of a commit: regular files, executables and symbolic links, and
the paths of submodules (which a snapshot leaves out). @tree-path-invalid@ if
any path fails 'treePathValid'.
-}
treeEntries :: FilePath -> T.Text -> IO (Either T.Text ([TreeEntry], [T.Text]))
treeEntries repo commit
  | not (isCommitId commit) = pure (Left (T.pack "commit-invalid"))
  | otherwise = do
      listing <- git [] repo ["ls-tree", "-r", "-z", "--full-tree", T.unpack commit]
      pure (listing >>= parseListing)
 where
  parseListing bytes =
    fmap collect (traverse parseEntry (L.filter (not . BS.null) (BS.split 0 bytes)))
  collect parsed =
    (lefts parsed, rights parsed)
  parseEntry raw =
    let
      (meta, rest) = BS8.break (== '\t') raw
      path = TE.decodeUtf8With lenientDecode (BS.drop 1 rest)
    in
      if not (treePathValid path)
        then Left (T.pack "tree-path-invalid")
        else case BS8.words meta of
          [mode, kind, object]
            | kind == BS8.pack "commit" -> Right (Right path)
            | kind == BS8.pack "blob"
            , Just m <- parseTreeMode (TE.decodeLatin1 mode) ->
                Right (Left (TreeEntry path m (TE.decodeLatin1 object)))
          _ -> Left (T.pack "tree-entry-unsupported")

{- | G4: writes the commit's tree into an empty directory
(@snapshot-destination-invalid@ otherwise), without @.git@ and without
submodules, within the default limits; returns the entries written.
-}
writeSnapshot :: FilePath -> T.Text -> FilePath -> IO (Either T.Text [TreeEntry])
writeSnapshot =
  writeSnapshotWithin defaultSnapshotLimits

{- | 'writeSnapshot' within these limits (C-P4.R1 R-S2): more entries than
'limitFiles' is @snapshot-too-many-files@ before anything is written; an entry
that would take the bytes written past 'limitBytes' is @snapshot-too-large@
and is not written.
-}
writeSnapshotWithin :: SnapshotLimits -> FilePath -> T.Text -> FilePath -> IO (Either T.Text [TreeEntry])
writeSnapshotWithin limits repo commit dest = do
  usable <- emptyDirectory dest
  if not usable
    then pure (Left (T.pack "snapshot-destination-invalid"))
    else do
      listed <- treeEntries repo commit
      case listed of
        Left code -> pure (Left code)
        Right (entries, _)
          | L.length entries > limitFiles limits -> pure (Left (T.pack "snapshot-too-many-files"))
          | otherwise -> do
              -- C-P4.R2 R2-C: on a disk that folds letter case, a tree with folded names is refused
              -- before anything is written.
              folds <- foldsCase dest
              if folds && pathsFoldTogether (fmap entryPath entries)
                then pure (Left (T.pack "tree-path-collision"))
                else fmap (const entries) <$> writeAll 0 entries
 where
  writeAll written entries =
    case entries of
      [] -> pure (Right ())
      entry : rest -> do
        one <- writeEntry repo dest (limitBytes limits - written) entry
        case one of
          Left code -> pure (Left code)
          Right n -> writeAll (written + n) rest

{- | Whether the directory's disk folds letter case: a probe file of a fresh
random name, created only if nothing is there (never through a link, never
over anything), and its upper-case name. Only the probe this made is removed;
anything else in the directory is left as it is. A probe that cannot be made
is taken as folding.
-}
foldsCase :: FilePath -> IO Bool
foldsCase dir = do
  nonce <- getRandomBytes 12
  let
    name = ".lockstep-case-probe-" <> BS8.unpack (convertToBase Base16 (nonce :: BS.ByteString))
    lower = dir <> "/" <> name
    upper = dir <> "/" <> fmap Char.toUpper name
  made <- try (openFd lower WriteOnly defaultFileFlags {creat = Just 0o600, exclusive = True, nofollow = True} >>= closeFd)
  case made of
    Left (_ :: IOException) -> pure True
    Right () -> do
      found <- either (\(_ :: IOException) -> False) (const True) <$> try (getSymbolicLinkStatus upper)
      void (try (removeFile lower) :: IO (Either IOException ()))
      pure found

emptyDirectory :: FilePath -> IO Bool
emptyDirectory dir = do
  listed <- try $ do
    status <- getSymbolicLinkStatus dir
    if isDirectory status then L.null <$> listDirectory dir else pure False
  pure (fromRight False (listed :: Either IOException Bool))

{- | One entry: its blob from Git, then the file or link, never through a link
on the way and never onto anything already there (C-P4.R1 R-C1: on a
case-insensitive disk two names that differ only in letter case are one
file, @tree-path-collision@). A file is created exclusively, without following
a link. Its size, or @snapshot-too-large@ when it is over what may still be
written.
-}
writeEntry :: FilePath -> FilePath -> Integer -> TreeEntry -> IO (Either T.Text Integer)
writeEntry repo dest room entry = do
  content <- git [] repo ["cat-file", "blob", T.unpack (entryBlob entry)]
  case content of
    Left code -> pure (Left code)
    Right bytes
      | BS.length bytes > 16777216 -> pure (Left (T.pack "file-too-large"))
      | toInteger (BS.length bytes) > room -> pure (Left (T.pack "snapshot-too-large"))
      | otherwise -> do
          let
            relative = T.unpack (entryPath entry)
            target = dest <> "/" <> relative
            parent = L.reverse (L.dropWhile (/= '/') (L.reverse target))
          safe <- safeParents dest relative
          present <- either (\(_ :: IOException) -> False) (const True) <$> try (getSymbolicLinkStatus target)
          case () of
            _
              | not safe -> pure (Left (T.pack "tree-path-invalid"))
              | present -> pure (Left (T.pack "tree-path-collision"))
              | otherwise -> do
                  written <- try $ do
                    createDirectoryIfMissing True parent
                    case entryMode entry of
                      ModeSymlink -> createSymbolicLink (T.unpack (TE.decodeUtf8With lenientDecode bytes)) target
                      mode -> do
                        let
                          bits = if mode == ModeExecutable then 0o755 else 0o644
                        fd <- openFd target WriteOnly defaultFileFlags {creat = Just bits, exclusive = True, nofollow = True}
                        h <- (setFdMode fd bits >> fdToHandle fd) `onException` closeFd fd
                        BS.hPut h bytes `finally` hClose h
                  pure $ case written of
                    Right () -> Right (toInteger (BS.length bytes))
                    Left (e :: IOException) -> Left (T.pack "snapshot-failed: " <> T.take 200 (T.pack (show e)))

-- | No existing segment on the way to a path may be a symbolic link.
safeParents :: FilePath -> FilePath -> IO Bool
safeParents dest relative = do
  let
    parts = splitPath relative
    segments = L.take (L.length parts - 1) parts
    prefixes = L.drop 1 (L.scanl (\acc s -> acc <> "/" <> s) dest segments)
  links <- traverse linkedOrUnreadable prefixes
  pure (not (L.or links))

splitPath :: FilePath -> [FilePath]
splitPath =
  fmap T.unpack . T.splitOn (T.pack "/") . T.pack

-- | Git's blob id of these bytes (SHA-1 of @blob <size>\\0@ and the bytes).
blobId :: BS.ByteString -> T.Text
blobId bytes =
  TE.decodeLatin1 (convertToBase Base16 (hashWith SHA1 (BS8.pack ("blob " <> show (BS.length bytes)) <> BS.singleton 0 <> bytes)))

{- | G5: the changes in a snapshot directory against the entries it was
written from: new, changed (bytes or executable bit) and removed regular
files. Refused: @git-directory@ (a @.git@ anywhere), @special-file@ (a new or
changed symbolic link, or anything but a file, directory or the original
links), @path-invalid@, @file-too-large@ (over 16 MiB).
-}
snapshotChanges :: [TreeEntry] -> FilePath -> IO (Either T.Text [Change])
snapshotChanges =
  snapshotChangesWithin defaultSnapshotLimits

-- | What the walk has seen so far.
data Walked
  = Walked
  { walkedCount :: Int
  , walkedPaths :: Set.Set T.Text
  , walkedChanges :: [Change]
  , walkedBytes :: Integer
  }

{- | 'snapshotChanges' within these limits (C-P4.R1 R-S1, R-S2): a file is
compared with its entry by its blob id, read in chunks; only a changed file's
bytes are kept. @snapshot-too-many-files@ past 'limitFiles' files and links;
@changes-too-many@ past 'limitChangedFiles' changed or removed paths;
@changes-too-large@ past 'limitChangedBytes' bytes of changed files.
-}
snapshotChangesWithin :: SnapshotLimits -> [TreeEntry] -> FilePath -> IO (Either T.Text [Change])
snapshotChangesWithin limits entries dest = do
  walked <- try (walk "" (Walked 0 Set.empty [] 0)) :: IO (Either IOException (Either T.Text Walked))
  pure $ case walked of
    Left e -> Left (T.pack "snapshot-unreadable: " <> T.take 200 (T.pack (show e)))
    Right (Left code) -> Left code
    Right (Right w) -> do
      let
        removed = [Change (entryPath e) Nothing | e <- entries, not (Set.member (entryPath e) (walkedPaths w))]
        changes = walkedChanges w <> removed
      if L.length changes > limitChangedFiles limits
        then Left (T.pack "changes-too-many")
        else Right (L.sortOn changePath changes)
 where
  original =
    Map.fromList [(entryPath e, e) | e <- entries]
  walk relative w = do
    let
      here = if L.null relative then dest else dest <> "/" <> relative
    names <- L.sort <$> listDirectory here
    visitAll relative names w
  visitAll relative names w =
    case names of
      [] -> pure (Right w)
      name : rest -> do
        one <- visit relative name w
        case one of
          Left code -> pure (Left code)
          Right w' -> visitAll relative rest w'
  -- One directory entry, without following a link.
  visit relative name w = do
    let
      rel = if L.null relative then name else relative <> "/" <> name
      path = dest <> "/" <> rel
      relText = T.pack rel
      seen = w {walkedCount = walkedCount w + 1, walkedPaths = Set.insert relText (walkedPaths w)}
    status <- getSymbolicLinkStatus path
    case () of
      _
        | T.toLower (T.pack name) == T.pack ".git" -> pure (Left (T.pack "git-directory"))
        | not (treePathValid relText) -> pure (Left (T.pack "path-invalid"))
        | isDirectory status -> walk rel w
        | walkedCount w >= limitFiles limits -> pure (Left (T.pack "snapshot-too-many-files"))
        | isSymbolicLink status -> do
            target <- readSymbolicLink path
            pure $ case Map.lookup relText original of
              Just e | entryMode e == ModeSymlink && entryBlob e == blobId (TE.encodeUtf8 (T.pack target)) -> Right seen
              _ -> Left (T.pack "special-file")
        | not (isRegularFile status) -> pure (Left (T.pack "special-file"))
        | fileSize status > 16777216 -> pure (Left (T.pack "file-too-large"))
        | otherwise -> do
            let
              mode = if fileMode status .&. 0o100 /= 0 then ModeExecutable else ModeFile
            case Map.lookup relText original of
              Just e | entryMode e == ModeSymlink -> pure (Left (T.pack "special-file"))
              Just e
                | entryMode e == mode -> do
                    same <- (== entryBlob e) <$> fileBlobId path (toInteger (fileSize status))
                    if same then pure (Right seen) else changed seen relText mode path
              _ -> changed seen relText mode path
  changed w relText mode path
    | L.length (walkedChanges w) >= limitChangedFiles limits = pure (Left (T.pack "changes-too-many"))
    | otherwise = do
        bytes <- withBinaryFile path ReadMode (`BS.hGet` 16777217)
        let
          total = walkedBytes w + toInteger (BS.length bytes)
        pure $ case () of
          _
            | BS.length bytes > 16777216 -> Left (T.pack "file-too-large")
            | total > limitChangedBytes limits -> Left (T.pack "changes-too-large")
            | otherwise -> Right w {walkedChanges = Change relText (Just (mode, bytes)) : walkedChanges w, walkedBytes = total}

-- | Git's blob id of a file of this size, read in 64 KiB chunks (a file whose size changed gets another id).
fileBlobId :: FilePath -> Integer -> IO T.Text
fileBlobId path size =
  withBinaryFile path ReadMode $ \h ->
    let
      start = hashUpdate (hashInit :: Context SHA1) (BS8.pack ("blob " <> show size) <> BS.singleton 0)
      loop context = do
        chunk <- BS.hGetSome h 65536
        if BS.null chunk
          then pure (TE.decodeLatin1 (convertToBase Base16 (hashFinalize context)))
          else loop (hashUpdate context chunk)
    in
      loop start

-- | C-P4.R1 R-S2: the aggregate limits of a snapshot and its comparison.
data SnapshotLimits
  = SnapshotLimits
  { limitFiles :: Int
  , limitBytes :: Integer
  , limitChangedFiles :: Int
  , limitChangedBytes :: Integer
  }
  deriving (Eq, Show)

-- | 100 000 files, 2 GiB written, 1 000 changed paths, 64 MiB of changed bytes.
defaultSnapshotLimits :: SnapshotLimits
defaultSnapshotLimits =
  SnapshotLimits {limitFiles = 100000, limitBytes = 2147483648, limitChangedFiles = 1000, limitChangedBytes = 67108864}

-- Commits -----------------------------------------------------------------------

{- | A new repository in the existing directory, built where it cannot be
mistaken for a finished one: a bare repository in 'startingDirectory' beside
the work tree gets the Supervisor's root commit of the empty tree on the
branch (made through a private index) and the token in 'startedMarker', and
only then becomes the directory's @.git@, in one rename. The token binds the
repository to the start that made it ('startedBy'). Nothing is written to the
working tree, and an existing @.git@ is never written to. The commit's id, or
a refusal code.
-}
initializeRepository :: FilePath -> T.Text -> T.Text -> CommitMeta -> IO (Either T.Text T.Text)
initializeRepository repo token branch meta = do
  staged <- stageRepository repo token branch meta
  case staged of
    Left code -> pure (Left code)
    Right commit -> fmap (const commit) <$> publishStaged repo token

{- | The first half of 'initializeRepository': the repository is built and
marked in 'startingDirectory', and left there, unpublished, so that its
directory can be identified before it becomes the folder's @.git@
('publishStaged' renames it, which keeps that identity). The commit's id, or
a refusal code.
-}
stageRepository :: FilePath -> T.Text -> T.Text -> CommitMeta -> IO (Either T.Text T.Text)
stageRepository repo token branch meta =
  stageRepositoryWith repo token branch meta (\_ _ -> pure (Right ()))

{- | 'stageRepository' for an adopted folder without Git (R4), once its owner
allowed it: the first commit holds the folder's files as they are, except
what the exclude lines leave out (written to the new repository's
@info/exclude@, so they stay out later too) and what the folder's own
@.gitignore@ ignores. The files are read through a private index; nothing in
the folder is changed. Before anything is committed, the index staged (each
entry's mode, blob id and path) is shown to the check, which refuses
(@not-approved@) unless it is exactly what the owner approved and the folder
is still as it was reviewed.
-}
stageAdoptedFiles :: FilePath -> T.Text -> T.Text -> [T.Text] -> ([StagedEntry] -> IO Bool) -> CommitMeta -> IO (Either T.Text T.Text)
stageAdoptedFiles repo token branch excludes approved meta =
  stageRepositoryWith repo token branch meta $ \identity staging -> do
    createDirectoryIfMissing False (staging <> "/info")
    BS.writeFile (staging <> "/info/exclude") (TE.encodeUtf8 (T.unlines excludes))
    let
      inFolder = git (identity <> [(T.pack "GIT_WORK_TREE", T.pack repo)]) repo
    -- No content filter named in any configuration runs over the owner's files: their bytes are committed as they are.
    off <- filtersOff staging
    worktree <- either (pure . Left) (const (git identity staging ["config", "core.bare", "false"])) off
    added <- either (pure . Left) (const (either (pure . Left) (\options -> inFolder (options <> ["add", "--all", "--", "."])) off)) worktree
    listed <- either (pure . Left) (const (inFolder ["ls-files", "--stage", "-z"])) added
    case listed of
      Left code -> pure (Left code)
      Right bytes ->
        -- An entry that cannot be read as one is never approved.
        case traverse stagedEntry (L.filter (not . T.null) (T.splitOn (T.pack "\NUL") (TE.decodeUtf8With lenientDecode bytes))) of
          Nothing -> pure (Left (T.pack "not-approved"))
          Just staged -> do
            ok <- approved staged
            pure (if ok then Right () else Left (T.pack "not-approved"))
 where
  -- @<mode> <blob> <stage>\\t<path>@, as @ls-files --stage@ gives it.
  stagedEntry line =
    case T.breakOn (T.pack "\t") line of
      (fields, rest)
        | not (T.null rest)
        , [mode, blob, stage] <- T.words fields
        , stage == T.pack "0" ->
            Just (StagedEntry mode blob (T.drop 1 rest))
      _ -> Nothing

{- | The index of a published adopted repository, from its @HEAD@, once:
only while it has none. Its working tree is not touched: the files there are
the ones committed.
-}
indexPublished :: FilePath -> IO (Either T.Text ())
indexPublished repo = do
  indexed <- doesPathExist (repo <> "/.git/index")
  if indexed
    then pure (Right ())
    else void <$> git [] repo ["read-tree", "HEAD"]

-- | 'stageRepository', with the index filled by the given step (given the environment and the directory) before it is committed.
stageRepositoryWith :: FilePath -> T.Text -> T.Text -> CommitMeta -> ([(T.Text, T.Text)] -> FilePath -> IO (Either T.Text ())) -> IO (Either T.Text T.Text)
stageRepositoryWith repo token branch meta fill = do
  tmpRoot <- getTemporaryDirectory
  suffix <- TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 12 :: IO BS.ByteString)
  let
    scratch = tmpRoot <> "/lockstep-init-" <> T.unpack suffix
    staging = startingDirectory repo token
    stamp = T.pack (show (metaEpoch meta) <> " +0000")
    identity =
      [ (T.pack "GIT_DIR", T.pack staging)
      , (T.pack "GIT_AUTHOR_NAME", supervisorName)
      , (T.pack "GIT_AUTHOR_EMAIL", supervisorEmail)
      , (T.pack "GIT_AUTHOR_DATE", stamp)
      , (T.pack "GIT_COMMITTER_NAME", supervisorName)
      , (T.pack "GIT_COMMITTER_EMAIL", supervisorEmail)
      , (T.pack "GIT_COMMITTER_DATE", stamp)
      , (T.pack "GIT_INDEX_FILE", T.pack (scratch <> "/index"))
      ]
    run = git identity staging
    text = fmap (T.strip . TE.decodeLatin1)
    removeQuietly dir =
      void (try (removeDirectoryRecursive dir) :: IO (Either IOException ()))
    publish commit = do
      taken <- doesPathExist (repo <> "/.git")
      if taken
        then pure (Left (T.pack "git-exists"))
        else do
          BS.writeFile (startedMarker staging) (TE.encodeUtf8 token)
          pure (Right commit)
    steps = do
      initialized <- run ["init", "--quiet", "--bare", "--initial-branch=" <> T.unpack branch]
      filled <- either (pure . Left) (const (fill identity staging)) initialized
      case filled of
        Left code -> pure (Left code)
        Right () -> do
          tree <- text <$> run ["write-tree"]
          BS.writeFile (scratch <> "/message") (TE.encodeUtf8 (metaMessage meta))
          case tree of
            Left code -> pure (Left code)
            Right t -> do
              commit <- text <$> run ["commit-tree", T.unpack t, "-F", scratch <> "/message"]
              case commit of
                Right c | isCommitId c -> do
                  created <- run ["update-ref", "refs/heads/" <> T.unpack branch, T.unpack c, zeroId]
                  worktree <- either (pure . Left) (const (run ["config", "core.bare", "false"])) created
                  either (pure . Left) (const (publish c)) worktree
                Right _ -> pure (Left (T.pack "commit-failed"))
                Left code -> pure (Left code)
  made <-
    try $ do
      -- An earlier build for this token that was interrupted was never published: begin again.
      leftover <- try (getSymbolicLinkStatus staging)
      case leftover of
        Right s | isDirectory s -> removeQuietly staging
        Right _ -> pure ()
        Left (_ :: IOException) -> pure ()
      createDirectory staging
      createDirectory scratch
      result <- steps `finally` removeQuietly scratch
      -- A start that did not finish leaves nothing behind.
      either (const (removeQuietly staging)) (const (pure ())) result
      pure result
  pure $ case made of
    Right result -> result
    Left (e :: IOException) -> Left (T.pack "init-failed: " <> T.take 200 (T.pack (show e)))

{- | Publishes the repository 'stageRepository' built for the token as the
directory's @.git@, in one rename, if it is there, marked for the token, and
nothing else is the directory's @.git@ yet (@git-exists@, @not-staged@
otherwise).
-}
publishStaged :: FilePath -> T.Text -> IO (Either T.Text ())
publishStaged repo token = do
  let
    staging = startingDirectory repo token
  taken <- doesPathExist (repo <> "/.git")
  status <- try (getSymbolicLinkStatus staging)
  marker <- try (BS.readFile (startedMarker staging))
  case (taken, status, marker) of
    (True, _, _) -> pure (Left (T.pack "git-exists"))
    (False, Right s, Right bytes)
      | isDirectory s && bytes == TE.encodeUtf8 token -> do
          renamed <- try (renameDirectory staging (repo <> "/.git"))
          pure $ case renamed of
            Right () -> Right ()
            Left (e :: IOException) -> Left (T.pack "publish-failed: " <> T.take 200 (T.pack (show e)))
    (False, Left (_ :: IOException), _) -> pure (Left (T.pack "not-staged"))
    (False, _, Left (_ :: IOException)) -> pure (Left (T.pack "not-staged"))
    _ -> pure (Left (T.pack "not-staged"))

{- | 'stageRepository' for a remote repository: a bare clone of the address
into 'startingDirectory'. The clone itself is made by the launcher, on the
owner's computer, with the owner's own Git sign-in (their credential helper,
such as @gh auth git-credential@ or the keychain), so a private repository can
be cloned while Lockstep itself never sees or keeps a credential.

Each call is one attempt, named for the repository (the token) and anew
(@TOKEN-NONCE@): the service asks for it in @clones/ID.request@ in its state
directory (the folder, the folder's authorization @grant@ as the launcher knows
it, the address and the branch) and waits for the answer in
@clones/ID.status@: @ok@, or @failed@ and why. Before asking, it withdraws the
repository's earlier attempts (a retry, or a service that restarted while one
ran): their requests and answers are removed, so a launcher still cloning one
gets nothing from it and removes its clone, and a late answer is never read as
this one's. What an earlier attempt left in the folder is removed by the
launcher once every process of that attempt has ended, never by the service.
This attempt stays asked for (its request and answer are kept) until its
answer has been used, a clone taken into 'startingDirectory' included, or the
call ends otherwise, so the launcher never removes a clone the service is about
to take.

The launcher clones only into a folder it shares with the service read-write
under that very grant, still the directory the grant was bound to, into this
attempt's own @.lockstep-clone-ID@, over HTTPS only, with no hooks, templates
or submodules, every object checked, and within ten minutes; on the given
branch, or the remote's default one. On @ok@, that directory (not a link) is
renamed to 'startingDirectory', marked for the token and left unpublished, like
a built repository; an unfinished clone leaves nothing behind. The working
tree is untouched: once published, 'checkOutPublished' fills it. Nothing is
pushed.
-}
cloneRepository :: FilePath -> FilePath -> T.Text -> T.Text -> T.Text -> Maybe T.Text -> IO (Either T.Text ())
cloneRepository =
  cloneRepositoryWith (pure ())

{- | 'cloneRepository', running the given action once the launcher's @ok@ has
been read and before its clone is taken (a test holds the handoff there).
-}
cloneRepositoryWith :: IO () -> FilePath -> FilePath -> T.Text -> T.Text -> T.Text -> Maybe T.Text -> IO (Either T.Text ())
cloneRepositoryWith answered stateDirectory repo grant token address branch = do
  nonce <- TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 12 :: IO BS.ByteString)
  let
    staging = startingDirectory repo token
    removeQuietly dir =
      void (try (removeDirectoryRecursive dir) :: IO (Either IOException ()))
    removeFileQuietly file =
      void (try (removeFile file) :: IO (Either IOException ()))
    clones = stateDirectory <> "/clones"
    prefix = T.unpack token <> "-"
    attempt = prefix <> T.unpack nonce
    request = clones <> "/" <> attempt
    cloned = repo <> "/" <> cloneName attempt
    fields =
      [ (T.pack "repo", T.pack repo)
      , (T.pack "grant", grant)
      , (T.pack "address", address)
      ]
        <> maybe [] (\b -> [(T.pack "branch", b)]) branch
    body = T.unlines (fmap (\(k, v) -> k <> T.pack "\t" <> v) fields)
    -- The launcher writes its answer whole (a rename): up to eleven minutes, ten for the clone itself.
    awaitAnswer :: Int -> IO (Maybe (Either T.Text ()))
    awaitAnswer remaining
      | remaining <= 0 = pure Nothing
      | otherwise = do
          read' <- try (BS.readFile (request <> ".status"))
          case read' of
            Right bytes
              | T.strip (TE.decodeUtf8With lenientDecode bytes) == T.pack "ok" -> pure (Just (Right ()))
              | not (BS.null bytes) ->
                  pure (Just (Left (T.take 300 (T.strip (T.drop 1 (T.dropWhile (/= '\t') (TE.decodeUtf8With lenientDecode bytes)))))))
            Right _ -> wait remaining
            Left (_ :: IOException) -> wait remaining
    wait remaining = threadDelay 500000 >> awaitAnswer (remaining - 1)
    -- A directory, never what a link leads to.
    isRealDirectory path = do
      found <- try (getSymbolicLinkStatus path)
      pure $ case found of
        Right s -> isDirectory s
        Left (_ :: IOException) -> False
    -- The repository's earlier attempts, withdrawn: what they left is the launcher's to remove, once they have ended.
    withdrawEarlier = do
      exchanged <- listDirectory clones
      for_ exchanged $ \file ->
        when (prefix `L.isPrefixOf` file && L.any (`L.isSuffixOf` file) [".request", ".status", ".partial"]) $
          removeFileQuietly (clones <> "/" <> file)
    steps = do
      createDirectoryIfMissing True clones
      withdrawEarlier
      BS.writeFile (request <> ".partial") (TE.encodeUtf8 body)
      renameFile (request <> ".partial") (request <> ".request")
      -- Asked for until its answer has been used: the launcher removes an ended attempt's clone only once it is not.
      (awaitAnswer 1320 >>= consume)
        `finally` (removeFileQuietly (request <> ".request") >> removeFileQuietly (request <> ".status"))
    consume answer =
      case answer of
        Nothing -> pure (Left (T.pack "clone-unanswered: the launcher did not answer; check that ./lockstep start is running its watcher"))
        Just (Left reason) -> pure (Left (T.pack "clone-failed: " <> reason))
        Just (Right ()) -> do
          answered
          real <- isRealDirectory cloned
          if not real
            then pure (Left (T.pack "clone-missing: the launcher's clone is not in the folder"))
            else do
              renameDirectory cloned staging
              worktree <- git [] staging ["config", "core.bare", "false"]
              taken <- doesPathExist (repo <> "/.git")
              case worktree of
                Left code' -> pure (Left code')
                Right _
                  | taken -> pure (Left (T.pack "git-exists"))
                  | otherwise -> Right () <$ BS.writeFile (startedMarker staging) (TE.encodeUtf8 token)
  made <-
    try $ do
      -- An earlier clone for this token that was interrupted was never published: begin again.
      leftover <- isRealDirectory staging
      when leftover (removeQuietly staging)
      result <- steps
      -- A clone still in .lockstep-clone-ID is the launcher's to remove, once this attempt is no longer asked for.
      either (const (removeQuietly staging)) (const (pure ())) result
      pure result
  pure $ case made of
    Right result -> result
    Left (e :: IOException) -> Left (T.pack "clone-failed: " <> T.take 200 (T.pack (show e)))

{- | Fills the working tree of a published clone with its @HEAD@'s files, and
says whether it is complete. Every file is written by Lockstep itself from the
commit's own objects, as a snapshot is ('writeEntry'): no checkout program,
content filter, line-ending or encoding conversion of any configuration
(global, system or the repository's) runs, so the bytes are exactly as
committed. Nothing is written, read or checked through a link on the way to a
path (a linked folder in the way is refused, @checkout-path-linked@, before
anything is written, and left with what it points to); a file already there is
never overwritten. Safe to repeat after an interruption, at any point.

The index is made from @HEAD@ only while there is none, without touching the
folder. An index naming anything else than @HEAD@ (staged work, or an index
emptied or changed during the setup) is refused (@checkout-index-diverged@,
naming some) and left as it is, before anything is written. Complete only when
every file of @HEAD@ is in the folder exactly as committed (its bytes, its
executable bit, a link's target) and the index still matches @HEAD@;
otherwise (@checkout-incomplete@, naming some) the files in the way are the
owner's, left as they are. Within the snapshot limits ('defaultSnapshotLimits',
counting every file of the tree, those already there included; a file over
16 MiB is @file-too-large@). The index's record of the files is
then refreshed with every configured filter switched off ('filtersOff') and
no global or system configuration.
-}
checkOutPublished :: FilePath -> IO (Either T.Text ())
checkOutPublished repo = do
  found <- gitText repo ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"]
  case found of
    Right commit | isCommitId commit -> do
      indexed <- doesPathExist (repo <> "/.git/index")
      prepared <- if indexed then indexMatches commit else void <$> git [] repo ["read-tree", T.unpack commit]
      listed <- either (pure . Left) (const (treeEntries repo commit)) prepared
      case listed of
        Left code -> pure (Left code)
        Right (entries, submodules)
          | L.length entries > limitFiles defaultSnapshotLimits -> pure (Left (T.pack "snapshot-too-many-files"))
          | otherwise -> do
              -- Probed inside the clone's own Git directory, never among the owner's files.
              folds <- foldsCase (repo <> "/.git")
              -- Nothing is read, checked or written through a link on the way to a path.
              linked <- filterM (fmap not . safeParents repo . T.unpack) (fmap entryPath entries <> submodules)
              case () of
                _
                  | folds && pathsFoldTogether (fmap entryPath entries <> submodules) -> pure (Left (T.pack "tree-path-collision"))
                  | not (L.null linked) -> pure (named "checkout-path-linked" linked)
                  | otherwise -> do
                      written <- fill 0 entries
                      for_ submodules emptyDirectoryFor
                      differing <- either (pure . Left) (const (Right <$> filterM differs entries)) written
                      missing <- filterM (fmap not . isDirectoryHere) submodules
                      case differing of
                        Left code -> pure (Left code)
                        Right wrong
                          | not (L.null wrong && L.null missing) -> pure (named "checkout-incomplete" (fmap entryPath wrong <> missing))
                          | otherwise -> do
                              still <- indexMatches commit
                              off <- filtersOff repo
                              either (pure . Left) (\o -> void <$> gitExit isolated repo (o <> ["update-index", "-q", "--refresh"])) (still >> off)
    _ -> pure (Left (T.pack "no-commit"))
 where
  isolated =
    [(T.pack "GIT_CONFIG_GLOBAL", T.pack "/dev/null"), (T.pack "GIT_CONFIG_NOSYSTEM", T.pack "1")]
  at path =
    repo <> "/" <> T.unpack path
  indexMatches commit = do
    staged <- git [] repo ["diff-index", "--cached", "--name-only", "-z", T.unpack commit, "--"]
    pure $ case staged of
      Left code -> Left code
      Right out
        | BS.null out -> Right ()
        | otherwise -> named "checkout-index-diverged" (TE.decodeUtf8With lenientDecode <$> L.filter (not . BS.null) (BS.split 0 out))
  named code names =
    Left (T.pack code <> T.pack ": " <> T.intercalate (T.pack ", ") (L.take 5 names) <> (if L.length names > 5 then T.pack ", ..." else T.empty))
  present path =
    either (\(_ :: IOException) -> False) (const True) <$> try (getSymbolicLinkStatus path)
  -- No existing segment on the way to the path is a link (each use asks again).
  safe path =
    safeParents repo (T.unpack path)
  {- Only what is missing is written; what is there is checked below. The
  bytes of the whole tree count against the snapshot limit, those already
  there (from an earlier attempt, or the owner's) as well as those written. -}
  fill written entries =
    case entries of
      [] -> pure (Right ())
      entry : rest -> do
        allowed <- safe (entryPath entry)
        found <- try (getSymbolicLinkStatus (at (entryPath entry)))
        case found of
          _ | not allowed -> pure (named "checkout-path-linked" [entryPath entry])
          Right status ->
            let
              size = if isRegularFile status then toInteger (fileSize status) else 0
            in
              if written + size > limitBytes defaultSnapshotLimits
                then pure (Left (T.pack "snapshot-too-large"))
                else fill (written + size) rest
          Left (_ :: IOException) -> do
            one <- writeEntry repo repo (limitBytes defaultSnapshotLimits - written) entry
            either (pure . Left) (\n -> fill (written + n) rest) one
  emptyDirectoryFor path = do
    allowed <- safe path
    there <- present (at path)
    when (allowed && not there) (void (try (createDirectoryIfMissing True (at path)) :: IO (Either IOException ())))
  isDirectoryHere path = do
    allowed <- safe path
    if allowed
      then either (\(_ :: IOException) -> False) isDirectory <$> try (getSymbolicLinkStatus (at path))
      else pure False
  differs entry = do
    let
      target = at (entryPath entry)
    allowed <- safe (entryPath entry)
    found <-
      if not allowed
        then pure (Right Nothing)
        else try $ do
          status <- getSymbolicLinkStatus target
          case entryMode entry of
            ModeSymlink
              | isSymbolicLink status -> Just . blobId . TE.encodeUtf8 . T.pack <$> readSymbolicLink target
            mode
              | mode /= ModeSymlink
                  && isRegularFile status
                  && fileSize status <= 16777216
                  && executable status == (mode == ModeExecutable) ->
                  Just . blobId <$> BS.readFile target
            _ -> pure Nothing
    pure $ case found of
      Right (Just blob) -> blob /= entryBlob entry
      Right Nothing -> True
      Left (_ :: IOException) -> True
  executable status =
    intersectFileModes (fileMode status) ownerExecuteMode /= nullFileMode

-- | Where 'stageRepository' builds the repository for the token, inside the directory.
startingDirectory :: FilePath -> T.Text -> FilePath
startingDirectory repo token =
  repo <> "/" <> startingName token

-- | The name of 'startingDirectory'.
startingName :: T.Text -> FilePath
startingName token =
  ".lockstep-start-" <> T.unpack token

-- | The directory the launcher clones one attempt into ('cloneRepository'), in the folder.
cloneName :: FilePath -> FilePath
cloneName attempt =
  ".lockstep-clone-" <> attempt

startedMarker :: FilePath -> FilePath
startedMarker gitDir =
  gitDir <> "/lockstep-started"

{- | Whether the directory's @.git@ is a real directory that
'initializeRepository' made for the token: a start whose result was not
recorded. Any other repository is someone else's.
-}
startedBy :: FilePath -> T.Text -> IO Bool
startedBy repo token = do
  status <- try (getSymbolicLinkStatus (repo <> "/.git"))
  case status of
    Right s | isDirectory s -> do
      marker <- try (BS.readFile (startedMarker (repo <> "/.git")))
      pure $ case marker of
        Right bytes -> bytes == TE.encodeUtf8 token
        Left (_ :: IOException) -> False
    Right _ -> pure False
    Left (_ :: IOException) -> pure False

-- | Whether the repository holds the commit (a repository it was seen with before).
holdsCommit :: FilePath -> T.Text -> IO Bool
holdsCommit repo commit =
  if isCommitId commit
    then either (const False) (const True) <$> git [] repo ["cat-file", "-e", T.unpack commit <> "^{commit}"]
    else pure False

data CommitMeta
  = CommitMeta
  { metaMessage :: T.Text
  , metaEpoch :: Integer
  }
  deriving (Eq, Show)

{- | G5: a commit of the changes on top of the parent, by the Supervisor's
identity at the given time, through a private index (the repository's own
index is not used). Refused by 'checkChanges', @blob-mismatch@ if Git stores
other bytes than given, @parent-invalid@.
-}
commitChanges :: FilePath -> T.Text -> [Change] -> CommitMeta -> IO (Either T.Text T.Text)
commitChanges repo parent changes meta =
  case checkChanges changes of
    Left code -> pure (Left code)
    Right checked
      | not (isCommitId parent) -> pure (Left (T.pack "parent-invalid"))
      | otherwise -> do
          tmpRoot <- getTemporaryDirectory
          suffix <- TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 12 :: IO BS.ByteString)
          let
            scratch = tmpRoot <> "/lockstep-commit-" <> T.unpack suffix
          -- Any failure of the private index's files is a refusal; nothing reaches a branch here.
          made <-
            try (createDirectory scratch >> (commitIn scratch checked `finally` removeQuietly scratch))
          pure $ case made of
            Right result -> result
            Left (e :: IOException) -> Left (T.pack "commit-failed: " <> T.take 200 (T.pack (show e)))
 where
  removeQuietly dir =
    void (try (removeDirectoryRecursive dir) :: IO (Either IOException ()))
  stamp = T.pack (show (metaEpoch meta) <> " +0000")
  identity =
    [ (T.pack "GIT_AUTHOR_NAME", supervisorName)
    , (T.pack "GIT_AUTHOR_EMAIL", supervisorEmail)
    , (T.pack "GIT_AUTHOR_DATE", stamp)
    , (T.pack "GIT_COMMITTER_NAME", supervisorName)
    , (T.pack "GIT_COMMITTER_EMAIL", supervisorEmail)
    , (T.pack "GIT_COMMITTER_DATE", stamp)
    ]
  commitIn scratch checked = do
    let
      index = [(T.pack "GIT_INDEX_FILE", T.pack (scratch <> "/index"))]
      run = git (index <> identity) repo
    readTree <- run ["read-tree", T.unpack parent]
    case readTree of
      Left _ -> pure (Left (T.pack "parent-invalid"))
      Right _ -> do
        staged <- stageAll run scratch checked
        case staged of
          Left code -> pure (Left code)
          Right () -> do
            tree <- fmap (T.strip . TE.decodeLatin1) <$> run ["write-tree"]
            BS.writeFile (scratch <> "/message") (TE.encodeUtf8 (metaMessage meta))
            case tree of
              Left code -> pure (Left code)
              Right t -> do
                commit <- fmap (T.strip . TE.decodeLatin1) <$> run ["commit-tree", T.unpack t, "-p", T.unpack parent, "-F", scratch <> "/message"]
                pure $ case commit of
                  Right c | isCommitId c -> Right c
                  Right _ -> Left (T.pack "commit-failed")
                  Left code -> Left code
  stageAll run scratch checked =
    case checked of
      [] -> pure (Right ())
      change : rest -> do
        one <- stage run scratch change
        case one of
          Left code -> pure (Left code)
          Right () -> stageAll run scratch rest
  stage run scratch change =
    case changeContent change of
      Nothing -> fmap (const ()) <$> run ["update-index", "--force-remove", "--", T.unpack (changePath change)]
      Just (mode, bytes) -> do
        BS.writeFile (scratch <> "/blob") bytes
        stored <- fmap (T.strip . TE.decodeLatin1) <$> run ["hash-object", "-w", "--no-filters", "--", scratch <> "/blob"]
        case stored of
          Left code -> pure (Left code)
          Right sha
            | sha /= blobId bytes -> pure (Left (T.pack "blob-mismatch"))
            | otherwise ->
                fmap (const ())
                  <$> run ["update-index", "--add", "--cacheinfo", T.unpack (treeModeText mode) <> "," <> T.unpack sha <> "," <> T.unpack (changePath change)]
