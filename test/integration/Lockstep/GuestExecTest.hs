{-# LANGUAGE OverloadedStrings #-}

{- | The guest executor (@runtime/vm/guest-exec@) with real processes, run as
a VM runs it: the Supervisor's steps as root, a role's calls as its own
account (@engineer@, @check@), each with its home (as @sudo -H@ gives it).
These are the boundaries R2-B4 and R2-B6 rest on: a cancelled call ends its
whole process group; a process that left its group is ended by settling the
account; a recorded process number taken by another process is never
signalled; the verifier's workspace keeps the candidate exactly; a reader
cannot write the Implementer's workspace.
-}
module Lockstep.GuestExecTest
  ( tests
  ) where

import Control.Concurrent (forkIO, threadDelay)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Exception (finally)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Maybe (catMaybes, isJust)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist, listDirectory, makeAbsolute)
import System.IO (FilePath)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (fileOwner, getFileStatus, setFileMode, setOwnerAndGroup)
import System.Posix.Types (UserID)
import System.Posix.User (getUserEntryForName, userGroupID, userID)
import System.Process (getPid, getProcessExitCode, spawnProcess, terminateProcess)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertEqual, assertFailure, testCase)
import Text.Read (readMaybe)
import Text.Show (show)

import Lockstep.Effects.Process (RunResult (..), newCancel, runDirect, runDirectInput)
import Lockstep.Kernel.Runner (Limits (..), RunOutcome (..), RunSpec (..), runnerEnvironment)

tests :: TestTree
tests =
  testGroup
    "Guest executor (real processes)"
    [ testCase "cancelling a running call ends its whole process group, and the call says it was cancelled" cancelEndsGroup
    , testCase "a process that left its call's group is ended by settling the account, and restoring refuses while one cannot be" settleEndsEscapes
    , testCase "a recorded process number now held by another process is not signalled" reusedNumber
    , testCase "in the verifier's workspace a check adds outputs but cannot change, remove or rename the candidate; a change is reported" protectedWorkspace
    , testCase "a reader's account cannot write the Implementer's workspace" readerCannotWrite
    , testCase "frames that are not one tree are refused before anything is written; nothing is written through a link" restoreNeverThroughLinks
    , testCase "between checks, what an earlier check left is removed but the declared outputs; links are removed, not followed" cleanBetweenChecks
    , testCase "PR7 review N3a: between checks, the check account's whole home (its containers' storage and configuration included), a store it configured elsewhere and its scratch files are removed; another account's are not" cleanOutsideWorkspace
    , testCase "PR7 review N1: settling an account ends its rootless containers' processes (its subordinate ids); another account's containers and other accounts are untouched" settleContainers
    ]

-- Harness ----------------------------------------------------------------------------------

guestPath :: IO FilePath
guestPath =
  makeAbsolute "runtime/vm/guest-exec"

-- | The command as the account (as sudo -u ACCOUNT -H makes it in a VM), or as root.
as :: Maybe String -> [String] -> Maybe BS.ByteString -> IO RunResult
as account argv input = do
  cancel <- newCancel
  let
    spec =
      RunSpec
        { runArgv = fmap T.pack (maybe argv (\a -> ["setpriv", "--reuid=" <> a, "--regid=" <> a, "--init-groups", "--"] <> argv) account)
        , runDirectory = "/"
        , runEnvironment = runnerEnvironment (T.pack (maybe "/root" ("/home/" <>) account))
        , runLimits = Limits {limitWallMillis = 120000, limitStdoutBytes = 64 * 1048576, limitStderrBytes = 262144}
        }
  result <- maybe (runDirect cancel spec) (runDirectInput cancel spec) input
  either (\reason -> assertFailure ("could not run " <> show argv <> ": " <> T.unpack reason)) pure result

guest :: Maybe String -> [String] -> Maybe BS.ByteString -> IO RunResult
guest account args input = do
  path <- guestPath
  as account (["python3", path] <> args) input

stdoutText :: RunResult -> T.Text
stdoutText =
  TE.decodeUtf8With lenientDecode . resultStdout

exitedWith :: Int -> RunResult -> Bool
exitedWith code r =
  resultOutcome r == Exited code

uidOf :: String -> IO UserID
uidOf name =
  userID <$> getUserEntryForName name

