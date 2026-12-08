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
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import System.Exit (ExitCode (..))
import System.IO (IOMode (WriteMode), withFile)
import System.Process (CreateProcess (..), StdStream (..), terminateProcess, waitForProcess, withCreateProcess)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)
import UnliftIO qualified

import Lockstep.Support.Project (createProject)
import Lockstep.Support.Service
  ( Service (..)
  , appRunning
  , appStops
  , dockerCalls
  , eventually
  , launcherProcess
  , openSession
  , runLauncher
  , slowDocker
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
    ]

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
