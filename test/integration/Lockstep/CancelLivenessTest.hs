{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 3, R-U2-8: cancellation liveness, against real PostgreSQL,
Git and processes with scripted roles. A cancel of a hand-over whose start is
refused on every pass (another fix holds the Engineer's one writer) reaches a
stable, truthful end: the task is canceled because its fix never started, the
hand-over never starts afterwards (@cancel-settled@), and settling again,
restarting or racing a start changes nothing. Live work is never hidden behind
a canceled task: a start that wins the race is a started fix, stopped at its
safe point first.
-}
module Lockstep.CancelLivenessTest
  ( tests
  ) where

import Control.Concurrent (forkIO)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Exception (SomeException, try)
import Data.List qualified as L
import Data.Maybe (isJust)
import Data.Text qualified as T
import Flipstone.Prelude
import System.IO (FilePath)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Application.Cancellation (CancelOutcome (..), CancellationView (..), cancellationOf, requestCancel, settleCancellations)
import Lockstep.Application.Command (IdempotencyKey)
import Lockstep.Application.Conversation (Channel (..), Sender (..), StoredRequest (..), openRequests, postMessage)
import Lockstep.Application.Database (NotReadyReason)
import Lockstep.Application.Engine (TransactionView (..), startTransaction, transactionForWorkOrder)
import Lockstep.Application.EngineWorker (engineOnceWith)
import Lockstep.Application.Execution (Admission (..), admitBug, findAdmission)
import Lockstep.Application.Projects (ProjectView (..))
import Lockstep.Application.Tasks (NewTask (..), TaskView (..), createTask, findTask)
import Lockstep.Kernel.Conversation (RequestInput (..))
import Lockstep.Kernel.Task (Priority (..))
import Lockstep.Support.Postgres (databaseConfigFor, withRuntime)
import Lockstep.Support.Scheduling (Scenario (..), accepted, count, engineFor, fixOfTask, folders, idemWith, markReady, passesUntil, projectWith, ready, valueFiles, valueScripts, valueTitle, withScenario)

tests :: TestTree
tests =
  testGroup
    "R-U2-8 cancellation liveness (real Git, processes, PostgreSQL; scripted roles)"
    [ testCase "a cancel of a hand-over refused every pass (the writer is busy) settles: canceled, never started; the hand-over never starts afterwards (R-U2-8)" refusedStartSettles
    , testCase "settling again, more passes and a restart change nothing; the live fix next to it is untouched (R-U2-8)" idempotentAndRestart
    , testCase "two settlements at once settle a never-started cancel once (R-U2-8)" concurrentSettlement
    , testCase "a start racing the settlement of a cancel: either the fix started and is stopped first, or it never starts; never a canceled task with live work (R-U2-8)" startRacesSettlement
    ]

-- Fixtures ---------------------------------------------------------------------------------------

prefix :: T.Text
prefix =
  "test-cancel-liveness-"

idem :: T.Text -> IO IdempotencyKey
idem =
  idemWith prefix

project :: Scenario -> T.Text -> IO (ProjectView, FilePath)
project sc name =
  projectWith sc prefix name (valueFiles 2) True

-- | A plain task "Make fN return N", ready and handed over by the person; its id.
plainTask :: Scenario -> ProjectView -> Int -> IO T.Text
plainTask sc view n = do
  tk <- idem ("task-" <> T.pack (show n) <> "-" <> projectName view)
  t <- accepted (ready (createTask (scRuntime sc) (NewTask tk (projectId view) (valueTitle n) ("f" <> T.pack (show n) <> ".value() is " <> T.pack (show n) <> ".") Normal [])))
  tReady <- markReady sc t
  ak <- idem ("admit-" <> T.pack (show n) <> "-" <> projectName view)
  _ <- accepted (ready (admitBug (scRuntime sc) (folders sc) ak (taskId tReady) (taskTicketRevision tReady)))
  pure (taskId t)

workOrderOf :: Scenario -> T.Text -> IO T.Text
workOrderOf sc task =
  admissionWorkOrder <$> (ready (findAdmission (scRuntime sc) task) >>= maybe (assertFailure "not handed over") pure)

cancel :: Scenario -> T.Text -> IO CancelOutcome
cancel sc task = do
  t <- ready (findTask (scRuntime sc) task) >>= maybe (assertFailure "no task") pure
  accepted (ready (requestCancel (scRuntime sc) "test-session" task (taskTicketRevision t)))

stateOfTask :: Scenario -> T.Text -> IO T.Text
stateOfTask sc task =
  maybe "missing" taskState <$> ready (findTask (scRuntime sc) task)

cancellation :: Scenario -> T.Text -> IO CancellationView
cancellation sc task =
  ready (cancellationOf (scRuntime sc) task) >>= maybe (assertFailure "no cancellation recorded") pure

-- | Whether the Work Order has a transaction.
started :: Scenario -> T.Text -> IO Bool
started sc workOrder =
  isJust <$> ready (transactionForWorkOrder (scRuntime sc) workOrder)

-- | f1 halts at its discovery (no scripts) and holds the writer; f2 is handed over after it; its start is refused.
busyWriter :: Scenario -> T.Text -> IO (T.Text, T.Text)
busyWriter sc name = do
  (view, _) <- project sc name
  t1 <- plainTask sc view 1
  engine <- engineFor sc []
  passesUntil sc engine 20 ((== 1) <$> count sc "lockstep_transactions WHERE state = 'halted'")
  t2 <- plainTask sc view 2
  -- Refused on every pass while f1 holds the writer.
  traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 :: Int, 2, 3]
  w2 <- workOrderOf sc t2
  started sc w2 >>= (@?= False)
  ready (startTransaction (scRuntime sc) w2) >>= (@?= Left "engineer-busy") . fmap viewId
  pure (t1, t2)