-- | The processes of the account now.
processesOf :: UserID -> IO [Int]
processesOf uid = do
  entries <- listDirectory "/proc"
  owned <-
    traverse
      ( \e -> case readMaybe e :: Maybe Int of
          Nothing -> pure Nothing
          Just pid -> do
            here <- doesDirectoryExist ("/proc/" <> e)
            if not here then pure Nothing else (\s -> if fileOwner s == uid then Just pid else Nothing) <$> getFileStatus ("/proc/" <> e)
      )
      entries
  pure (catMaybes owned)

alive :: Int -> IO Bool
alive pid =
  doesFileExist ("/proc/" <> show pid <> "/stat")

-- | Waits (up to 10 s) for the condition.
eventually :: String -> IO Bool -> Assertion
eventually description check =
  go (100 :: Int)
 where
  go remaining = do
    ok <- check
    case () of
      _
        | ok -> pure ()
        | remaining <= 0 -> assertFailure ("timed out waiting for: " <> description)
        | otherwise -> threadDelay 100000 >> go (remaining - 1)

-- | Every process of the role accounts is ended afterwards, whatever the test did.
settled :: Assertion -> Assertion
settled action =
  action `finally` void (guest Nothing ["--settle", "engineer", "check"] Nothing)

-- | A workspace directory the role accounts can reach.
withWorkspace :: (FilePath -> Assertion) -> Assertion
withWorkspace action =
  withSystemTempDirectory "lockstep-guest" $ \root -> do
    setFileMode root 0o755
    action (root <> "/work")

-- | One file frame of Lockstep.Kernel.Candidate's format.
fileFrame :: String -> String -> BS.ByteString
fileFrame path body =
  TE.encodeUtf8 (T.pack ("f" <> path <> "\0" <> show (L.length body) <> "\0" <> body))

-- | One link frame: the path is a symbolic link to the target.
linkFrame :: String -> String -> BS.ByteString
linkFrame path target =
  TE.encodeUtf8 (T.pack ("l" <> path <> "\0" <> show (L.length target) <> "\0" <> target))

{- | A disposable sentinel outside the workspace (beside it, in the test's
own temporary directory): a directory holding one file.
-}
withSentinel :: FilePath -> (FilePath -> Assertion) -> Assertion
withSentinel workspace action = do
  let
    outside = workspace <> "-outside"
  createDirectoryIfMissing True outside
  setFileMode outside 0o777
  BS.writeFile (outside <> "/sentinel") "untouched\n"
  action outside

-- | The sentinel is as it was: its one file, unchanged.
sentinelUnchanged :: FilePath -> Assertion
sentinelUnchanged outside = do
  assertEqual "the sentinel directory holds only its file" ["sentinel"] =<< listDirectory outside
  assertEqual "the sentinel is unchanged" "untouched\n" =<< BS.readFile (outside <> "/sentinel")

request :: Int -> String -> String -> BS.ByteString
request sequenceNumber op args =
  TE.encodeUtf8 (T.pack ("{\"v\":1,\"seq\":" <> show sequenceNumber <> ",\"op\":\"" <> op <> "\",\"args\":" <> args <> "}"))

toolCall :: String -> FilePath -> String -> Int -> String -> String -> IO RunResult
toolCall account workspace invocation sequenceNumber op args =
  guest (Just account) ["--workspace", workspace, "--invocation", invocation, "--op", op, "--limit-seconds", "60"] (Just (request sequenceNumber op args))

-- Cases -------------------------------------------------------------------------------------

cancelEndsGroup :: Assertion
cancelEndsGroup =
  withWorkspace $ \workspace -> settled $ do
    restored <- guest Nothing ["--restore", "--workspace", workspace, "--owner", "engineer"] (Just (fileFrame "README" "hi\n"))
    assertBool ("restored: " <> show (resultOutcome restored)) (exitedWith 0 restored)
    engineer <- uidOf "engineer"
    done <- newEmptyMVar
    -- A call whose command starts a child in its group and waits on another.
    _ <- forkIO (toolCall "engineer" workspace "abc1" 1 "exec" "{\"command\":\"sleep 300 & sleep 301\"}" >>= putMVar done)
    let
      record = "/home/engineer/.cache/lockstep-exec/abc1-1.pgid"
    eventually "the call to record its process group" (doesFileExist record)
    eventually "both sleeps to run" ((>= 3) . L.length <$> processesOf engineer)
    cancelled <- guest (Just "engineer") ["--cancel", "abc1", "1"] Nothing
    assertEqual "the cancel says the group is gone" "cancelled" (T.strip (stdoutText cancelled))
    answer <- takeMVar done
    assertBool ("the call says it was cancelled: " <> T.unpack (stdoutText answer)) ("\"outcome\": \"cancelled\"" `T.isInfixOf` stdoutText answer)
    eventually "no process of the account to be left" (L.null <$> processesOf engineer)
    gone <- doesFileExist record
    assertBool "the call's record is removed" (not gone)
    again <- guest (Just "engineer") ["--cancel", "abc1", "1"] Nothing
    assertEqual "a second cancel finds nothing" "not-running" (T.strip (stdoutText again))

