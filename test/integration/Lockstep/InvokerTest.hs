{-# LANGUAGE OverloadedStrings #-}

{- | The provider container's invoker (@runtime/provider/invoker@) with real
processes (R2-B6): a cancelled or overdue invocation ends with its whole
process group, one cancelled before it was taken never starts, and one that
was running when the container stopped is recorded as lost, never started
again. The CLI is a harmless stand-in at the invoker's path (in this test's
own disposable container); nothing reaches a model provider.
-}
module Lockstep.InvokerTest
  ( tests
  ) where

import Control.Concurrent (forkIO, threadDelay)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Maybe (catMaybes)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist, listDirectory, makeAbsolute, removePathForcibly, renameFile)
import System.IO (FilePath)
import System.Posix.Files (setFileMode)
import Test.Tasty (TestTree, testGroup, withResource)
import Test.Tasty.HUnit (Assertion, assertBool, assertEqual, assertFailure, testCase)
import Text.Read (readMaybe)
import Text.Show (show)

import Lockstep.Effects.Process (Cancel, RunResult (..), cancelRun, newCancel, runDirect)
import Lockstep.Kernel.Runner (Limits (..), RunSpec (..), runnerEnvironment)

tests :: TestTree
tests =
  withResource startInvoker stopInvoker $ \_ ->
    testGroup
      "Provider invoker (real processes)"
      [ testCase "a cancelled invocation ends with every process of its group" cancelled
      , testCase "an invocation past its deadline ends with every process of its group" overdue
      , testCase "an invocation cancelled before it was taken never starts" neverLate
      , testCase "a process that left the CLI's group is ended before the receipt says the invocation settled" escaped
      , testCase "a receipt a stopped container left unsettled or unreadable is replaced: lost, settled, never started" unsettledReceipts
      , testCase "R5: a role with no tools (the Bard) is run with no tool server, not refused" toolless
      , testCase "R5: a Codex account's status, run as the status invocation's own process, reads that account's sign-in" codexStatus
      , testCase "R5 review B1, review 2: a run starts only when the CLI's successful status says it is signed in with exactly the method its account is authorized for" methodChecked
      ]

{- | A Codex status runs the invoker again as the invocation's process, with
the environment the CLIs get (no LOCKSTEP_PROVIDER): it must still give Codex
its own sign-in folder. Seen live: it did not, and a signed-in account was
said to be signed out. The stand-in @codex@ says it is logged in only when it
is pointed at @/auth@.
-}
codexStatus :: Assertion
codexStatus = do
  present <- doesFileExist codex
  when present $ assertFailure "this container has a real Codex at the invoker's path; the test will not replace it"
  BS.writeFile codex "#!/bin/sh\nif [ \"$CODEX_HOME\" = /auth ]; then echo 'Logged in using ChatGPT'; else echo 'Not logged in'; fi\n"
  setFileMode codex 0o755
  invoker <- makeAbsolute "runtime/provider/invoker"
  cancel <- newCancel
  result <-
    runDirect
      cancel
      RunSpec
        { runArgv = ["python3", T.pack invoker, "codex-status"]
        , runDirectory = "/"
        , runEnvironment = runnerEnvironment "/root"
        , runLimits = Limits {limitWallMillis = 60000, limitStdoutBytes = 65536, limitStderrBytes = 65536}
        }
  removePathForcibly codex
  said <- either (assertFailure . ("the status did not run: " <>) . T.unpack) (pure . TE.decodeUtf8 . resultStdout) result
  assertEqual "the account is said to be signed in, with ChatGPT" "{\"loggedIn\": true, \"authMethod\": \"chatgpt\", \"subscriptionType\": \"\"}\n" said

codex :: FilePath
codex =
  "/usr/local/bin/codex"

root :: FilePath
root =
  "/exchange/invocations"

cli :: FilePath
cli =
  "/usr/local/bin/claude"

-- | Where the stand-in CLI of the invocation @escaping@ writes the process number of what it left.
escapedRecord :: FilePath
escapedRecord =
  "/tmp/lockstep-invoker-escaped.pid"