-- | The person stops the halted fix of the task (answers its request "stop").
stopFix :: Scenario -> T.Text -> IO ()
stopFix sc task = do
  fix <- fixOfTask sc task
  open <- ready (openRequests (scRuntime sc))
  request <- case L.filter ((== viewWorkOrder fix) . storedWorkOrder) open of
    r : _ -> pure r
    [] -> assertFailure "no open request for the fix"
  sk <- idem ("stop-" <> task)
  void (accepted (ready (postMessage (scRuntime sc) sk (storedRequestId request) (SenderHuman ApplicationChannel) (HumanDecides (storedRevision request) "stop" "stop it"))))

-- Cases ------------------------------------------------------------------------------------------

refusedStartSettles :: Assertion
refusedStartSettles =
  withScenario $ \sc -> do
    (t1, t2) <- busyWriter sc "busy"
    w2 <- workOrderOf sc t2
    outcome <- cancel sc t2
    case outcome of
      CancelStopping _ -> pure ()
      CancelSettled _ -> assertFailure "the task was canceled outright while its fix was handed over"
    cancellation sc t2 >>= (@?= "stopping") . cancellationState
    engine <- engineFor sc []
    passesUntil sc engine 3 ((== "canceled") <$> stateOfTask sc t2)
    count sc "lockstep_task_cancellation_settlements WHERE outcome = 'canceled' AND reason = 'its fix never started'" >>= (@?= 1)
    c <- cancellation sc t2
    (cancellationState c, cancellationWords c) @?= ("canceled", "Canceled: its fix never started.")
    -- The writer is freed: the canceled hand-over never starts.
    stopFix sc t1
    passesUntil sc engine 5 ((== 1) <$> count sc "lockstep_transactions WHERE state = 'stopped'")
    traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 :: Int, 2, 3]
    started sc w2 >>= (@?= False)
    ready (startTransaction (scRuntime sc) w2) >>= (@?= Left "cancel-settled") . fmap viewId
    count sc "lockstep_transactions" >>= (@?= 1)