settleEndsEscapes :: Assertion
settleEndsEscapes =
  withWorkspace $ \workspace -> settled $ do
    _ <- guest Nothing ["--restore", "--workspace", workspace, "--owner", "engineer"] (Just (fileFrame "README" "hi\n"))
    engineer <- uidOf "engineer"
    -- The call ends at once, but leaves a process in a session of its own.
    escaped <- toolCall "engineer" workspace "abc2" 1 "exec" "{\"command\":\"setsid sleep 300 > /dev/null 2>&1 < /dev/null & echo left\"}"
    assertBool ("the call ends: " <> T.unpack (stdoutText escaped)) ("left" `T.isInfixOf` stdoutText escaped)
    eventually "the escaped process to run" (not . L.null <$> processesOf engineer)
    -- Restoring the workspace for the next role first ends it.
    restored <- guest Nothing ["--restore", "--workspace", workspace, "--owner", "engineer"] (Just (fileFrame "README" "again\n"))
    assertBool "restoring succeeds once it is ended" (exitedWith 0 restored)
    assertEqual "no process of the account is left" [] =<< processesOf engineer
    refused <- guest Nothing ["--settle", "root"] Nothing
    assertBool "only role accounts are settled" (exitedWith 64 refused)

reusedNumber :: Assertion
reusedNumber =
  withWorkspace $ \_ -> settled $ do
    -- Another process of the account, holding a number a stale record names.
    -- (The shell waits a moment, so the child has its own session before the runner ends the shell's group.)
    other <- as (Just "engineer") ["sh", "-c", "setsid sleep 300 > /dev/null 2>&1 < /dev/null & echo $!; sleep 1"] Nothing
    pid <- maybe (assertFailure ("no process number: " <> T.unpack (stdoutText other))) pure (readMaybe (T.unpack (T.strip (stdoutText other))) :: Maybe Int)
    eventually "the other process to run" (alive pid)
    let
      directory = "/home/engineer/.cache/lockstep-exec"
      record = directory <> "/abc3-1.pgid"
    account <- getUserEntryForName "engineer"
    createDirectoryIfMissing True directory
    BS.writeFile record (TE.encodeUtf8 (T.pack (show pid <> " 1")))
    for_ ["/home/engineer/.cache", directory, record] $ \p -> setOwnerAndGroup p (userID account) (userGroupID account)
    answer <- guest (Just "engineer") ["--cancel", "abc3", "1"] Nothing
    assertEqual "the record's process is not that call's" "not-running" (T.strip (stdoutText answer))
    stillAlive <- alive pid
    assertBool "the other process was not signalled" stillAlive

protectedWorkspace :: Assertion
protectedWorkspace =
  withWorkspace $ \workspace -> settled $ do
    let
      frames = fileFrame "hello.txt" "packaged\n" <> fileFrame "tests/hello.sh" "test -f hello.txt\n"
      check command = as (Just "check") ["bash", "-c", "cd " <> workspace <> " && " <> command] Nothing
    restored <- guest Nothing ["--restore", "--protect", "--workspace", workspace] (Just frames)
    assertBool "restored" (exitedWith 0 restored)
    overwrite <- check "echo changed > hello.txt"
    assertBool "a check cannot change a file of the candidate" (not (exitedWith 0 overwrite))
    removing <- check "rm -f tests/hello.sh"
    assertBool "nor remove one" (not (exitedWith 0 removing))
    renaming <- check "mv hello.txt moved.txt"
    assertBool "nor rename one" (not (exitedWith 0 renaming))
    replacing <- check "rm -rf tests"
    assertBool "nor remove a directory of it" (not (exitedWith 0 replacing))
    building <- check "mkdir -p build && cp hello.txt build/hello.out && echo log > tests/out.log"
    assertBool ("it can add outputs: " <> show (resultOutcome building)) (exitedWith 0 building)
    intact <- guest Nothing ["--intact", "--workspace", workspace] Nothing
    assertBool "the candidate is intact" (exitedWith 0 intact)
    outputs <- guest Nothing ["--generated", "--workspace", workspace] Nothing
    assertEqual "the outputs are listed" ["build/", "tests/out.log"] (T.lines (stdoutText outputs))
    fetched <- guest (Just "check") ["--fetch", "build/hello.out", "--workspace", workspace] Nothing
    assertEqual "a framed output is fetched" "0000000000000009packaged\n" (T.take 25 (stdoutText fetched))
    outside <- guest (Just "check") ["--fetch", "../../etc/passwd", "--workspace", workspace] Nothing
    assertBool "nothing outside the workspace is fetched" (exitedWith 4 outside)
    -- What only root could do is still seen.
    BS.writeFile (workspace <> "/hello.txt") "tampered\n"
    changed <- guest Nothing ["--intact", "--workspace", workspace] Nothing
    assertBool "a changed file is reported" (exitedWith 5 changed)
    assertEqual "by its path" ["hello.txt"] (T.lines (stdoutText changed))

readerCannotWrite :: Assertion
readerCannotWrite =
  withWorkspace $ \workspace -> settled $ do
    _ <- guest Nothing ["--restore", "--workspace", workspace, "--owner", "engineer"] (Just (fileFrame "README" "the basis\n"))
    readable <- toolCall "check" workspace "abc4" 1 "read" "{\"path\":\"README\"}"
    assertBool ("a reader reads: " <> T.unpack (stdoutText readable)) ("the basis" `T.isInfixOf` stdoutText readable)
    written <- toolCall "check" workspace "abc4" 2 "write" "{\"path\":\"README\",\"content\":\"changed\"}"
    assertBool ("a reader's write fails: " <> T.unpack (stdoutText written)) ("\"status\": \"failed\"" `T.isInfixOf` stdoutText written)
    created <- toolCall "check" workspace "abc4" 3 "write" "{\"path\":\"new.txt\",\"content\":\"x\"}"
    assertBool "a reader cannot add a file" ("\"status\": \"failed\"" `T.isInfixOf` stdoutText created)
    executed <- toolCall "check" workspace "abc4" 4 "exec" "{\"command\":\"echo x > README\"}"
    assertBool "a reader's command cannot change it either" ("\"exit\": 1" `T.isInfixOf` stdoutText executed || "\"exit\": 2" `T.isInfixOf` stdoutText executed)
    mismatched <- guest (Just "engineer") ["--workspace", workspace, "--invocation", "abc4", "--op", "read", "--limit-seconds", "60"] (Just (request 5 "write" "{\"path\":\"README\",\"content\":\"x\"}"))
    assertBool "a request for another operation than the one the host checked is refused" ("op-mismatch" `T.isInfixOf` stdoutText mismatched)
    content <- BS.readFile (workspace <> "/README")
    assertEqual "the workspace is unchanged" "the basis\n" content

{- | R2-B4: the basis has a link @tests@ to a directory outside the
workspace, and the Contract a protected test @tests/a.sh@. Restored as one
tree, the test would be written through the link. The restore is refused
before it touches anything (the workspace keeps what it had), and the
sentinel the link names is unchanged.
-}
restoreNeverThroughLinks :: Assertion
restoreNeverThroughLinks =
  withWorkspace $ \workspace -> settled $ withSentinel workspace $ \outside -> do
    before <- guest Nothing ["--restore", "--protect", "--workspace", workspace] (Just (fileFrame "README" "earlier\n"))
    assertBool "a first restore" (exitedWith 0 before)
    let
      refusedFor description frames expected = do
        refused <- guest Nothing ["--restore", "--protect", "--workspace", workspace] (Just frames)
        assertBool (description <> ": refused, " <> show (resultOutcome refused)) (exitedWith 7 refused)
        let
          said = TE.decodeUtf8With lenientDecode (resultStderr refused)
        assertBool (description <> ": names " <> expected <> " in " <> T.unpack said) (T.pack expected `T.isInfixOf` said)
        assertEqual (description <> ": the workspace is untouched") "earlier\n" =<< BS.readFile (workspace <> "/README")
        sentinelUnchanged outside
    refusedFor "a protected test beneath a basis link" (linkFrame "tests" outside <> fileFrame "tests/a.sh" "exit 0\n" <> fileFrame "README" "x\n") "tests/a.sh"
    refusedFor "a relative link out of the workspace" (linkFrame "tests" "../work-outside" <> fileFrame "tests/sentinel" "overwritten\n") "tests/sentinel"
    refusedFor "a file beneath a file" (fileFrame "lib" "x\n" <> fileFrame "lib/a.py" "y\n") "lib/a.py"
    refusedFor "one path twice" (fileFrame "README" "1\n" <> fileFrame "README" "2\n") "README"
    refusedFor "a path in .git" (fileFrame "README" "x\n" <> fileFrame ".Git/hooks/post-commit" "touch /tmp/x\n") ".Git/hooks/post-commit"
    -- A link alone, and a file beside it, is one tree: restored as a link, nothing written through it.
    alone <- guest Nothing ["--restore", "--protect", "--workspace", workspace] (Just (linkFrame "tests" outside <> fileFrame "README" "x\n"))
    assertBool "a link with nothing beneath it is restored" (exitedWith 0 alone)
    sentinelUnchanged outside

{- | Between checks (R2-B4), the verifier's workspace keeps the candidate and
what the Contract declares a check builds for later ones; everything else an
earlier check left is removed, a link without following it.
-}
cleanBetweenChecks :: Assertion
cleanBetweenChecks =
  withWorkspace $ \workspace -> settled $ withSentinel workspace $ \outside -> do
    let
      frames = fileFrame "hello.txt" "packaged\n" <> fileFrame "tests/hello.sh" "test -f hello.txt\n"
      check command = as (Just "check") ["bash", "-c", "cd " <> workspace <> " && " <> command] Nothing
    restored <- guest Nothing ["--restore", "--protect", "--workspace", workspace] (Just frames)
    assertBool "restored" (exitedWith 0 restored)
    built <- check ("mkdir -p build/deep && echo out > build/deep/hello.out && echo 1 > stray.txt && echo log > tests/stray.log && ln -s " <> outside <> " escape && ln -s " <> outside <> "/sentinel tests/pointer")
    assertBool ("the check builds: " <> show (resultOutcome built)) (exitedWith 0 built)
    cleaned <- guest Nothing ["--clean", "--workspace", workspace, "--keep", "build/", "--keep", "app.bin"] Nothing
    assertBool ("cleaned: " <> show (resultOutcome cleaned)) (exitedWith 0 cleaned)
    assertEqual "what it removed" ["escape", "stray.txt", "tests/pointer", "tests/stray.log"] (L.sort (T.lines (stdoutText cleaned)))
    assertEqual "the declared output is kept" "out\n" =<< BS.readFile (workspace <> "/build/deep/hello.out")
    assertEqual "nothing else is left" ["build/"] . T.lines . stdoutText =<< guest Nothing ["--generated", "--workspace", workspace] Nothing
    intact <- guest Nothing ["--intact", "--workspace", workspace] Nothing
    assertBool "the candidate is intact" (exitedWith 0 intact)
    sentinelUnchanged outside
    refused <- guest Nothing ["--clean", "--workspace", workspace, "--keep", "../outside"] Nothing
    assertBool "a kept path that is not plain is refused" (exitedWith 64 refused)

{- | Between checks, nothing a check left outside the workspace reaches the
next: the check account's home is emptied entirely, its containers' storage
and configuration with it (here stand-ins: this machine has no Podman; the
real VM test runs Podman), as is a store the check configured elsewhere; its
files in the scratch directories, its containers' (a subordinate id's) too,
are removed; another account's are not.
-}
cleanOutsideWorkspace :: Assertion
cleanOutsideWorkspace =
  withWorkspace $ \workspace -> settled $ do
    let
      check command = as (Just "check") ["bash", "-c", command] Nothing
      storage = "/home/check/.local/share/containers/storage"
      elsewhere = "/var/tmp/lockstep-check-store"
    restored <- guest Nothing ["--restore", "--protect", "--workspace", workspace] (Just (fileFrame "README" "x\n"))
    assertBool "restored" (exitedWith 0 restored)
    left <-
      check
        ( "mkdir -p ~/.config/containers ~/.local/lib/python3.11/site-packages "
            <> storage
            <> " "
            <> elsewhere
            <> " && echo 'unqualified-search-registries = [\"evil.example\"]' > ~/.config/containers/registries.conf"
            <> " && printf '[storage]\\ndriver = \"vfs\"\\ngraphroot = \""
            <> elsewhere
            <> "\"\\n' > ~/.config/containers/storage.conf"
            <> " && echo 'import sys' > ~/.local/lib/python3.11/site-packages/sitecustomize.py"
            <> " && echo cached > "
            <> storage
            <> "/layer && echo cached > "
            <> elsewhere
            <> "/layer && echo left > /tmp/lockstep-check-left && mkdir /var/tmp/lockstep-check-dir"
            <> " && { [ ! -w /run/lock ] || echo lock > /run/lock/lockstep-check-lock; }"
        )
    assertBool ("the check leaves things behind: " <> T.unpack (TE.decodeUtf8With lenientDecode (resultStderr left))) (exitedWith 0 left)
    -- A file one of its containers' ids owns (as a container's root would leave it).
    contained <- as Nothing ["bash", "-c", "echo x > /tmp/lockstep-check-container && chown 165600 /tmp/lockstep-check-container"] Nothing
    assertBool "a container's file is left" (exitedWith 0 contained)
    others <- as (Just "engineer") ["bash", "-c", "echo mine > /tmp/lockstep-engineer-kept"] Nothing
    assertBool "the other account leaves a file" (exitedWith 0 others)
    cleaned <- guest Nothing ["--clean", "--workspace", workspace] Nothing
    assertBool ("cleaned: " <> T.unpack (TE.decodeUtf8With lenientDecode (resultStderr cleaned))) (exitedWith 0 cleaned)
    assertEqual "the home is empty: no containers' storage or configuration is kept" [] =<< listDirectory "/home/check"
    for_ ["/tmp/lockstep-check-left", "/var/tmp/lockstep-check-dir", elsewhere, "/run/lock/lockstep-check-lock", "/tmp/lockstep-check-container"] $ \path -> do
      here <- (||) <$> doesFileExist path <*> doesDirectoryExist path
      assertBool ("the check's scratch file is removed: " <> path) (not here)
    assertEqual "another account's scratch file is kept" "mine\n" =<< BS.readFile "/tmp/lockstep-engineer-kept"
    void (as Nothing ["rm", "-f", "/tmp/lockstep-engineer-kept"] Nothing)

