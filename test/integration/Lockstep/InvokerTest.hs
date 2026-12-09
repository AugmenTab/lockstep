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

import Lockstep.Effects.Process (Cancel, cancelRun, newCancel, runDirect)
import Lockstep.Kernel.Runner (Limits (..), RunSpec (..), runnerEnvironment)

tests :: TestTree
tests =
  withResource startInvoker stopInvoker $ \_ ->
    testGroup
      "Provider invoker (real processes)"
      [ testCase "a cancelled invocation ends with every process of its group" cancelled
      , testCase "an invocation past its deadline ends with every process of its group" overdue
      , testCase "an invocation cancelled before it was taken never starts" neverLate
      ]

root :: FilePath
root =
  "/exchange/invocations"

cli :: FilePath
cli =
  "/usr/local/bin/claude"

{- | The stand-in CLI (a shell that starts a child in its group and waits on
another), a lost invocation left from a stopped container, and the invoker.
-}
startInvoker :: IO Cancel
startInvoker = do
  present <- doesFileExist cli
  when present $ assertFailure "this container has a real CLI at the invoker's path; the test will not replace it"
  BS.writeFile cli "#!/bin/sh\nsleep 300 &\nsleep 301\n"
  setFileMode cli 0o755
  removePathForcibly root
  createDirectoryIfMissing True (root <> "/lost")
  BS.writeFile (root <> "/lost/request.json") (request 60)
  BS.writeFile (root <> "/lost/claimed") ""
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

-- | A new invocation, its request written last (as the service writes it, by rename).
submit :: String -> Int -> [String] -> IO FilePath
submit name seconds before = do
  let
    directory = root <> "/" <> name
  createDirectoryIfMissing True directory
  for_ before $ \file -> BS.writeFile (directory <> "/" <> file) ""
  BS.writeFile (directory <> "/.request.tmp") (request seconds)
  renameFile (directory <> "/.request.tmp") (directory <> "/request.json")
  pure directory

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