{- | The stand-in CLI (a shell that starts a child in its group and waits on
another; for the invocation @escaping@, one that leaves a process in a session
of its own and exits at once), invocations left from a stopped container (one
running, one whose receipt is not settled, one whose receipt is unreadable),
and the invoker.
-}
startInvoker :: IO Cancel
startInvoker = do
  present <- doesFileExist cli
  when present $ assertFailure "this container has a real CLI at the invoker's path; the test will not replace it"
  BS.writeFile cli $
    "#!/bin/sh\n\
    \if [ \"$PWD\" = / ] && [ \"$1\" = auth ]; then\n\
    \  cat "
      <> TE.encodeUtf8 (T.pack signInRecord)
      <> "-$LOCKSTEP_INVOCATION 2>/dev/null || echo '{\"loggedIn\": false, \"authMethod\": \"none\"}'\n\
         \  exit \"$(cat "
      <> TE.encodeUtf8 (T.pack signInRecord)
      <> "-$LOCKSTEP_INVOCATION.code 2>/dev/null || echo 0)\"\n\
         \fi\n\
         \case \"$PWD\" in\n\
         \  */escaping) setsid sleep 302 > /dev/null 2>&1 < /dev/null & echo $! > "
      <> TE.encodeUtf8 (T.pack escapedRecord)
      <> "; exit 0 ;;\n\
         \  */toolless) printf '%s\\n' \"$@\" > "
      <> TE.encodeUtf8 (T.pack toollessRecord)
      <> "; exit 0 ;;\n\
         \  */signed-*) exit 0 ;;\n\
         \esac\n\
         \sleep 300 &\n\
         \sleep 301\n"
  setFileMode cli 0o755
  removePathForcibly root
  removePathForcibly escapedRecord
  for_ [("lost", Nothing), ("unsettled", Just "{\"outcome\": \"exited\", \"code\": 0}"), ("garbled", Just "{\"outcome\": ")] $ \(name, receipt) -> do
    createDirectoryIfMissing True (root <> "/" <> name)
    BS.writeFile (root <> "/" <> name <> "/request.json") (request 60)
    BS.writeFile (root <> "/" <> name <> "/claimed") ""
    for_ receipt (BS.writeFile (root <> "/" <> name <> "/exit.json"))
  invoker <- makeAbsolute "runtime/provider/invoker"
  cancel <- newCancel
  let
    spec =
      RunSpec
        { runArgv = ["python3", T.pack invoker]
        , runDirectory = "/"
        , runEnvironment = runnerEnvironment "/root"
        , runLimits = Limits {limitWallMillis = 600000, limitStdoutBytes = 1048576, limitStderrBytes = 1048576}
        }
  _ <- forkIO (void (runDirect cancel spec))
  pure cancel

stopInvoker :: Cancel -> IO ()
stopInvoker =
  cancelRun

request :: Int -> BS.ByteString
request seconds =
  TE.encodeUtf8 (T.pack ("{\"v\":1,\"kind\":\"status\",\"timeout_seconds\":" <> show seconds <> "}"))

-- | A new status invocation, its request written last (as the service writes it, by rename).
submit :: String -> Int -> [String] -> IO FilePath
submit name seconds before =
  submitRequest name before (request seconds)

submitRequest :: String -> [String] -> BS.ByteString -> IO FilePath
submitRequest name before body = do
  let
    directory = root <> "/" <> name
  createDirectoryIfMissing True directory
  for_ before $ \file -> BS.writeFile (directory <> "/" <> file) ""
  BS.writeFile (directory <> "/.request.tmp") body
  renameFile (directory <> "/.request.tmp") (directory <> "/request.json")
  pure directory

-- | Where the stand-in CLI of the invocation @toolless@ writes its arguments, one per line.
toollessRecord :: FilePath
toollessRecord =
  "/tmp/lockstep-invoker-toolless.args"

{- | What the stand-in CLI's own status says before a run (asked from the
invoker's directory, @/@, for the invocation it names): this file with the
invocation's name after it, or not logged in when there is none.
-}
signInRecord :: FilePath
signInRecord =
  "/tmp/lockstep-invoker-signin"

signedInWith :: String -> BS.ByteString -> IO ()
signedInWith name =
  BS.writeFile (signInRecord <> "-" <> name)

-- | The stand-in's status, for that invocation, prints this and exits with this code.
signedInExiting :: String -> BS.ByteString -> Int -> IO ()
signedInExiting name status code = do
  signedInWith name status
  BS.writeFile (signInRecord <> "-" <> name <> ".code") (TE.encodeUtf8 (T.pack (show code)))

-- | A run of the stand-in Claude Code, its account authorized as given (metered: with its bound).
runRequest :: String -> BS.ByteString
runRequest auth =
  "{\"v\":1,\"kind\":\"run\",\"provider\":\"claude-code\",\"timeout_seconds\":60,\"model\":\"opus\",\"tools\":[],\"schema\":{\"type\":\"object\"},\"system\":\"Answer.\""
    <> (if auth == "none" then "" else ",\"auth\":\"" <> TE.encodeUtf8 (T.pack auth) <> "\"")
    <> (if auth == "metered" then ",\"max_budget_usd\":\"0.400000\"" else "")
    <> "}"

exitOf :: FilePath -> IO T.Text
exitOf directory = do
  waitFor "the invocation to end" (doesFileExist (directory <> "/exit.json"))
  TE.decodeUtf8 <$> BS.readFile (directory <> "/exit.json")

