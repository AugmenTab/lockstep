{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 3 §3.2 (Gate D, model-free): recovery across the
scheduling and execution sub-phases, through the actual scheduler, engine,
Git and PostgreSQL with scripted roles. A restart between a predecessor's
technical acceptance and its successor's hand-over hands the successor over
exactly once on the predecessor's commit; replaying the scheduler after the
successor was claimed hands nothing over again; two schedulers racing on one
repository hand over once; an ancestor rejected after downstream work started
stops that work counting and leaves nothing to run on it; a gated successor
waits for the person while ungated work goes on; a predecessor whose commit
Lockstep never recorded refuses its dependent (never the checkout instead)
until it is redone, and the dependent then builds on the redone commit.
-}
module Lockstep.GateDRecoveryTest
  ( tests
  ) where

import Control.Concurrent (forkIO)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Exception (SomeException, try)
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import System.IO (FilePath, writeFile)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Application.Command (IdempotencyKey)
import Lockstep.Application.Conversation (Channel (..), Sender (..))
import Lockstep.Application.Database (NotReadyReason)
import Lockstep.Application.Dispatch (DispatchReport (..), DispatchView (..), dispatchOnce, dispatchView)
import Lockstep.Application.Engine (TransactionView (..), decideCompletion)
import Lockstep.Application.EngineWorker (engineOnceWith)
import Lockstep.Application.Execution (admitBug)
import Lockstep.Application.Projects (ProjectView (..))
import Lockstep.Application.Tasks (TaskView (..))
import Lockstep.Kernel.Plan (EdgeKind (..), PlanEdge (..), PlanMode (..), PlanUnit (..))
import Lockstep.Support.Postgres (adminExecute, databaseConfigFor, withRuntime)
import Lockstep.Support.Scheduling (Scenario (..), accepted, acceptedCount, approveIn, count, engineFor, fixOfTask, folders, gitIn, headOf, idemWith, k, passesUntil, planOf, projectWith, ready, tasksOf, valueFiles, valueScripts, valueTitle, valueUnit, withScenario)

tests :: TestTree
tests =
  testGroup
    "Gate D recovery across scheduling and execution (real Git, processes, PostgreSQL; scripted roles)"
    [ testCase "a restart between a predecessor's technical acceptance and its successor's hand-over hands the successor over once, on the predecessor's commit; replays after the claim hand nothing over (U3 §3.2)" restartBetween
    , testCase "two schedulers racing on one repository after a technical acceptance hand the successor over once (U3 §3.2)" contendersAfterAcceptance
    , testCase "an ancestor rejected while its descendant is under way: the descendant halts, is never accepted, and nothing is handed over on it (U3 §3.2)" rejectionAfterStart
    , testCase "a successor behind a human gate waits for the person after its predecessor's acceptance while ungated work goes on; the person's Done releases it (U3 §3.2)" gateWithIndependentWork
    , testCase "a predecessor whose accepted commit Lockstep never recorded refuses its dependent (prerequisite-basis-unrecorded), never the checkout; once redone, the dependent builds on the redone commit (U3 §2.4, §3.2)" unrecordedBasisRecovers
    ]

-- Fixtures ---------------------------------------------------------------------------------------

prefix :: T.Text
prefix =
  "test-gate-d-recovery-"

idem :: T.Text -> IO IdempotencyKey
idem =
  idemWith prefix

project :: Scenario -> T.Text -> IO (ProjectView, FilePath)
project sc name =
  projectWith sc prefix name (valueFiles 3) True

chain :: Scenario -> ProjectView -> T.Text -> IO ()
chain sc view name =
  void (approveIn sc prefix view name (planOf "Values" Brownfield [valueUnit 1, valueUnit 2] [PlanEdge (k "f2") (k "f1") Technical]))

fixBy :: Scenario -> ProjectView -> Int -> IO TransactionView
fixBy sc view n = do
  t <- taskBy sc view n
  fixOfTask sc (taskId t)

taskBy :: Scenario -> ProjectView -> Int -> IO TaskView
taskBy sc view n = do
  ts <- tasksOf sc view
  maybe (assertFailure ("no task " <> T.unpack (valueTitle n))) pure (L.find ((== valueTitle n) . taskTitle) ts)

acceptedCommitOf :: FilePath -> TransactionView -> IO String
acceptedCommitOf folder v =
  maybe (assertFailure "the fix has no branch") (headOf folder . T.unpack) (viewBranch v)