idempotentAndRestart :: Assertion
idempotentAndRestart =
  withScenario $ \sc -> do
    (t1, t2) <- busyWriter sc "again"
    void (cancel sc t2)
    engine <- engineFor sc []
    passesUntil sc engine 3 ((== "canceled") <$> stateOfTask sc t2)
    events <- count sc ("lockstep_events WHERE subject_id = '" <> T.unpack t2 <> "'")
    -- More passes, a replayed cancel request and a restart: nothing more is written.
    traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 :: Int, 2]
    void (ready (settleCancellations (scRuntime sc)))
    config <- databaseConfigFor (scAdmin sc) (scDb sc)
    withRuntime config $ \runtime -> do
      void (engineOnceWith runtime engine (folders sc))
      ready (settleCancellations runtime) >>= (@?= [])
    count sc "lockstep_task_cancellation_settlements" >>= (@?= 1)
    count sc ("lockstep_events WHERE subject_id = '" <> T.unpack t2 <> "'") >>= (@?= events)
    stateOfTask sc t2 >>= (@?= "canceled")
    -- The live fix next to it is still the person's: halted, its task not canceled.
    fixOfTask sc t1 >>= (@?= "halted") . viewState
    stateOfTask sc t1 >>= (\s -> assertBool ("the live fix's task is " <> T.unpack s) (s /= "canceled"))

concurrentSettlement :: Assertion
concurrentSettlement =
  withScenario $ \sc -> do
    (_, t2) <- busyWriter sc "concurrent"
    void (cancel sc t2)
    a <- newEmptyMVar
    b <- newEmptyMVar
    _ <- forkIO (try (settleCancellations (scRuntime sc)) >>= putMVar a)
    _ <- forkIO (try (settleCancellations (scRuntime sc)) >>= putMVar b)
    ra <- takeMVar a
    rb <- takeMVar b
    let
      settledBy r =
        case r :: Either SomeException (Either NotReadyReason [(T.Text, Either T.Text T.Text)]) of
          Left e -> assertFailure ("a settlement failed: " <> show e)
          Right (Left reason) -> assertFailure ("a settlement could not read the database: " <> show reason)
          Right (Right settled) -> pure [x | x@(_, Right "canceled") <- settled]
    sa <- settledBy ra
    sb <- settledBy rb
    L.length (sa <> sb) @?= 1
    count sc "lockstep_task_cancellation_settlements" >>= (@?= 1)
    stateOfTask sc t2 >>= (@?= "canceled")

startRacesSettlement :: Assertion
startRacesSettlement =
  withScenario $ \sc -> do
    (view, _) <- project sc "race"
    task <- plainTask sc view 1
    w <- workOrderOf sc task
    void (cancel sc task)
    a <- newEmptyMVar
    b <- newEmptyMVar
    _ <- forkIO (try (startTransaction (scRuntime sc) w) >>= putMVar a)
    _ <- forkIO (try (settleCancellations (scRuntime sc)) >>= putMVar b)
    ra <- takeMVar a
    rb <- takeMVar b
    case ra :: Either SomeException (Either NotReadyReason (Either T.Text TransactionView)) of
      Right (Right _) -> pure ()
      Right (Left reason) -> assertFailure ("the start could not read the database: " <> show reason)
      Left e -> assertFailure ("the start failed: " <> show e)
    case rb :: Either SomeException (Either NotReadyReason [(T.Text, Either T.Text T.Text)]) of
      Right (Right _) -> pure ()
      Right (Left reason) -> assertFailure ("the settlement could not read the database: " <> show reason)
      Left e -> assertFailure ("the settlement failed: " <> show e)
    isStarted <- started sc w
    state <- stateOfTask sc task
    -- Never a canceled task with a transaction that is not stopped.
    if isStarted
      then do
        state @?= "ready"
        engine <- engineFor sc [valueScripts 1]
        passesUntil sc engine 5 ((== "canceled") <$> stateOfTask sc task)
        fixOfTask sc task >>= (@?= "stopped") . viewState
        cancellation sc task >>= (@?= "Canceled: its fix stopped first.") . cancellationWords
      else do
        state @?= "canceled"
        cancellation sc task >>= (@?= "Canceled: its fix never started.") . cancellationWords
        ready (startTransaction (scRuntime sc) w) >>= (@?= Left "cancel-settled") . fmap viewId