startedPid :: FilePath -> IO Int
startedPid directory = do
  waitFor "the invocation to start" (doesFileExist (directory <> "/started.json"))
  text <- TE.decodeUtf8 <$> BS.readFile (directory <> "/started.json")
  maybe (assertFailure ("no pid in " <> T.unpack text)) pure (readMaybe (T.unpack (T.filter (`L.elem` ['0' .. '9']) text)))

-- | The processes whose group is the given one.
groupMembers :: Int -> IO [Int]
groupMembers group = do
  entries <- listDirectory "/proc"
  members <-
    traverse
      ( \e -> case readMaybe e :: Maybe Int of
          Nothing -> pure Nothing
          Just pid -> do
            here <- doesDirectoryExist ("/proc/" <> e)
            stat <- if here then Just <$> BS.readFile ("/proc/" <> e <> "/stat") else pure Nothing
            pure $ case fmap (T.words . snd . T.breakOnEnd ")" . TE.decodeUtf8) stat of
              Just (_ : _ : pgrp : _) | readMaybe (T.unpack pgrp) == Just group -> Just pid
              _ -> Nothing
      )
      entries
  pure (catMaybes members)

waitFor :: String -> IO Bool -> Assertion
waitFor description check =
  go (300 :: Int)
 where
  go remaining = do
    ok <- check
    case () of
      _
        | ok -> pure ()
        | remaining <= 0 -> assertFailure ("timed out waiting for: " <> description)
        | otherwise -> threadDelay 100000 >> go (remaining - 1)

-- Cases -------------------------------------------------------------------------------------

cancelled :: Assertion
cancelled = do
  directory <- submit "cancelled" 60 []
  pid <- startedPid directory
  waitFor "the stand-in and both of its children to run" ((>= 3) . L.length <$> groupMembers pid)
  BS.writeFile (directory <> "/cancel") ""
  outcome <- exitOf directory
  assertBool ("it is recorded cancelled: " <> T.unpack outcome) ("\"cancelled\"" `T.isInfixOf` outcome)
  assertEqual "no process of its group is left" [] =<< groupMembers pid
  lost <- exitOf (root <> "/lost")
  assertBool ("the invocation running when the container stopped is lost: " <> T.unpack lost) ("\"lost\"" `T.isInfixOf` lost)
  restarted <- doesFileExist (root <> "/lost/started.json")
  assertBool "and never started again" (not restarted)

overdue :: Assertion
overdue = do
  directory <- submit "overdue" 1 []
  pid <- startedPid directory
  outcome <- exitOf directory
  assertBool ("it is recorded timed out: " <> T.unpack outcome) ("\"timed-out\"" `T.isInfixOf` outcome)
  assertEqual "no process of its group is left" [] =<< groupMembers pid

neverLate :: Assertion
neverLate = do
  directory <- submit "late" 60 ["cancel"]
  outcome <- exitOf directory
  assertBool ("it is recorded cancelled: " <> T.unpack outcome) ("\"cancelled\"" `T.isInfixOf` outcome)
  started <- doesFileExist (directory <> "/started.json")
  assertBool "it never started" (not started)

-- | Whether the process runs (a zombie has ended).
running :: Int -> IO Bool
running pid = do
  here <- doesFileExist ("/proc/" <> show pid <> "/stat")
  stat <- if here then Just . TE.decodeUtf8 <$> BS.readFile ("/proc/" <> show pid <> "/stat") else pure Nothing
  pure $ case fmap (T.words . snd . T.breakOnEnd ")") stat of
    Just (state : _) -> state `L.notElem` ["Z", "X"]
    _ -> False

escaped :: Assertion
escaped = do
  directory <- submit "escaping" 60 []
  outcome <- exitOf directory
  assertBool ("it is recorded exited and settled: " <> T.unpack outcome) ("\"exited\"" `T.isInfixOf` outcome && "\"settled\": true" `T.isInfixOf` outcome)
  recorded <- TE.decodeUtf8 <$> BS.readFile escapedRecord
  pid <- maybe (assertFailure ("no process number: " <> T.unpack recorded)) pure (readMaybe (T.unpack (T.strip recorded)))
  assertBool "the process it left was ended before the receipt" . not =<< running pid

