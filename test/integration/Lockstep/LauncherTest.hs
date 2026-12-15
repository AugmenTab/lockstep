{- | The launcher owns the installation one command at a time (R1-B3, B6):
with Docker made slow, commands that overlap wait for each other instead of
interleaving their Docker operations, a stop waits for a folder change in
progress, and at most one folder watcher runs. The real launcher and service;
only Docker is stood in for.
-}
module Lockstep.LauncherTest
  ( tests
  ) where

import Control.Concurrent (threadDelay)
import Data.ByteString qualified as BS
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import System.Directory (createDirectoryIfMissing, makeAbsolute)
import System.Exit (ExitCode (..))
import System.IO (IOMode (WriteMode), withFile)
import System.IO.Temp (withTempDirectory)
import System.Process (CreateProcess (..), StdStream (..), terminateProcess, waitForProcess, withCreateProcess)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertEqual, assertFailure, testCase, (@?=))
import Text.Show (show)
import UnliftIO qualified

import Lockstep.Support.Project (createProject)
import Lockstep.Support.Service
  ( Service (..)
  , appRunning
  , appStops
  , dockerCalls
  , dockerRuns
  , eventually
  , launcherProcess
  , openSession
  , runLauncher
  , runLauncherWith
  , slowDocker
  , stubVolume
  , watcherRuns
  , withService
  )

tests :: TestTree
tests =
  testGroup
    "The launcher owns the installation one command at a time"
    [ testCase "overlapping folders and open commands never interleave Docker operations" overlappingCommands
    , testCase "stop waits for a folder change in progress, and the service ends stopped" stopWaits
    , testCase "a second watcher leaves at once; the watcher ends when the service is stopped" oneWatcher
    , testCase "R5 review B1: each account's sign-in volume is bound to its installation and account; any other binding is refused; the main account keeps R2's; another installation's main has its own" boundVolumes
    ]