basisOf :: TransactionView -> IO String
basisOf v =
  maybe (assertFailure "the fix has no basis") (pure . T.unpack) (viewBasis v)

admissions :: Scenario -> IO Int
admissions sc =
  count sc "lockstep_bug_admissions"

-- Cases ------------------------------------------------------------------------------------------

restartBetween :: Assertion
restartBetween =
  withScenario $ \sc -> do
    (view, folder) <- project sc "restart"
    chain sc view "restart"
    engine <- engineFor sc (fmap valueScripts [1, 2])
    -- The pass that accepts f1 ends before the scheduler's next pass: f2 is not handed over yet.
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    admissions sc >>= (@?= 1)
    -- The Supervisor restarts here (a fresh runtime on the same database).
    config <- databaseConfigFor (scAdmin sc) (scDb sc)
    withRuntime config $ \runtime -> do
      reports <- ready (dispatchOnce runtime (folders sc))
      fmap reportUnit reports @?= ["f2"]
      -- Replays after the claim: nothing more is handed over.
      ready (dispatchOnce runtime (folders sc)) >>= (@?= []) . fmap reportUnit
      traverse_ (const (engineOnceWith runtime engine (folders sc))) [1 :: Int, 2]
    admissions sc >>= (@?= 2)
    passesUntil sc engine 60 ((== 2) <$> acceptedCount sc)
    f1 <- fixBy sc view 1
    f2 <- fixBy sc view 2
    predecessor <- acceptedCommitOf folder f1
    basisOf f2 >>= (@?= predecessor)
    -- A second restart and replay: still two hand-overs, one basis record each.
    withRuntime config $ \runtime -> traverse_ (const (engineOnceWith runtime engine (folders sc))) [1 :: Int, 2]
    admissions sc >>= (@?= 2)
    count sc "lockstep_transaction_records WHERE kind = 'basis'" >>= (@?= 2)

contendersAfterAcceptance :: Assertion
contendersAfterAcceptance =
  withScenario $ \sc -> do
    (view, _) <- project sc "contenders"
    chain sc view "contenders"
    engine <- engineFor sc (fmap valueScripts [1, 2])
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    admissions sc >>= (@?= 1)
    config <- databaseConfigFor (scAdmin sc) (scDb sc)
    a <- newEmptyMVar
    b <- newEmptyMVar
    let
      contender box = void (forkIO (withRuntime config (\runtime -> try (dispatchOnce runtime (folders sc))) >>= putMVar box))
    contender a
    contender b
    ra <- takeMVar a
    rb <- takeMVar b
    let
      handedOver r =
        case r :: Either SomeException (Either NotReadyReason [DispatchReport]) of
          Left e -> assertFailure ("a contender failed: " <> show e)
          Right (Left reason) -> assertFailure ("a contender could not read the database: " <> show reason)
          Right (Right reports) -> pure [u | DispatchReport _ u (Right _) <- reports]
    ha <- handedOver ra
    hb <- handedOver rb
    (ha <> hb) @?= ["f2"]
    admissions sc >>= (@?= 2)
    v <- accepted (ready (dispatchView (scRuntime sc) (projectId view)))
    dispatchViewNext v @?= Nothing

rejectionAfterStart :: Assertion
rejectionAfterStart =
  withScenario $ \sc -> do
    (view, _) <- project sc "late-rejection"
    void (approveIn sc prefix view "late-rejection" (planOf "Values" Brownfield [valueUnit 1, valueUnit 2, valueUnit 3] [PlanEdge (k "f2") (k "f1") Technical, PlanEdge (k "f3") (k "f2") Technical]))
    -- f2 has no scripts: it starts on f1's commit and halts at its discovery, under way.
    engine <- engineFor sc [valueScripts 1, valueScripts 3]
    passesUntil sc engine 80 ((== 1) <$> count sc "lockstep_transactions WHERE state = 'halted'")
    f1 <- fixBy sc view 1
    void (accepted (ready (decideCompletion (scRuntime sc) (viewId f1) (SenderHuman ApplicationChannel) "not-done")))
    traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 :: Int, 2, 3]
    f2 <- fixBy sc view 2
    (viewState f2, viewHalt f2) @?= ("halted", Just "ancestor-rejected")
    acceptedCount sc >>= (@?= 0)
    -- Nothing is handed over on the stopped-counting work.
    admissions sc >>= (@?= 2)
    v <- accepted (ready (dispatchView (scRuntime sc) (projectId view)))
    L.lookup "f3" (dispatchViewWaiting v) @?= Just "waiting-for"

