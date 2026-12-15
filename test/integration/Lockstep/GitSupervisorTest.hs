{-# LANGUAGE OverloadedStrings #-}

{- | The Supervisor's Git boundary against real Git in disposable repositories
(contract C-P4.4 G2–G6): the basis, the work branch, exact snapshots without
@.git@, what changed in a snapshot, the Supervisor's commit through a private
index, the compare-and-swap branch move, and a repository's own configuration
kept from running anything.
-}
module Lockstep.GitSupervisorTest
  ( tests
  ) where

import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import System.Directory (createDirectory, createDirectoryIfMissing, doesFileExist, doesPathExist, listDirectory, removeFile)
import System.Exit (ExitCode (ExitSuccess))
import System.IO (FilePath, writeFile)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (createNamedPipe, createSymbolicLink, fileMode, getFileStatus, getSymbolicLinkStatus, intersectFileModes, isDirectory, isSymbolicLink, nullFileMode, ownerExecuteMode, readSymbolicLink, setFileMode)
import System.Process qualified as Process
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (Show, show)

import Data.Text.Encoding qualified as TE
import Lockstep.Effects.Changes (sourceArchive)
import Lockstep.Effects.CommitView (CommitView (..), viewTool)
import Lockstep.Effects.GitSupervisor
  ( Basis (..)
  , CommitMeta (..)
  , advanceBranch
  , blobId
  , branchHead
  , checkOutPublished
  , commitChanges
  , commitDiff
  , createBranch
  , observeBasis
  , snapshotChanges
  , stageAdoptedFiles
  , treeEntries
  , writeSnapshot
  )
import Lockstep.Effects.Inventory (readInventory)
import Lockstep.Kernel.GitBasis (Change (..), TreeEntry (..), TreeMode (..), commitIdFromText)
import Lockstep.Kernel.Inventory (EntryContent (..), FolderInventory (..), approves, excludeLines)
import Lockstep.Kernel.Inventory qualified as Inventory
import Lockstep.Runs (changeDiff)

tests :: TestTree
tests =
  testGroup
    "C-P4.4 the Supervisor's Git boundary (real Git)"
    [ testCase "a clean repository's HEAD is the basis" cleanBasis
    , testCase "a changed, staged or untracked file makes it dirty; an ignored one does not" dirty
    , testCase "a missing folder, a plain folder and an unborn HEAD are refused" notUsable
    , testCase "the work branch is created once; elsewhere is branch-exists; a bad name is refused" workBranch
    , testCase "a snapshot is the commit's exact tree: modes and links, no .git, no submodule, not the working tree" snapshot
    , testCase "a snapshot needs an empty, real directory" snapshotDestination
    , testCase "changes in a snapshot: added, changed, made executable and removed files, in path order" changes
    , testCase "a new or changed link, a .git, a pipe or a link made a file is refused" specialFiles
    , testCase "the Supervisor's commit: its identity, parent and tree; the person's index and files untouched" supervisorCommit
    , testCase "the same parent, changes, message and time give the same commit" deterministic
    , testCase "an invalid change set is refused before anything is written" invalidChanges
    , testCase "the branch moves only from the expected commit, never while checked out" branchMove
    , testCase "a repository's configured file-system monitor never runs" inertConfiguration
    , testCase "R2-B1: a diff (as the review and the evidence show it) runs no configured textconv, external diff or pager" inertDiff
    , testCase "R2-B2: a symbolic, dangling or non-commit development ref is refused; main, HEAD, index and files stay" symbolicRefs
    , testCase "R2-B2: a development branch at main's tip moves alone; main and the checkout stay" sameTip
    , testCase "R4-B4: a published clone's checkout is complete only with every file as committed; an interrupted one is finished on retry" cloneCheckout
    , testCase "R4-B4: a clone's checkout never overwrites a file the owner put in the folder; once it is moved away, the retry completes" cloneCheckoutConflict
    , testCase "R4-B4: an adoption commits only the reviewed contents and modes: a same-size edit or a mode change is refused, nothing left" adoptionBoundToContents
    , testCase "R4-B4: a clone's index that does not match its commit is refused and left as it is; restored, the checkout completes" cloneCheckoutDivergedIndex
    , testCase "R4-B4: a clone's checkout runs no configured filter and converts nothing" cloneCheckoutInert
    , testCase "R4-B4: a clone's checkout reads nothing through a linked folder, and its case probe leaves what is already there" cloneCheckoutConfined
    , testCase "R4-B3: the conversation's read, list and search never follow a replacement ref" replacementRefsIgnored
    , testCase "R5 review B4: a source archive is the commit's tree literally: export-ignore, export-subst and eol attributes change nothing; modes and links kept; a submodule refused" exactArchive
    ]

{- | Every regular file, executable and link under the directory (paths
relative to it), as an independent reader (the system's tar) extracted them.
-}
extracted :: FilePath -> IO [(String, Either String (BS.ByteString, Bool))]
extracted root =
  go ""
 where
  go relative = do
    names <- listDirectory (root <> relative)
    L.concat
      <$> traverse
        ( \name -> do
            let
              path = relative <> "/" <> name
              full = root <> path
            status <- getSymbolicLinkStatus full
            if isSymbolicLink status
              then (\target -> [(L.drop 1 path, Left target)]) <$> readSymbolicLink full
              else
                if isDirectory status
                  then go path
                  else (\bytes -> [(L.drop 1 path, Right (bytes, intersectFileModes (fileMode status) ownerExecuteMode /= nullFileMode))]) <$> BS.readFile full
        )
        names

exactArchive :: Assertion
exactArchive =
  withRepo $ \tmp repo -> do
    writeFile (repo <> "/needed.txt") "needed\n"
    writeFile (repo <> "/subst.txt") "commit $Format:%H$\n"
    writeFile (repo <> "/crlf.txt") "one\ntwo\n"
    writeFile (repo <> "/.gitattributes") "needed.txt export-ignore\nsubst.txt export-subst\ncrlf.txt text eol=crlf\n"
    void (gitIn repo ["add", "-A"])
    void (gitIn repo ["commit", "-q", "-m", "attributes"])
    commit <- headOf repo
    c <- maybe (assertFailure "the commit id does not parse") pure (commitIdFromText commit)
    -- What git archive would have delivered: needed.txt left out, subst.txt rewritten (the review's reproduction).
    void (gitIn repo ["archive", "--format=tar", "-o", tmp <> "/git-archive.tar", "HEAD"])
    (_, members, _) <- Process.readCreateProcessWithExitCode ((Process.proc "tar" ["-tf", tmp <> "/git-archive.tar"]) {Process.env = Just gitEnv}) ""
    assertBool ("git archive itself honours export-ignore (the fixture is real): " <> members) ("needed.txt" `L.notElem` L.lines members && "a.txt" `L.elem` L.lines members)
    bytes <- either (assertFailure . ("refused: " <>) . T.unpack) pure =<< sourceArchive repo c (T.pack "project-1")
    again <- either (assertFailure . T.unpack) pure =<< sourceArchive repo c (T.pack "project-1")
    assertBool "the same commit gives the same bytes" (bytes == again)
    BS.writeFile (tmp <> "/out.tar.gz") bytes
    createDirectory (tmp <> "/out")
    (code, _, err) <- Process.readCreateProcessWithExitCode ((Process.proc "tar" ["-xzf", tmp <> "/out.tar.gz", "-C", tmp <> "/out"]) {Process.env = Just gitEnv}) ""
    assertBool ("the system's tar reads it: " <> err) (code == ExitSuccess)
    assertEqualText "one folder, as named" ["project-1"] =<< listDirectory (tmp <> "/out")
    files <- extracted (tmp <> "/out/project-1")
    (entries, _) <- ready (treeEntries repo commit)
    -- The manifest: exactly the tree's paths.
    L.sort (fmap fst files) @?= L.sort (fmap (T.unpack . entryPath) entries)
    for_ entries $ \entry -> do
      blob <- gitBytes repo ["cat-file", "blob", T.unpack (entryBlob entry)]
      case (entryMode entry, L.lookup (T.unpack (entryPath entry)) files) of
        (ModeSymlink, Just (Left target)) -> assertBool ("the link's target: " <> target) (BS.pack (fmap (fromIntegral . fromEnum) target) == blob)
        (ModeExecutable, Just (Right (content, executable))) -> assertBool ("exact and executable: " <> T.unpack (entryPath entry)) (content == blob && executable)
        (ModeFile, Just (Right (content, executable))) -> assertBool ("exact and not executable: " <> T.unpack (entryPath entry)) (content == blob && not executable)
        _ -> assertFailure ("not delivered as committed: " <> T.unpack (entryPath entry))
    assertBool "needed.txt is there" (L.any ((== "needed.txt") . fst) files)
    assertBool "subst.txt is not rewritten" (L.lookup "subst.txt" files == Just (Right (TE.encodeUtf8 (T.pack "commit $Format:%H$\n"), False)))
    assertBool "crlf.txt is not converted" (L.lookup "crlf.txt" files == Just (Right (TE.encodeUtf8 (T.pack "one\ntwo\n"), False)))
    -- A submodule's source is in another repository: refused, not left out.
    void (gitIn repo ["update-index", "--add", "--cacheinfo", "160000," <> T.unpack commit <> ",vendor/lib"])
    void (gitIn repo ["commit", "-q", "-m", "submodule"])
    withSub <- headOf repo
    s <- maybe (assertFailure "the commit id does not parse") pure (commitIdFromText withSub)
    refused <- sourceArchive repo s (T.pack "project-2")
    assertBool "a tree with a submodule is refused" (either ("submodule (vendor/lib)" `T.isInfixOf`) (const False) refused)
 where
  assertEqualText label expected actual = assertBool (label <> ": " <> show actual) (expected == actual)

-- | Runs git in the directory; its stdout as bytes, or the test fails.
gitBytes :: FilePath -> [String] -> IO BS.ByteString
gitBytes dir args = do
  (code, out, err) <- Process.readCreateProcessWithExitCode ((Process.proc "git" ("-C" : dir : args)) {Process.env = Just gitEnv}) ""
  if code == ExitSuccess then pure (TE.encodeUtf8 (T.pack out)) else assertFailure ("git " <> L.unwords args <> ": " <> err)

-- Fixtures ------------------------------------------------------------------------

gitEnv :: [(String, String)]
gitEnv =
  [ ("GIT_AUTHOR_NAME", "Person")
  , ("GIT_AUTHOR_EMAIL", "person@example.invalid")
  , ("GIT_COMMITTER_NAME", "Person")
  , ("GIT_COMMITTER_EMAIL", "person@example.invalid")
  , ("HOME", "/tmp")
  , ("PATH", "/usr/local/bin:/usr/bin:/bin")
  , ("LC_ALL", "C")
  ]

-- | Runs git in the directory; its stdout, or the test fails.
gitIn :: FilePath -> [String] -> IO String
gitIn dir args = do
  (code, out, err) <- Process.readCreateProcessWithExitCode ((Process.proc "git" ("-C" : dir : args)) {Process.env = Just gitEnv}) ""
  if code == ExitSuccess then pure out else assertFailure ("git " <> L.unwords args <> ": " <> err)

line1 :: String -> T.Text
line1 =
  T.strip . T.pack . L.takeWhile (/= '\n')

-- | A repository with a file, an executable, a link and a nested file, committed.
withRepo :: (FilePath -> FilePath -> Assertion) -> Assertion
withRepo body =
  withSystemTempDirectory "lockstep-git" $ \tmp -> do
    let
      repo = tmp <> "/repo"
    createDirectory repo
    void (gitIn repo ["init", "-q", "-b", "main"])
    writeFile (repo <> "/a.txt") "alpha\n"
    createDirectoryIfMissing True (repo <> "/bin")
    writeFile (repo <> "/bin/run.sh") "#!/bin/sh\necho run\n"
    setFileMode (repo <> "/bin/run.sh") 0o755
    createSymbolicLink "a.txt" (repo <> "/link")
    createDirectoryIfMissing True (repo <> "/nested/dir")
    writeFile (repo <> "/nested/dir/c.txt") "gamma\n"
    writeFile (repo <> "/.gitignore") "ignored.log\n"
    void (gitIn repo ["add", "-A"])
    void (gitIn repo ["commit", "-q", "-m", "start"])
    body tmp repo

headOf :: FilePath -> IO T.Text
headOf repo =
  line1 <$> gitIn repo ["rev-parse", "HEAD"]

ready :: Show e => IO (Either e a) -> IO a
ready action = do
  result <- action
  either (\e -> assertFailure ("unexpected: " <> show e)) pure result

refusal :: IO (Either T.Text a) -> IO T.Text
refusal action =
  fromLeft "accepted" <$> action

digest :: FilePath -> IO BS.ByteString
digest =
  BS.readFile

meta :: CommitMeta
meta =
  CommitMeta {metaMessage = "Fix: the bug\n\nLockstep-Work-Order: test\n", metaEpoch = 1700000000}

-- Cases -----------------------------------------------------------------------------

cleanBasis :: Assertion
cleanBasis =
  withRepo $ \_ repo -> do
    basis <- ready (observeBasis repo)
    commit <- headOf repo
    tree <- line1 <$> gitIn repo ["rev-parse", "HEAD^{tree}"]
    basis @?= Basis commit tree

dirty :: Assertion
dirty =
  withRepo $ \_ repo -> do
    writeFile (repo <> "/ignored.log") "noise\n"
    ignored <- refusal (observeBasis repo)
    ignored @?= "accepted"
    writeFile (repo <> "/a.txt") "changed\n"
    changed <- refusal (observeBasis repo)
    changed @?= "repository-dirty"
    void (gitIn repo ["add", "a.txt"])
    staged <- refusal (observeBasis repo)
    staged @?= "repository-dirty"
    void (gitIn repo ["commit", "-q", "-m", "more"])
    writeFile (repo <> "/new.txt") "untracked\n"
    untracked <- refusal (observeBasis repo)
    untracked @?= "repository-dirty"

notUsable :: Assertion
notUsable =
  withSystemTempDirectory "lockstep-git-none" $ \tmp -> do
    missing <- refusal (observeBasis (tmp <> "/missing"))
    missing @?= "repository-missing"
    createDirectory (tmp <> "/plain")
    plain <- refusal (observeBasis (tmp <> "/plain"))
    plain @?= "not-a-repository"
    createDirectory (tmp <> "/unborn")
    void (gitIn (tmp <> "/unborn") ["init", "-q"])
    unborn <- refusal (observeBasis (tmp <> "/unborn"))
    unborn @?= "no-commit"

workBranch :: Assertion
workBranch =
  withRepo $ \_ repo -> do
    first <- headOf repo
    ready (createBranch repo "lockstep/wo-1" first)
    -- Never taken over, even at the same commit: nothing shows who made it.
    again <- refusal (createBranch repo "lockstep/wo-1" first)
    again @?= "branch-exists"
    branchHead repo "lockstep/wo-1" >>= (@?= Right (Just first))
    writeFile (repo <> "/b.txt") "beta\n"
    void (gitIn repo ["add", "b.txt"])
    void (gitIn repo ["commit", "-q", "-m", "second"])
    second <- headOf repo
    elsewhere <- refusal (createBranch repo "lockstep/wo-1" second)
    elsewhere @?= "branch-exists"
    bad <- refusal (createBranch repo "lockstep/wo..1" first)
    bad @?= "branch-invalid"
    branchHead repo "lockstep/absent" >>= (@?= Right Nothing)
    current <- line1 <$> gitIn repo ["symbolic-ref", "HEAD"]
    current @?= "refs/heads/main"
    status <- gitIn repo ["status", "--porcelain"]
    status @?= ""

snapshot :: Assertion
snapshot =
  withRepo $ \tmp repo -> do
    let
      other = tmp <> "/other"
      dest = tmp <> "/snap"
    createDirectory other
    void (gitIn other ["init", "-q", "-b", "main"])
    writeFile (other <> "/o.txt") "other\n"
    void (gitIn other ["add", "-A"])
    void (gitIn other ["commit", "-q", "-m", "o"])
    void (gitIn repo ["-c", "protocol.file.allow=always", "submodule", "add", "-q", other, "sub"])
    void (gitIn repo ["commit", "-q", "-m", "with a submodule"])
    commit <- headOf repo
    writeFile (repo <> "/a.txt") "uncommitted\n"
    createDirectory dest
    entries <- ready (writeSnapshot repo commit dest)
    fmap entryPath entries @?= [".gitignore", ".gitmodules", "a.txt", "bin/run.sh", "link", "nested/dir/c.txt"]
    fmap entryMode entries @?= [ModeFile, ModeFile, ModeFile, ModeExecutable, ModeSymlink, ModeFile]
    a <- BS.readFile (dest <> "/a.txt")
    a @?= "alpha\n"
    BS.readFile (dest <> "/nested/dir/c.txt") >>= (@?= "gamma\n")
    target <- readSymbolicLink (dest <> "/link")
    target @?= "a.txt"
    runMode <- fileMode <$> getFileStatus (dest <> "/bin/run.sh")
    assertBool "the executable stays executable" (runMode `mod` 0o1000 == 0o755)
    top <- L.sort <$> listDirectory dest
    top @?= [".gitignore", ".gitmodules", "a.txt", "bin", "link", "nested"]
    listed <- ready (treeEntries repo commit)
    snd listed @?= ["sub"]
    fmap entryBlob entries @?= fmap entryBlob (fst listed)
    fmap entryBlob (L.find ((== "a.txt") . entryPath) entries) @?= Just (blobId "alpha\n")

snapshotDestination :: Assertion
snapshotDestination =
  withRepo $ \tmp repo -> do
    commit <- headOf repo
    createDirectory (tmp <> "/full")
    writeFile (tmp <> "/full/x") "x"
    full <- refusal (writeSnapshot repo commit (tmp <> "/full"))
    full @?= "snapshot-destination-invalid"
    createDirectory (tmp <> "/empty")
    createSymbolicLink (tmp <> "/empty") (tmp <> "/linked")
    linked <- refusal (writeSnapshot repo commit (tmp <> "/linked"))
    linked @?= "snapshot-destination-invalid"
    missing <- refusal (writeSnapshot repo commit (tmp <> "/missing"))
    missing @?= "snapshot-destination-invalid"
    stale <- refusal (writeSnapshot repo "0123456789012345678901234567890123456789" (tmp <> "/empty"))
    assertBool ("an unknown commit is refused: " <> T.unpack stale) (stale /= "accepted")

withSnapshot :: (FilePath -> FilePath -> T.Text -> [TreeEntry] -> FilePath -> Assertion) -> Assertion
withSnapshot body =
  withRepo $ \tmp repo -> do
    commit <- headOf repo
    let
      dest = tmp <> "/snap"
    createDirectory dest
    entries <- ready (writeSnapshot repo commit dest)
    body tmp repo commit entries dest

changes :: Assertion
changes =
  withSnapshot $ \_ _ _ entries dest -> do
    unchanged <- ready (snapshotChanges entries dest)
    unchanged @?= []
    writeFile (dest <> "/a.txt") "alpha fixed\n"
    createDirectoryIfMissing True (dest <> "/new")
    writeFile (dest <> "/new/file.txt") "new\n"
    setFileMode (dest <> "/nested/dir/c.txt") 0o755
    removeFile (dest <> "/bin/run.sh")
    createDirectoryIfMissing True (dest <> "/empty/dir")
    found <- ready (snapshotChanges entries dest)
    found
      @?= [ Change "a.txt" (Just (ModeFile, "alpha fixed\n"))
          , Change "bin/run.sh" Nothing
          , Change "nested/dir/c.txt" (Just (ModeExecutable, "gamma\n"))
          , Change "new/file.txt" (Just (ModeFile, "new\n"))
          ]

specialFiles :: Assertion
specialFiles = do
  withSnapshot $ \_ _ _ entries dest -> do
    createSymbolicLink "/etc/passwd" (dest <> "/escape")
    r <- refusal (snapshotChanges entries dest)
    r @?= "special-file"
  withSnapshot $ \_ _ _ entries dest -> do
    removeFile (dest <> "/link")
    createSymbolicLink "nested/dir/c.txt" (dest <> "/link")
    r <- refusal (snapshotChanges entries dest)
    r @?= "special-file"
  withSnapshot $ \_ _ _ entries dest -> do
    removeFile (dest <> "/link")
    writeFile (dest <> "/link") "now a file\n"
    r <- refusal (snapshotChanges entries dest)
    r @?= "special-file"
  withSnapshot $ \_ _ _ entries dest -> do
    createDirectoryIfMissing True (dest <> "/nested/.git")
    writeFile (dest <> "/nested/.git/HEAD") "ref: refs/heads/x\n"
    r <- refusal (snapshotChanges entries dest)
    r @?= "git-directory"
  withSnapshot $ \_ _ _ entries dest -> do
    createDirectoryIfMissing True (dest <> "/.GIT")
    r <- refusal (snapshotChanges entries dest)
    r @?= "git-directory"
  withSnapshot $ \_ _ _ entries dest -> do
    createNamedPipe (dest <> "/pipe") 0o600
    r <- refusal (snapshotChanges entries dest)
    r @?= "special-file"

supervisorCommit :: Assertion
supervisorCommit =
  withSnapshot $ \_ repo basis entries dest -> do
    indexBefore <- digest (repo <> "/.git/index")
    writeFile (dest <> "/a.txt") "alpha fixed\n"
    removeFile (dest <> "/nested/dir/c.txt")
    found <- ready (snapshotChanges entries dest)
    commit <- ready (commitChanges repo basis found meta)
    shown <- gitIn repo ["show", "-s", "--format=%an|%ae|%cn|%ce|%P|%at|%B", T.unpack commit]
    shown @?= "Lockstep Supervisor|supervisor@lockstep.invalid|Lockstep Supervisor|supervisor@lockstep.invalid|" <> T.unpack basis <> "|1700000000|Fix: the bug\n\nLockstep-Work-Order: test\n\n"
    files <- gitIn repo ["ls-tree", "-r", "--name-only", T.unpack commit]
    L.lines files @?= [".gitignore", "a.txt", "bin/run.sh", "link"]
    fixed <- gitIn repo ["show", T.unpack commit <> ":a.txt"]
    fixed @?= "alpha fixed\n"
    indexAfter <- digest (repo <> "/.git/index")
    indexAfter @?= indexBefore
    status <- gitIn repo ["status", "--porcelain"]
    status @?= ""
    head' <- headOf repo
    head' @?= basis
    BS.readFile (repo <> "/a.txt") >>= (@?= "alpha\n")
    branches <- gitIn repo ["branch", "--list"]
    branches @?= "* main\n"

deterministic :: Assertion
deterministic =
  withSnapshot $ \_ repo basis _ _ -> do
    let
      change = [Change "a.txt" (Just (ModeFile, "alpha fixed\n"))]
    c1 <- ready (commitChanges repo basis change meta)
    c2 <- ready (commitChanges repo basis change meta)
    c1 @?= c2
    c3 <- ready (commitChanges repo basis change meta {metaEpoch = 1700000001})
    assertBool "another time is another commit" (c3 /= c1)

invalidChanges :: Assertion
invalidChanges =
  withRepo $ \_ repo -> do
    basis <- headOf repo
    let
      file = Just (ModeFile, "x\n")
      attempt cs = refusal (commitChanges repo basis cs meta)
    before <- gitIn repo ["count-objects"]
    r1 <- attempt [Change "../outside" file]
    r1 @?= "change-path-invalid"
    r2 <- attempt [Change ".git/config" file]
    r2 @?= "change-path-invalid"
    r3 <- attempt [Change "/etc/passwd" file]
    r3 @?= "change-path-invalid"
    r4 <- attempt [Change "a.txt" file, Change "a.txt" Nothing]
    r4 @?= "change-duplicated"
    r5 <- attempt [Change "evil" (Just (ModeSymlink, "/etc/passwd"))]
    r5 @?= "change-symlink"
    r6 <- attempt []
    r6 @?= "change-empty"
    r7 <- refusal (commitChanges repo "not-a-commit" [Change "a.txt" file] meta)
    r7 @?= "parent-invalid"
    after <- gitIn repo ["count-objects"]
    after @?= before

branchMove :: Assertion
branchMove =
  withRepo $ \tmp repo -> do
    basis <- headOf repo
    ready (createBranch repo "lockstep/wo-2" basis)
    c1 <- ready (commitChanges repo basis [Change "a.txt" (Just (ModeFile, "one\n"))] meta)
    c2 <- ready (commitChanges repo basis [Change "a.txt" (Just (ModeFile, "two\n"))] meta)
    ready (advanceBranch repo "lockstep/wo-2" basis c1)
    branchHead repo "lockstep/wo-2" >>= (@?= Right (Just c1))
    again <- refusal (advanceBranch repo "lockstep/wo-2" basis c1)
    again @?= "accepted"
    moved <- refusal (advanceBranch repo "lockstep/wo-2" basis c2)
    moved @?= "branch-moved"
    branchHead repo "lockstep/wo-2" >>= (@?= Right (Just c1))
    void (gitIn repo ["worktree", "add", "-q", tmp <> "/wt", "lockstep/wo-2"])
    busy <- refusal (advanceBranch repo "lockstep/wo-2" c1 c2)
    busy @?= "branch-checked-out"
    branchHead repo "lockstep/wo-2" >>= (@?= Right (Just c1))

inertConfiguration :: Assertion
inertConfiguration =
  withRepo $ \tmp repo -> do
    basis <- headOf repo
    let
      marker = tmp <> "/ran"
      monitor = tmp <> "/monitor.sh"
    writeFile monitor ("#!/bin/sh\ntouch " <> marker <> "\nexit 1\n")
    setFileMode monitor 0o755
    void (gitIn repo ["config", "core.fsmonitor", monitor])
    void (gitIn repo ["config", "core.hooksPath", tmp])
    _ <- observeBasis repo
    createDirectory (tmp <> "/snap")
    entries <- ready (writeSnapshot repo basis (tmp <> "/snap"))
    writeFile (tmp <> "/snap/a.txt") "changed\n"
    found <- ready (snapshotChanges entries (tmp <> "/snap"))
    commit <- ready (commitChanges repo basis found meta)
    ready (createBranch repo "lockstep/wo-3" basis)
    ready (advanceBranch repo "lockstep/wo-3" basis commit)
    ran <- doesFileExist marker
    ran @?= False
    present <- doesPathExist (tmp <> "/snap/.git")
    present @?= False

inertDiff :: Assertion
inertDiff =
  withRepo $ \tmp repo -> do
    basis <- headOf repo
    let
      marker = tmp <> "/converted"
      program = tmp <> "/convert.sh"
    writeFile program ("#!/bin/sh\ntouch " <> marker <> "\necho CONVERTED\ncat \"$1\"\n")
    setFileMode program 0o755
    writeFile (repo <> "/.git/info/attributes") "*.txt diff=sentinel\n"
    void (gitIn repo ["config", "diff.sentinel.textconv", program])
    void (gitIn repo ["config", "diff.external", program])
    void (gitIn repo ["config", "core.pager", program])
    candidate <- ready (commitChanges repo basis [Change "a.txt" (Just (ModeFile, "alpha changed\n"))] meta)
    shown <- ready (commitDiff repo basis candidate)
    assertBool "the raw change is shown" ("+alpha changed" `BS.isInfixOf` shown)
    assertBool "nothing converted it" (not ("CONVERTED" `BS.isInfixOf` shown))
    from <- commitOf basis
    to <- commitOf candidate
    rendered <- changeDiff repo from to
    assertBool "the review's diff is the raw change" ("+alpha changed" `T.isInfixOf` rendered && not ("CONVERTED" `T.isInfixOf` rendered))
    ran <- doesFileExist marker
    ran @?= False
    -- The sentinel is real: Git's own diff, as configured, runs it.
    witnessed <- gitIn repo ["diff", "--no-ext-diff", T.unpack basis, T.unpack candidate]
    assertBool "a plain git diff converts" ("CONVERTED" `L.isInfixOf` witnessed)
    doesFileExist marker >>= (@?= True)
 where
  commitOf text =
    maybe (assertFailure ("not a commit id: " <> T.unpack text)) pure (commitIdFromText text)

symbolicRefs :: Assertion
symbolicRefs =
  withRepo $ \_ repo -> do
    basis <- headOf repo
    candidate <- ready (commitChanges repo basis [Change "a.txt" (Just (ModeFile, "one\n"))] meta)
    indexBefore <- digest (repo <> "/.git/index")
    void (gitIn repo ["symbolic-ref", "refs/heads/lockstep/development", "refs/heads/main"])
    branchHead repo "lockstep/development" >>= (@?= Left "branch-symbolic")
    made <- refusal (createBranch repo "lockstep/development" basis)
    made @?= "branch-symbolic"
    moved <- refusal (advanceBranch repo "lockstep/development" basis candidate)
    moved @?= "branch-symbolic"
    -- A dangling symbolic ref is refused too, and its target is never created.
    void (gitIn repo ["symbolic-ref", "refs/heads/lockstep/dangling", "refs/heads/elsewhere"])
    branchHead repo "lockstep/dangling" >>= (@?= Left "branch-symbolic")
    dangling <- refusal (createBranch repo "lockstep/dangling" basis)
    dangling @?= "branch-symbolic"
    elsewhere <- gitExitCode repo ["rev-parse", "--verify", "--quiet", "refs/heads/elsewhere"]
    elsewhere @?= False
    -- A ref to a blob (Git will not make one; a loose ref file can say anything) is not a branch Lockstep moves.
    blob <- line1 <$> gitIn repo ["rev-parse", basis' basis "a.txt"]
    writeFile (repo <> "/.git/refs/heads/lockstep/blob") (T.unpack blob <> "\n")
    branchHead repo "lockstep/blob" >>= (@?= Left "branch-unexpected")
    -- Nothing of the person's moved.
    headOf repo >>= (@?= basis)
    gitIn repo ["symbolic-ref", "HEAD"] >>= (@?= "refs/heads/main") . line1
    gitIn repo ["rev-parse", "refs/heads/main"] >>= (@?= basis) . line1
    digest (repo <> "/.git/index") >>= (@?= indexBefore)
    gitIn repo ["status", "--porcelain"] >>= (@?= "")
    BS.readFile (repo <> "/a.txt") >>= (@?= "alpha\n")
 where
  basis' commit path =
    T.unpack commit <> ":" <> path

sameTip :: Assertion
sameTip =
  withRepo $ \_ repo -> do
    basis <- headOf repo
    void (gitIn repo ["branch", "other"])
    ready (createBranch repo "lockstep/development" basis)
    candidate <- ready (commitChanges repo basis [Change "a.txt" (Just (ModeFile, "one\n"))] meta)
    indexBefore <- digest (repo <> "/.git/index")
    ready (advanceBranch repo "lockstep/development" basis candidate)
    branchHead repo "lockstep/development" >>= (@?= Right (Just candidate))
    gitIn repo ["rev-parse", "refs/heads/main"] >>= (@?= basis) . line1
    gitIn repo ["rev-parse", "refs/heads/other"] >>= (@?= basis) . line1
    gitIn repo ["symbolic-ref", "HEAD"] >>= (@?= "refs/heads/main") . line1
    digest (repo <> "/.git/index") >>= (@?= indexBefore)
    gitIn repo ["status", "--porcelain"] >>= (@?= "")
    BS.readFile (repo <> "/a.txt") >>= (@?= "alpha\n")

{- | A clone as 'Lockstep.Effects.GitSupervisor.cloneRepository' publishes it
(no HTTPS here: a bare copy of the repository, made the folder's @.git@), with
no index and no files: its checkout not begun.
-}
publishedClone :: FilePath -> FilePath -> IO ()
publishedClone repo folder = do
  void (gitIn repo ["clone", "--bare", "--quiet", repo, folder <> "/.git"])
  void (gitIn (folder <> "/.git") ["config", "core.bare", "false"])

cloneCheckout :: Assertion
cloneCheckout =
  withRepo $ \tmp repo -> do
    let
      folder = tmp <> "/clone"
    createDirectory folder
    publishedClone repo folder
    -- An interrupted checkout: the index is there, the files are not. The index is no proof of completion.
    void (gitIn folder ["read-tree", "HEAD"])
    present <- doesFileExist (folder <> "/a.txt")
    assertBool "the interrupted checkout wrote no file" (not present)
    ready (checkOutPublished folder)
    BS.readFile (folder <> "/a.txt") >>= (@?= "alpha\n")
    BS.readFile (folder <> "/nested/dir/c.txt") >>= (@?= "gamma\n")
    readSymbolicLink (folder <> "/link") >>= (@?= "a.txt")
    executable <- fileMode <$> getFileStatus (folder <> "/bin/run.sh")
    assertBool "the executable bit is checked out" (executable `div` 64 `mod` 2 == 1)
    gitIn folder ["status", "--porcelain"] >>= (@?= "")
    -- A file lost after a partial checkout is written again; complete, a retry changes nothing.
    removeFile (folder <> "/nested/dir/c.txt")
    ready (checkOutPublished folder)
    BS.readFile (folder <> "/nested/dir/c.txt") >>= (@?= "gamma\n")
    ready (checkOutPublished folder)
    gitIn folder ["status", "--porcelain"] >>= (@?= "")

cloneCheckoutConflict :: Assertion
cloneCheckoutConflict =
  withRepo $ \tmp repo -> do
    let
      folder = tmp <> "/clone"
    createDirectory folder
    -- The destination changed while it was being cloned: the owner put files there.
    writeFile (folder <> "/a.txt") "the owner's own\n"
    writeFile (folder <> "/notes.txt") "the owner's notes\n"
    publishedClone repo folder
    refused <- refusal (checkOutPublished folder)
    assertBool ("the checkout is not complete, and says which file: " <> T.unpack refused) ("checkout-incomplete" `T.isPrefixOf` refused && "a.txt" `T.isInfixOf` refused)
    BS.readFile (folder <> "/a.txt") >>= (@?= "the owner's own\n")
    BS.readFile (folder <> "/notes.txt") >>= (@?= "the owner's notes\n")
    BS.readFile (folder <> "/nested/dir/c.txt") >>= (@?= "gamma\n")
    -- Refused again while the owner's file is there: never overwritten.
    again <- refusal (checkOutPublished folder)
    assertBool "still incomplete" ("checkout-incomplete" `T.isPrefixOf` again)
    BS.readFile (folder <> "/a.txt") >>= (@?= "the owner's own\n")
    -- The owner moves it away: the retry completes, and their other file stays.
    removeFile (folder <> "/a.txt")
    ready (checkOutPublished folder)
    BS.readFile (folder <> "/a.txt") >>= (@?= "alpha\n")
    BS.readFile (folder <> "/notes.txt") >>= (@?= "the owner's notes\n")

{- | R4 B4: an index that does not name the cloned commit (emptied during the
setup, or changed by its owner) is refused before anything is written, and
left as it is; once it matches again, the checkout completes.
-}
cloneCheckoutDivergedIndex :: Assertion
cloneCheckoutDivergedIndex =
  withRepo $ \tmp repo -> do
    let
      folder = tmp <> "/clone"
    createDirectory folder
    publishedClone repo folder
    void (gitIn folder ["read-tree", "--empty"])
    emptied <- refusal (checkOutPublished folder)
    assertBool ("an emptied index is refused: " <> T.unpack emptied) ("checkout-index-diverged" `T.isPrefixOf` emptied)
    listDirectory folder >>= (@?= [".git"])
    void (gitIn folder ["read-tree", "HEAD"])
    void (gitIn folder ["rm", "--cached", "-q", "a.txt"])
    staged <- refusal (checkOutPublished folder)
    assertBool ("a staged change is refused, and named: " <> T.unpack staged) ("checkout-index-diverged: a.txt" `T.isPrefixOf` staged)
    staying <- gitIn folder ["diff-index", "--cached", "--name-only", "HEAD"]
    staying @?= "a.txt\n"
    listDirectory folder >>= (@?= [".git"])
    void (gitIn folder ["reset", "-q"])
    ready (checkOutPublished folder)
    BS.readFile (folder <> "/a.txt") >>= (@?= "alpha\n")
    status <- gitIn folder ["status", "--porcelain"]
    status @?= ""

{- | R4 B4: a clone's checkout reads, checks and writes nothing through a
linked folder, even when what it points to holds the committed bytes: it is
refused and left with its target. A file or link already at the case probe's
old fixed name in the Git directory is left as it is. Once the owner moves
the link aside, the checkout completes.
-}
cloneCheckoutConfined :: Assertion
cloneCheckoutConfined =
  withRepo $ \tmp repo -> do
    let
      folder = tmp <> "/clone"
      outside = tmp <> "/outside"
      victim = tmp <> "/victim.txt"
    createDirectory folder
    publishedClone repo folder
    void (gitIn folder ["read-tree", "HEAD"])
    createDirectoryIfMissing True (outside <> "/dir")
    writeFile (outside <> "/dir/c.txt") "gamma\n"
    createSymbolicLink outside (folder <> "/nested")
    writeFile victim "keep\n"
    createSymbolicLink victim (folder <> "/.git/.lockstep-case-probe")
    writeFile (folder <> "/.git/.LOCKSTEP-CASE-PROBE-OWN") "own\n"
    linked <- refusal (checkOutPublished folder)
    assertBool ("a linked folder is refused, though it holds the committed bytes: " <> T.unpack linked) ("checkout-path-linked: nested/dir/c.txt" `T.isPrefixOf` linked)
    BS.readFile (outside <> "/dir/c.txt") >>= (@?= "gamma\n")
    listDirectory outside >>= (@?= ["dir"])
    BS.readFile victim >>= (@?= "keep\n")
    readSymbolicLink (folder <> "/.git/.lockstep-case-probe") >>= (@?= victim)
    BS.readFile (folder <> "/.git/.LOCKSTEP-CASE-PROBE-OWN") >>= (@?= "own\n")
    removeFile (folder <> "/nested")
    ready (checkOutPublished folder)
    BS.readFile (folder <> "/nested/dir/c.txt") >>= (@?= "gamma\n")
    status <- gitIn folder ["status", "--porcelain"]
    status @?= ""
    BS.readFile victim >>= (@?= "keep\n")
    probes <- L.filter (".lockstep-case-probe-" `L.isPrefixOf`) <$> listDirectory (folder <> "/.git")
    probes @?= []

{- | R4 B4: a clone's checkout runs no configured filter (in any scope the
repository can name it) and converts nothing: the files are the committed
bytes, and the filter's program never runs.
-}
cloneCheckoutInert :: Assertion
cloneCheckoutInert =
  withSystemTempDirectory "lockstep-inert" $ \tmp -> do
    let
      repo = tmp <> "/repo"
      folder = tmp <> "/clone"
      marker = tmp <> "/MARKER"
      program = "sh -c 'echo ran >> " <> marker <> "; cat'"
    createDirectory repo
    void (gitIn repo ["init", "-q", "-b", "main"])
    writeFile (repo <> "/.gitattributes") "*.txt filter=demo text eol=crlf\n"
    writeFile (repo <> "/a.txt") "one\ntwo\n"
    void (gitIn repo ["add", "-A"])
    void (gitIn repo ["commit", "-q", "-m", "filtered"])
    createDirectory folder
    publishedClone repo folder
    traverse_ (\key -> gitIn (folder <> "/.git") ["config", "filter.demo." <> key, program]) ["smudge", "clean", "process"]
    void (gitIn (folder <> "/.git") ["config", "filter.demo.required", "true"])
    ready (checkOutPublished folder)
    doesFileExist marker >>= (@?= False)
    BS.readFile (folder <> "/a.txt") >>= (@?= "one\ntwo\n")
    BS.readFile (folder <> "/.gitattributes") >>= (@?= "*.txt filter=demo text eol=crlf\n")

{- | R4 B3: the conversation's tools read a commit's own objects: a
replacement ref for it (@git replace@) is not followed by read, list or
search.
-}
replacementRefsIgnored :: Assertion
replacementRefsIgnored =
  withSystemTempDirectory "lockstep-replace" $ \tmp -> do
    let
      repo = tmp <> "/repo"
      head' = L.takeWhile (/= '\n') <$> gitIn repo ["rev-parse", "HEAD"]
    createDirectory repo
    void (gitIn repo ["init", "-q", "-b", "main"])
    writeFile (repo <> "/a.txt") "original\n"
    void (gitIn repo ["add", "a.txt"])
    void (gitIn repo ["commit", "-q", "-m", "original"])
    first <- head'
    removeFile (repo <> "/a.txt")
    writeFile (repo <> "/b.txt") "replacement\n"
    void (gitIn repo ["add", "-A"])
    void (gitIn repo ["commit", "-q", "-m", "replacement"])
    second <- head'
    void (gitIn repo ["replace", first, second])
    followed <- gitIn repo ["ls-tree", "--name-only", first]
    followed @?= "b.txt\n"
    commit <- maybe (assertFailure "not a commit id") pure (commitIdFromText (T.pack first))
    let
      view = CommitView {viewRepository = repo, viewCommit = commit, viewAuthorized = pure (Right ())}
      call op args = TE.decodeUtf8 <$> viewTool view (T.pack op) (TE.encodeUtf8 (T.pack ("{\"seq\": 1, \"op\": \"" <> op <> "\", \"args\": " <> args <> "}")))
    readOne <- call "read" "{\"path\": \"a.txt\"}"
    assertBool ("read gives the commit's own file: " <> T.unpack readOne) ("original" `T.isInfixOf` readOne && "\"ok\"" `T.isInfixOf` readOne)
    listed <- call "list" "{\"path\": \"\"}"
    assertBool ("list gives the commit's own tree: " <> T.unpack listed) ("a.txt" `T.isInfixOf` listed && not ("b.txt" `T.isInfixOf` listed))
    found <- call "search" "{\"pattern\": \"replacement|original\", \"path\": \"\"}"
    assertBool ("search finds only the commit's own content: " <> T.unpack found) ("a.txt" `T.isInfixOf` found && "original" `T.isInfixOf` found && not ("b.txt" `T.isInfixOf` found))

adoptionBoundToContents :: Assertion
adoptionBoundToContents =
  withSystemTempDirectory "lockstep-adopt" $ \tmp -> do
    let
      folder = tmp <> "/notes"
      starting = L.filter (".lockstep-start-" `L.isPrefixOf`)
    createDirectory folder
    writeFile (folder <> "/a.txt") "alpha\n"
    writeFile (folder <> "/run.sh") "#!/bin/sh\n"
    setFileMode (folder <> "/run.sh") 0o755
    createSymbolicLink "a.txt" (folder <> "/link")
    reviewed <- ready (readInventory folder)
    let
      contentOf path = Inventory.entryContent =<< L.find ((== path) . Inventory.entryPath) (inventoryEntries reviewed)
      -- As the service checks it: the folder as it is then, and the index staged.
      asNow staged = either (const False) (\found -> approves reviewed found staged) <$> readInventory folder
      -- Only the index against the review (the folder's own entries not compared).
      asStaged staged = pure (approves reviewed reviewed staged)
      start check = refusal (stageAdoptedFiles folder "token" "main" (excludeLines reviewed) check meta)
    contentOf "a.txt" @?= Just (EntryContent (blobId "alpha\n") False)
    contentOf "run.sh" @?= Just (EntryContent (blobId "#!/bin/sh\n") True)
    contentOf "link" @?= Just (EntryContent (blobId "a.txt") False)
    -- An edit that keeps the size, after the review.
    writeFile (folder <> "/a.txt") "ALPHA\n"
    edited <- start asNow
    edited @?= "not-approved"
    -- The staged index itself must hold the reviewed bytes.
    staleBytes <- start asStaged
    staleBytes @?= "not-approved"
    writeFile (folder <> "/a.txt") "alpha\n"
    -- The same bytes, another mode.
    setFileMode (folder <> "/run.sh") 0o644
    staleMode <- start asStaged
    staleMode @?= "not-approved"
    setFileMode (folder <> "/run.sh") 0o755
    left <- listDirectory folder
    assertBool "a refused start leaves no repository and no unfinished build" (L.notElem ".git" left && L.null (starting left))
    -- As reviewed: committed exactly so.
    commit <- ready (stageAdoptedFiles folder "token" "main" (excludeLines reviewed) asNow meta)
    tree <- gitIn folder ["--git-dir=" <> folder <> "/.lockstep-start-token", "ls-tree", "-r", T.unpack commit]
    L.sort (L.lines tree)
      @?= L.sort
        [ "100644 blob " <> T.unpack (blobId "alpha\n") <> "\ta.txt"
        , "120000 blob " <> T.unpack (blobId "a.txt") <> "\tlink"
        , "100755 blob " <> T.unpack (blobId "#!/bin/sh\n") <> "\trun.sh"
        ]

-- | Whether git exited 0.
gitExitCode :: FilePath -> [String] -> IO Bool
gitExitCode dir args = do
  (code, _, _) <- Process.readCreateProcessWithExitCode ((Process.proc "git" ("-C" : dir : args)) {Process.env = Just gitEnv}) ""
  pure (code == ExitSuccess)
