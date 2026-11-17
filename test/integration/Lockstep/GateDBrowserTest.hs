{-# LANGUAGE OverloadedStrings #-}

{- | Gate D (P6.11) D-10 in a real browser (Phase 6 Update 3 §3.1): headless
Chromium through the frozen @test/browser/app_driver.py@, the real
@lockstep serve@ on the PostgreSQL the engine wrote, states made by the actual
scheduler and engine with scripted roles (no constructed HTML).

The plan: f1 → f2 → f4 (technical, phase P1); f3 in P2 behind a human gate on
f1; f5 independent and of low priority. f1 and f2 are technically accepted; f4
(no scripts) halts for the person and holds the writer; then the owner rejects
f2, so f4 stops counting. The operator opens the approved plan, sees the
dependency-linked units and where each stands (handed over, waiting for the
writer, waiting for a Done, stopped), sees technical acceptance is not Done,
inspects the gated phase, opens the evidence of a fix, sees the rejected
ancestor and its affected descendant, and signs in again after the sign-in
ended without losing the plan page.
-}
module Lockstep.GateDBrowserTest
  ( tests
  ) where

import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Flipstone.Prelude
import System.Directory (createDirectory)
import System.Exit (ExitCode (ExitSuccess))
import System.IO.Temp (withSystemTempDirectory)
import System.Process qualified as Process
import System.Timeout (timeout)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Application.Conversation (Channel (..), Sender (..))
import Lockstep.Application.Engine (TransactionView (..), decideCompletion)
import Lockstep.Application.EngineWorker (engineOnceWith)
import Lockstep.Application.Projects (ProjectView (..))
import Lockstep.Application.Tasks (TaskView (..))
import Lockstep.Kernel.Plan (EdgeKind (..), PlanEdge (..), PlanMode (..), PlanUnit (..))
import Lockstep.Kernel.Task (Priority (..))
import Lockstep.Support.Postgres (AdminSettings (..), databaseConfigFor, requireAdmin, withFreshDatabase, withRuntime, writeConfigFile)
import Lockstep.Support.Process (freePort, runLockstep, withService)
import Lockstep.Support.Scheduling (Scenario (..), accepted, acceptedCount, approveIn, count, engineFor, fixOfTask, folders, k, passesUntil, planOf, projectWith, ready, taskOfUnit, valueFiles, valueScripts, valueUnit)

tests :: TestTree
tests =
  testGroup
    "Gate D the operator's pages in a real browser (Chromium, lockstep serve, real PostgreSQL, Git, processes; scripted roles)"
    [ testCase "plan, progress, decisions and a fix's evidence show the graph, active/eligible/blocked/verified work, the human gate, technical acceptance not Done, a rejected ancestor and its descendant; a new sign-in returns to the plan (D-10)" journeyCase
    ]

prefix :: T.Text
prefix =
  "test-gate-d-browser-"

inPhase :: Int -> T.Text -> PlanUnit
inPhase n phase =
  (valueUnit n) {unitPhase = phase, unitSubphase = phase <> ".1"}

journeyCase :: Assertion
journeyCase = do
  admin <- requireAdmin
  withFreshDatabase admin $ \db ->
    withSystemTempDirectory "lockstep-gate-d-browser" $ \dir -> do
      path <- writeConfigFile dir admin db (adminPassword admin)
      let
        cli = [("LOCKSTEP_CONFIG", path)]
      (code, _, err) <- runLockstep cli ["db", "migrate"]
      assertBool ("db migrate failed: " <> err) (code == ExitSuccess)
      createDirectory (dir <> "/projects")
      createDirectory (dir <> "/work")
      config <- databaseConfigFor admin db
      withRuntime config $ \runtime -> do
        let
          sc = Scenario admin db runtime dir
        (view, _) <- projectWith sc prefix "browser" (valueFiles 5) True
        let
          units = [inPhase 1 "P1", inPhase 2 "P1", inPhase 3 "P2", inPhase 4 "P1", (inPhase 5 "P1") {unitPriority = Low}]
          edges = [PlanEdge (k "f2") (k "f1") Technical, PlanEdge (k "f3") (k "f1") HumanAcceptance, PlanEdge (k "f4") (k "f2") Technical]
        r <- approveIn sc prefix view "browser" (planOf "Values" Brownfield units edges)
        -- f4 has no scripts: it halts for the person and keeps the writer.
        engine <- engineFor sc (fmap valueScripts [1, 2, 3, 5])
        passesUntil sc engine 160 ((\a h -> a == 2 && h == 1) <$> acceptedCount sc <*> count sc "lockstep_transactions WHERE state = 'halted'")
        -- The owner rejects f2: f4, built on it, stops counting.
        t2 <- taskOfUnit sc view r "f2"
        f2 <- fixOfTask sc (taskId t2)
        void (accepted (ready (decideCompletion runtime (viewId f2) (SenderHuman ApplicationChannel) "not-done")))
        traverse_ (const (engineOnceWith runtime engine (folders sc))) [1 :: Int, 2]
        t4 <- taskOfUnit sc view r "f4"
        f4 <- fixOfTask sc (taskId t4)
        viewHalt f4 @?= Just "ancestor-rejected"
        count sc "lockstep_transactions WHERE state = 'done'" >>= (@?= 0)
        t1 <- taskOfUnit sc view r "f1"
        port <- freePort
        (observed, _) <-
          withService cli port (dir <> "/serve.log") $ do
            first <- signInToken cli port
            second <- signInToken cli port
            runDriver (journey ("http://127.0.0.1:" <> show port) first second (T.unpack (projectId view)) (T.unpack (taskId t1)))
        let
          value key = fromMaybe "<missing>" (L.lookup key observed)
          failures =
            [ key <> ": expected " <> show expected <> ", got " <> show (value key)
            | (key, expected) <-
                [ ("done", "ok")
                , ("home.found", "yes")
                , ("plan.found", "yes")
                , ("graph.found", "yes")
                , ("gateedge.found", "yes")
                , ("gateedgekind.found", "yes")
                , ("gatewait.found", "yes")
                , ("writerwait.found", "yes")
                , ("stopped.found", "yes")
                , ("handedover.found", "yes")
                , ("progress.found", "yes")
                , ("notdone.found", "yes")
                , ("decisions.found", "yes")
                , ("descendant.found", "yes")
                , ("evidence.found", "yes")
                , ("checks.found", "yes")
                , ("backtoplan.found", "yes")
                , ("ended.found", "yes")
                , ("back.found", "yes")
                ]
            , value key /= expected
            ]
          pages = [key <> ": " <> value key | key <- ["plantext.value", "progresstext.value", "decisionstext.value", "tasktext.value"]]
        assertBool ("the journey:\n" <> L.unlines failures <> "\nthe pages as the browser showed them:\n" <> L.unlines pages) (L.null failures)
        value "backpath.value" @?= value "planpath.value"
        -- Looking changed nothing: still nothing Done, the same hand-overs.
        count sc "lockstep_transactions WHERE state = 'done'" >>= (@?= 0)
        -- f1, f2, f4 handed over; f3 behind the gate and f5 behind the writer were not.
        count sc "lockstep_bug_admissions" >>= (@?= 3)

signInToken :: [(String, String)] -> Int -> IO String
signInToken env port = do
  (code, out, err) <- runLockstep env ["operator", "sign-in", "--port", show port]
  code @?= ExitSuccess
  case L.stripPrefix "=" (L.dropWhile (/= '=') (L.filter (/= '\n') out)) of
    Just t | L.length t == 43 -> pure t
    _ -> assertFailure ("unexpected sign-in output: " <> out <> err)

journey :: String -> String -> String -> String -> String -> String
journey app first second project task1 =
  "["
    <> L.intercalate
      ","
      [ open' "landing" (app <> "/app/sign-in#" <> first)
      , wait' "home" "What needs your attention"
      , open' "planpage" (app <> "/app/projects/" <> project <> "/plan")
      , wait' "plan" "What runs next"
      , eval' "plantext" "document.body.innerText"
      , eval' "planpath" "location.pathname"
      , -- The dependency-linked units and the gate into P2.
        wait' "graph" "needs Make f2 return 2 (needs it working)"
      , wait' "gateedge" "Make f3 return 3 (P2)"
      , wait' "gateedgekind" "needs Make f1 return 1 (needs your Done on it)"
      , -- Blocked behind the gate, eligible but waiting for the writer, stopped, handed over (active).
        wait' "gatewait" "Make f3 return 3: Waiting for: Make f1 return 1."
      , wait' "writerwait" "Make f5 return 5: Waiting: Lockstep is working on"
      , wait' "stopped" "Make f2 return 2: Stopped:"
      , wait' "handedover" "Make f4 return 4: Handed over"
      , -- Technically verified, not Done.
        open' "progresspage" (app <> "/app/projects/" <> project <> "/progress")
      , wait' "progress" "Make f1 return 1"
      , eval' "progresstext" "document.body.innerText"
      , wait' "notdone" "Checked and committed, waiting for your Done"
      , -- The rejected ancestor's descendant waits for the person.
        open' "decisionspage" (app <> "/app/decisions")
      , wait' "decisions" "Make f4 return 4"
      , eval' "decisionstext" "document.body.innerText"
      , wait' "descendant" "ancestor-rejected"
      , -- The evidence of a fix: its task page.
        open' "taskpage" (app <> "/app/tasks/" <> task1)
      , wait' "evidence" "Make f1 return 1"
      , eval' "tasktext" "document.body.innerText"
      , wait' "checks" "Checks this work runs under"
      , -- Back on the plan, the sign-in ends; a new one returns to the plan.
        open' "planagain" (app <> "/app/projects/" <> project <> "/plan")
      , wait' "backtoplan" "What runs next"
      , eval' "spoil" "(function(){localStorage.setItem('lockstep.app.session','A'.repeat(43));return true;})()"
      , eval' "reload" "(function(){location.reload();return true;})()"
      , wait' "ended" "Your sign-in has ended."
      , open' "again" (app <> "/app/sign-in#" <> second)
      , wait' "back" "What runs next"
      , eval' "backpath" "location.pathname"
      ]
    <> "]"

step :: [(String, String)] -> String
step fields =
  "{" <> L.intercalate "," [str k' <> ":" <> v | (k', v) <- fields] <> "}"

open' :: String -> String -> String
open' label url =
  step [("op", str "open"), ("label", str label), ("url", str url)]

wait' :: String -> String -> String
wait' label text =
  step [("op", str "wait_text"), ("label", str label), ("text", str text), ("timeout", "30")]

eval' :: String -> String -> String
eval' label expression =
  step [("op", str "eval"), ("label", str label), ("expression", str expression)]

runDriver :: String -> IO [(String, String)]
runDriver input = do
  result <-
    timeout 400000000 $
      Process.readCreateProcessWithExitCode (Process.proc "python3" ["test/browser/app_driver.py"]) input
  case result of
    Nothing -> assertFailure "the browser driver did not finish within 400 s"
    Just (_, out, err) -> do
      let
        pairs =
          [ (k', L.drop 1 v)
          | line <- L.lines out
          , let
              (k', v) = L.break (== '\t') line
          ]
      case L.lookup "error" pairs of
        Just message -> assertFailure ("browser driver error: " <> message <> "\n" <> err)
        Nothing -> pure pairs

str :: String -> String
str s =
  "\"" <> L.concatMap escape s <> "\""
 where
  escape c =
    case c of
      '"' -> "\\\""
      '\\' -> "\\\\"
      '\n' -> "\\n"
      _ -> [c]