{- | The service asks for runtimes by name, provider and account identity;
the launcher (one look, @tick@) gives each a credentials volume made for that
installation and account, and refuses, never mounts, an existing one bound to
another account or installation, or made unbound. Two installations with the
same short name, or two accounts of the same provider, never share one. The
main account's sign-in volume of R2 to R4 (made unbound) stays the usual
installation's main account's, unchanged, and only Claude Code's, when that
installation had signed in before R5; another installation's main account,
with that volume present, has its own (R5 review 2).
-}
boundVolumes :: Assertion
boundVolumes =
  withService $ \service -> do
    let
      one = "0b0e5c1a-1111-4a1a-9a1a-000000000001"
      two = "0b0e5c1a-2222-4a1a-9a1a-000000000002"
      three = "0b0e5c1a-3333-4a1a-9a1a-000000000003"
      four = "0b0e5c1a-4444-4a1a-9a1a-000000000004"
      five = "0b0e5c1a-5555-4a1a-9a1a-000000000005"
      ask request runtimes =
        BS.writeFile
          (serviceState service <> "/providers.desired")
          (TE.encodeUtf8 (T.pack (L.unlines (("request\t" <> request) : ["runtime\t" <> name <> "\t" <> provider <> "\t" <> account | (name, provider, account) <- runtimes]))))
      statusSays = do
        text <- TE.decodeUtf8 <$> BS.readFile (serviceState service <> "/providers.status")
        pure [T.takeWhile (/= '\t') l <> T.pack " " <> T.takeWhile (/= '\t') (T.drop 1 (T.dropWhile (/= '\t') l)) | l <- L.drop 1 (T.lines text)]
      mounted volume = L.any (T.pack ("--volume " <> volume <> ":/auth") `T.isInfixOf`) <$> dockerRuns service
      tick extra = succeeded =<< runLauncherWith service extra ["tick"]
    -- One look as the watcher takes it, which made the logs' directory first.
    createDirectoryIfMissing True (serviceRoot service <> "/data/logs")
    stubVolume service "lockstep-provider-auth-main" []
    -- This is the usual installation, and it had signed in before R5 (R2's record of its sign-in).
    BS.writeFile (serviceState service <> "/provider-signin") (TE.encodeUtf8 (T.pack "signin-r2"))
    ask "1" [("main", "claude-code", one), ("codex1", "codex", two), ("claude2", "claude-code", three)]
    tick []
    first <- statusSays
    seen <- dockerCalls service
    assertBool ("each runtime started: " <> show first <> " after " <> show seen) (first == fmap T.pack ["ok main", "ok codex1", "ok claude2"])
    assertBool "the main account keeps R2's sign-in" =<< mounted "lockstep-provider-auth-main"
    assertEqual "and that is decided once" (T.pack "legacy\n") . TE.decodeUtf8 =<< BS.readFile (serviceState service <> "/main-sign-in")
    assertBool "a new account's volume is its installation's, by its name" =<< mounted "lockstep-reset-auth-codex1"
    assertBool "another account of the same provider has its own" =<< mounted "lockstep-reset-auth-claude2"
    calls <- dockerCalls service
    assertBool
      ("the new volume is bound to its installation, account and provider: " <> show calls)
      (T.pack ("begin volume create --label lockstep.instance=reset --label lockstep.account=" <> two <> " --label lockstep.provider=codex lockstep-reset-auth-codex1") `L.elem` calls)
    -- Another installation (its own instance and data, inside the checkout as the launcher requires), the same short name, another account: its own volume.
    withTempDirectory "." "lockstep-other-installation" $ \relative -> do
      other <- makeAbsolute relative
      createDirectoryIfMissing True (other <> "/state")
      createDirectoryIfMissing True (other <> "/logs")
      -- It too has a record of a sign-in, and asks for its own main account, with R2's volume present.
      BS.writeFile (other <> "/state/provider-status") (TE.encodeUtf8 (T.pack "status-r2"))
      BS.writeFile (other <> "/state/providers.desired") (TE.encodeUtf8 (T.pack ("request\t2\nruntime\tcodex1\tcodex\t" <> four <> "\nruntime\tmain\tclaude-code\t" <> five <> "\n")))
      tick [("LOCKSTEP_INSTANCE", "other"), ("LOCKSTEP_DATA", other)]
      said <- TE.decodeUtf8 <$> BS.readFile (other <> "/state/providers.status")
      assertBool ("the other installation's runtimes started: " <> T.unpack said) (T.pack "ok\tcodex1" `T.isInfixOf` said && T.pack "ok\tmain" `T.isInfixOf` said)
      assertEqual "its main account never takes R2's sign-in" (T.pack "own\n") . TE.decodeUtf8 =<< BS.readFile (other <> "/state/main-sign-in")
    assertBool "another installation's account of the same name has a volume of its own" =<< mounted "lockstep-other-auth-codex1"
    assertBool "another installation's main account has a volume of its own" =<< mounted "lockstep-other-auth-main"
    calls' <- dockerCalls service
    assertBool
      "bound to that installation and account"
      (T.pack ("begin volume create --label lockstep.instance=other --label lockstep.account=" <> five <> " --label lockstep.provider=claude-code lockstep-other-auth-main") `L.elem` calls')
    legacyRuns <- L.filter (T.pack "--volume lockstep-provider-auth-main:/auth" `T.isInfixOf`) <$> dockerRuns service
    assertBool ("R2's sign-in is mounted only for the usual installation's main account: " <> show legacyRuns) (not (L.any (T.pack "lockstep-other" `T.isInfixOf`) legacyRuns))
    -- This installation's codex1 asked for under another account: its volume is not that account's.
    before <- L.length <$> dockerRuns service
    stubVolume service "lockstep-reset-auth-loose" []
    ask "3" [("codex1", "codex", three), ("loose", "claude-code", one), ("main", "codex", one)]
    tick []
    statusSays >>= (@?= [T.pack "error codex1", T.pack "error loose", T.pack "error main"])
    runs <- L.drop before <$> dockerRuns service
    assertBool ("nothing was started over a volume bound otherwise: " <> show runs) (not (L.any (T.pack ":/auth" `T.isInfixOf`) runs))

{- | The Docker operations, without @docker info@ (checked before the
installation is owned), as (begin or end, arguments).
-}
ownedCalls :: Service -> IO [(T.Text, T.Text)]
ownedCalls service = do
  calls <- dockerCalls service
  pure
    [ (phase, arguments)
    | call <- calls
    , let
        (phase, rest) = T.breakOn (T.pack " ") call
        arguments = T.drop 1 rest
    , not (T.pack "info" `T.isPrefixOf` arguments)
    ]

-- | Each operation ends before the next begins.
inTurn :: [(T.Text, T.Text)] -> Bool
inTurn calls =
  case calls of
    [] -> True
    (begin, a) : (end, b) : rest -> begin == T.pack "begin" && end == T.pack "end" && a == b && inTurn rest
    _ -> False

succeeded :: (ExitCode, T.Text) -> Assertion
succeeded (code, out) =
  case code of
    ExitSuccess -> pure ()
    ExitFailure n -> assertFailure ("the launcher failed (" <> show n <> "): " <> T.unpack out)

overlappingCommands :: Assertion
overlappingCommands =
  withService $ \service -> do
    cookie <- openSession service
    _ <- createProject service cookie [("name", "Busy"), ("kind", "new"), ("repository", "create")]
    slowDocker service 1
    results <- UnliftIO.pooledMapConcurrently (runLauncher service) [["folders"], ["open"], ["folders"]]
    traverse_ succeeded results
    calls <- ownedCalls service
    assertBool ("interleaved: " <> show calls) (inTurn calls)
    -- The service was started once with the new folder; the other commands found nothing new to do.
    -- (Open also starts the provider's container, which is not the service.)
    let
      serviceRun arguments = T.pack "run " `T.isPrefixOf` arguments && T.pack "--name lockstep-reset-app" `T.isInfixOf` arguments
    L.length (L.filter (\(phase, arguments) -> phase == T.pack "begin" && serviceRun arguments) calls) @?= 1
    slowDocker service 0
    -- The open command started the watcher; stopping ends it.
    succeeded =<< runLauncher service ["stop"]
    eventually "the watcher to end" (not <$> watcherRuns service)

stopWaits :: Assertion
stopWaits =
  withService $ \service -> do
    cookie <- openSession service
    _ <- createProject service cookie [("name", "Stopping"), ("kind", "new"), ("repository", "create")]
    slowDocker service 1
    results <-
      UnliftIO.concurrently
        (runLauncher service ["folders"])
        -- After the folder change has checked Docker (1 s) and owns the installation.
        (threadDelay 1500000 >> runLauncher service ["stop"])
    succeeded (fst results)
    succeeded (snd results)
    calls <- ownedCalls service
    assertBool ("interleaved: " <> show calls) (inTurn calls)
    let
      appCalls = L.filter (\(phase, arguments) -> phase == T.pack "begin" && (T.pack "run " `T.isPrefixOf` arguments || T.pack "rm -f lockstep-reset-app" `T.isPrefixOf` arguments)) calls
    -- The folder change started the service; the stop removed it afterwards.
    fmap (T.takeWhile (/= ' ') . snd) (L.drop (L.length appCalls - 2) appCalls) @?= [T.pack "run", T.pack "rm"]
    appRunning service >>= (@?= False)

oneWatcher :: Assertion
oneWatcher =
  withService $ \service -> do
    first <- launcherProcess service ["watch"]
    withFile "/dev/null" WriteMode $ \devNull ->
      withCreateProcess first {std_out = UseHandle devNull, std_err = UseHandle devNull} $ \_ _ _ watcher -> do
        eventually "the first watcher to start" (watcherRuns service)
        second <- UnliftIO.timeout 10000000 (runLauncher service ["watch"])
        case second of
          Just result -> succeeded result
          Nothing -> terminateProcess watcher >> assertFailure "a second watcher did not leave"
        stillRuns <- watcherRuns service
        assertBool "the first watcher still runs" stillRuns
        appStops service
        ended <- UnliftIO.timeout 15000000 (waitForProcess watcher)
        case ended of
          Just ExitSuccess -> pure ()
          Just (ExitFailure n) -> assertFailure ("the watcher failed: " <> show n)
          Nothing -> terminateProcess watcher >> assertFailure "the watcher did not end when the service stopped"
