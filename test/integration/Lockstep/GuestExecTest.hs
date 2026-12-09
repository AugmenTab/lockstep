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
import Data.Maybe (catMaybes)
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
    assertEqual "an output is fetched" "packaged\n" (stdoutText fetched)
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