gateWithIndependentWork :: Assertion
gateWithIndependentWork =
  withScenario $ \sc -> do
    (view, _) <- project sc "gate"
    let
      inPhase n phase = (valueUnit n) {unitPhase = phase, unitSubphase = phase <> ".1"}
    void (approveIn sc prefix view "gate" (planOf "Values" Brownfield [inPhase 1 "P1", inPhase 2 "P2", inPhase 3 "P1"] [PlanEdge (k "f2") (k "f1") HumanAcceptance, PlanEdge (k "f3") (k "f1") Technical]))
    engine <- engineFor sc (fmap valueScripts [1, 2, 3])
    -- f1, then f3 on it provisionally; f2 waits behind the gate.
    passesUntil sc engine 120 ((== 2) <$> acceptedCount sc)
    traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 :: Int, 2, 3]
    admissions sc >>= (@?= 2)
    v <- accepted (ready (dispatchView (scRuntime sc) (projectId view)))
    L.lookup "f2" (dispatchViewWaiting v) @?= Just "waiting-for"
    -- A restart keeps it waiting.
    config <- databaseConfigFor (scAdmin sc) (scDb sc)
    withRuntime config $ \runtime -> void (engineOnceWith runtime engine (folders sc))
    admissions sc >>= (@?= 2)
    -- The person's Done releases exactly the gated unit.
    f1 <- fixBy sc view 1
    void (accepted (ready (decideCompletion (scRuntime sc) (viewId f1) (SenderHuman ApplicationChannel) "done")))
    passesUntil sc engine 80 ((== 3) <$> count sc "lockstep_transactions WHERE state IN ('accepted', 'done')")
    admissions sc >>= (@?= 3)
    count sc "lockstep_bug_admissions WHERE actor = 'scheduler'" >>= (@?= 3)

unrecordedBasisRecovers :: Assertion
unrecordedBasisRecovers =
  withScenario $ \sc -> do
    (view, folder) <- project sc "unrecorded"
    chain sc view "unrecorded"
    engine <- engineFor sc (fmap valueScripts [1, 2])
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    -- A database where f1's acceptance has no recorded commit (as an older database, or a Ticket closed outside
    -- Lockstep, can leave it): Lockstep has no authoritative basis for f2.
    adminExecute (scAdmin sc) (T.unpack (scDb sc)) "UPDATE lockstep_transactions SET accepted_commit = NULL WHERE state = 'accepted'"
    writeFile (folder <> "/notes.md") "# The person's own work\n"
    _ <- gitIn folder ["add", "notes.md"]
    _ <- gitIn folder ["commit", "-q", "-m", "the person's own work"]
    reports <- ready (dispatchOnce (scRuntime sc) (folders sc))
    fmap reportResult reports @?= [Left "prerequisite-basis-unrecorded"]
    v <- accepted (ready (dispatchView (scRuntime sc) (projectId view)))
    dispatchViewRefusal v @?= Just ("f2", "prerequisite-basis-unrecorded")
    -- Never the checkout instead, however many passes.
    traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 :: Int, 2, 3]
    admissions sc >>= (@?= 1)
    -- Recovery: the owner does not accept f1 and hands it over again; the redone fix records its commit.
    f1 <- fixBy sc view 1
    void (accepted (ready (decideCompletion (scRuntime sc) (viewId f1) (SenderHuman ApplicationChannel) "not-done")))
    t1 <- taskBy sc view 1
    rk <- idem "redo-f1"
    _ <- accepted (ready (admitBug (scRuntime sc) (folders sc) rk (taskId t1) (taskTicketRevision t1)))
    passesUntil sc engine 80 ((== 2) <$> acceptedCount sc)
    redone <- fixBy sc view 1
    assertBool "the redone fix is the old one" (viewId redone /= viewId f1)
    redoneCommit <- acceptedCommitOf folder redone
    f2 <- fixBy sc view 2
    basisOf f2 >>= (@?= redoneCommit)
    checkout <- headOf folder "HEAD"
    assertBool "the dependent was built on the person's checkout" (redoneCommit /= checkout)
    admissions sc >>= (@?= 3)