{- | Processes as a role's rootless containers run them: as ids of the
account's subordinate range (@/etc/subuid@: engineer 100000-165535, check
165536-231071 here, as in the VMs), with no login id of the account.
-}
settleContainers :: Assertion
settleContainers =
  settled $ do
    let
      start uid command = spawnProcess "setpriv" (["--reuid=" <> show uid, "--regid=" <> show uid, "--clear-groups", "--"] <> command)
      sleeping = ["sleep", "300"]
      ended p = isJust <$> getProcessExitCode p
    engineerContainer <- start (100999 :: Int) sleeping
    checkContainer <- start (166535 :: Int) sleeping
    unrelated <- start (65534 :: Int) sleeping
    let
      everything = [engineerContainer, checkContainer, unrelated]
    ( do
        pids <- traverse getPid everything
        eventually "the processes to run" (and <$> traverse (maybe (pure False) (alive . fromIntegral)) pids)
        settledEngineer <- guest Nothing ["--settle", "engineer"] Nothing
        assertBool ("settling engineer succeeds: " <> T.unpack (TE.decodeUtf8With lenientDecode (resultStderr settledEngineer))) (exitedWith 0 settledEngineer)
        eventually "engineer's container process to be ended" (ended engineerContainer)
        assertEqual "check's container process is untouched" False =<< ended checkContainer
        assertEqual "another account's process is untouched" False =<< ended unrelated
        settledCheck <- guest Nothing ["--settle", "check"] Nothing
        assertBool "settling check succeeds" (exitedWith 0 settledCheck)
        eventually "check's container process to be ended" (ended checkContainer)
        assertEqual "another account's process is still untouched" False =<< ended unrelated
      )
      `finally` for_ everything terminateProcess