{- | A role with no tools (the Bard) is run, not refused, and its CLI is given
no tool server: nothing but the answer's shape. Seen live: the invoker refused
every tool-less request, so no briefing could be written on either provider.
-}
toolless :: Assertion
toolless = do
  removePathForcibly toollessRecord
  signedInWith "toolless" "{\"loggedIn\": true, \"authMethod\": \"claude.ai\"}"
  directory <- submitRequest "toolless" ["prompt.txt"] (runRequest "subscription")
  outcome <- exitOf directory
  assertBool ("it ran and exited: " <> T.unpack outcome) ("\"exited\"" `T.isInfixOf` outcome)
  arguments <- T.lines . TE.decodeUtf8 <$> BS.readFile toollessRecord
  assertBool ("no tool server is configured: " <> show arguments) ("--mcp-config" `L.notElem` arguments && "--allowedTools" `L.notElem` arguments)
  assertBool "and no other may load" ("--strict-mcp-config" `L.elem` arguments)
  assertBool "no built-in tool either" (["--tools", ""] `L.isInfixOf` arguments)
  mcp <- doesFileExist (directory <> "/mcp.json")
  assertBool "no tool server file is written" (not mcp)

{- | Before a run, the CLI's own status must say it is signed in with the
method the account is authorized for (R5 review B1): a subscription account
whose CLI is signed in to the Console, a CLI not signed in, or a status that
cannot be read is refused before anything starts, saying it is not logged in
(so the service holds the account for a person); a request whose payment does
not agree with its bound is refused; a metered account signed in to the
Console runs, bounded. R5 review 2: a metered account whose CLI reports an
unknown method, or an API key from the environment, is refused, as is a
status that failed, whatever it printed.
-}
methodChecked :: Assertion
methodChecked = do
  let
    refusedBefore name auth status says = do
      signedInWith name status
      directory <- submitRequest name ["prompt.txt"] (runRequest auth)
      outcome <- exitOf directory
      assertBool (name <> " is refused: " <> T.unpack outcome) ("\"refused\"" `T.isInfixOf` outcome && says `T.isInfixOf` outcome)
      started <- doesFileExist (directory <> "/started.json")
      assertBool (name <> " never started") (not started)
  refusedBefore "signed-console" "subscription" "{\"loggedIn\": true, \"authMethod\": \"console\"}" "signed in with console, not the account's subscription sign-in, so it is treated as not logged in"
  refusedBefore "signed-out" "subscription" "{\"loggedIn\": false, \"authMethod\": \"none\"}" "the CLI is not logged in"
  refusedBefore "signed-unreadable" "subscription" "it is not JSON" "could not be checked, so it is treated as not logged in"
  refusedBefore "signed-subscription-as-metered" "metered" "{\"loggedIn\": true, \"authMethod\": \"claude.ai\"}" "not the account's metered sign-in"
  refusedBefore "signed-unnamed" "none" "{\"loggedIn\": true, \"authMethod\": \"claude.ai\"}" "\"detail\": \"auth\""
  -- R5 review 2: metered is the Console's own sign-in alone; an unknown method, or a key from the environment, is not.
  refusedBefore "signed-unknown" "metered" "{\"loggedIn\": true, \"authMethod\": \"something-new\"}" "signed in with something-new, not the account's metered sign-in"
  refusedBefore "signed-env-key" "metered" "{\"loggedIn\": true, \"authMethod\": \"api_key\", \"apiKeySource\": \"ANTHROPIC_API_KEY\"}" "not the account's metered sign-in"
  -- A status that failed says nothing, however positive what it printed.
  signedInExiting "signed-failing" "{\"loggedIn\": true, \"authMethod\": \"claude.ai\"}" 1
  failing <- submitRequest "signed-failing" ["prompt.txt"] (runRequest "subscription")
  failed <- exitOf failing
  assertBool ("a failed status is refused: " <> T.unpack failed) ("\"refused\"" `T.isInfixOf` failed && "sign-in check failed, so it is treated as not logged in" `T.isInfixOf` failed)
  assertBool "and never started" . not =<< doesFileExist (failing <> "/started.json")
  signedInWith "signed-metered" "{\"loggedIn\": true, \"authMethod\": \"api_key\", \"apiKeySource\": \"/login managed key\"}"
  metered <- submitRequest "signed-metered" ["prompt.txt"] (runRequest "metered")
  outcome <- exitOf metered
  assertBool ("a metered account signed in to the Console runs: " <> T.unpack outcome) ("\"exited\"" `T.isInfixOf` outcome)

unsettledReceipts :: Assertion
unsettledReceipts =
  for_ ["unsettled", "garbled"] $ \name -> do
    let
      directory = root <> "/" <> name
    waitFor "the receipt to be replaced" (("\"lost\"" `T.isInfixOf`) . TE.decodeUtf8 <$> BS.readFile (directory <> "/exit.json"))
    outcome <- TE.decodeUtf8 <$> BS.readFile (directory <> "/exit.json")
    assertBool ("a receipt that was no proof is replaced: " <> T.unpack outcome) ("\"settled\": true" `T.isInfixOf` outcome)
    restarted <- doesFileExist (directory <> "/started.json")
    assertBool "and it never started again" (not restarted)
