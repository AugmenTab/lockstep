{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 5 §2.4 (owner decision DG08-U4-1): a human phase-gate
signoff is bound to the substantive revision of its prerequisite. Through the
real scheduler, engine, Git and PostgreSQL with scripted roles:

1. an unchanged prerequisite keeps its signoff (a revision that leaves it as
   it was releases new work of the gated phase);
2. a revision that changes the prerequisite makes the earlier signoff
   insufficient (new work of the gated phase is held although the
   prerequisite is Done);
3. a signoff of the revision in effect releases it;
4. the earlier Done and its signoff stay exactly as recorded;
5. a gate a revision adds on a prerequisite already Done needs its own
   signoff;
6. a signoff naming a superseded revision (or another digest, an unknown
   gate, a prerequisite not Done, or anyone but a person) is refused;
7. another dependency path into the gated phase does not get past it;
8. ungated work goes on;
9. a restart and replays keep the hold;
10. duplicate and competing signoffs settle to one.
-}
module Lockstep.PhaseSignoffTest
  ( tests
  ) where

import Control.Concurrent (forkIO)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Application.Conversation (Channel (..), Sender (..))
import Lockstep.Application.Dispatch (DispatchView (..), dispatchView)
import Lockstep.Application.Engine (Engine (..), TransactionView (..), decideCompletion)
import Lockstep.Application.EngineWorker (engineOnceWith)
import Lockstep.Application.Execution (admitBug)
import Lockstep.Application.PhaseGates (phaseGatesOf)
import Lockstep.Application.PhaseSignoffs (SignoffRequest (..), SignoffView (..), signoffPhaseGate)
import Lockstep.Application.Plans (RevisionView (..))
import Lockstep.Application.Projects (ProjectView (..))
import Lockstep.Application.Tasks (TaskView (..))
import Lockstep.Kernel.Plan (EdgeKind (..), PlanDocument (..), PlanEdge (..), PlanMode (..), PlanUnit (..), RiskClass (..))
import Lockstep.Support.Postgres (databaseConfigFor, withRuntime)
import Lockstep.Support.Scheduling (Scenario (..), accepted, acceptedCount, approveIn, count, engineFor, fixOfTask, folders, idemWith, k, passesUntil, planOf, projectWith, ready, tasksOf, valueFiles, valueScripts, valueTitle, valueUnit, withScenario)

tests :: TestTree
tests =
  testGroup
    "DG08-U4-1 phase signoff bound to the prerequisite's approved revision (Update 5; real Git, processes, PostgreSQL; scripted roles)"
    [ testCase "1 an unchanged prerequisite keeps its signoff: new work of the gated phase is released" unchangedKeeps
    , testCase "2-4, 7-9 a changed prerequisite holds the phase (another path, restart, replays too) until a signoff of the revision in effect; the old Done stays; ungated work goes on" changedNeedsSignoff
    , testCase "5 a gate added on a prerequisite already Done needs its own signoff" newGateOnDone
    , testCase "6 a signoff of a superseded revision, another digest, an unknown gate, work not Done, or by anyone but a person is refused" refusals
    , testCase "10 duplicate and competing signoffs settle to one; a replayed key gives the same, another request under it conflicts" duplicates
    , testCase "R-U5-A2 a Done signs off only the requirement its fix was handed over under (withdrawn, then re-added changed)" readdedChanged
    ]

-- Fixtures ---------------------------------------------------------------------------------------

prefix :: T.Text
prefix =
  "test-phase-signoff-"

inPhase :: Int -> T.Text -> PlanUnit
inPhase n phase =
  (valueUnit n) {unitPhase = phase, unitSubphase = phase <> ".1"}

needs :: Int -> Int -> EdgeKind -> PlanEdge
needs a b =
  PlanEdge (k ("f" <> T.pack (show a))) (k ("f" <> T.pack (show b)))

-- | f1 as a revision restates it: its risk changes, so its content digest does (a substantive change).
f1Changed :: PlanUnit
f1Changed =
  (inPhase 1 "P1") {unitRisk = RiskNormal}

taskBy :: Scenario -> ProjectView -> Int -> IO TaskView
taskBy sc view n = do
  ts <- tasksOf sc view
  maybe (assertFailure ("no task " <> T.unpack (valueTitle n))) pure (L.find ((== valueTitle n) . taskTitle) ts)

decide :: Scenario -> ProjectView -> Int -> T.Text -> IO ()
decide sc view n choice = do
  t <- taskBy sc view n
  f <- fixOfTask sc (taskId t)
  void (accepted (ready (decideCompletion (scRuntime sc) (viewId f) (SenderHuman ApplicationChannel) choice)))

handedOver :: Scenario -> ProjectView -> Int -> IO Int
handedOver sc view n = do
  t <- taskBy sc view n
  count sc ("lockstep_bug_admissions WHERE task_id = '" <> T.unpack (taskId t) <> "'")

waitingOf :: Scenario -> ProjectView -> T.Text -> IO (Maybe T.Text)
waitingOf sc view key = do
  v <- accepted (ready (dispatchView (scRuntime sc) (projectId view)))
  pure (L.lookup key (dispatchViewWaiting v))

gatesOf :: Scenario -> ProjectView -> IO [(T.Text, T.Text, T.Text)]
gatesOf sc view =
  accepted (ready (phaseGatesOf (scRuntime sc) (projectId view)))

passes :: Scenario -> Engine -> Int -> IO ()
passes sc engine n =
  traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 .. n]

personAdmits :: Scenario -> ProjectView -> Int -> IO (Either T.Text ())
personAdmits sc view n = do
  t <- taskBy sc view n
  ak <- idemWith prefix ("person-admit-f" <> T.pack (show n) <> "-" <> T.pack (show (taskTicketRevision t)))
  fmap (const ()) <$> ready (admitBug (scRuntime sc) (folders sc) ak (taskId t) (taskTicketRevision t))

-- | The person's signoff of prerequisite fN for PHASE, naming this revision, under the key named NAME.
signoff :: Scenario -> ProjectView -> Sender -> T.Text -> RevisionView -> Int -> T.Text -> IO (Either T.Text SignoffView)
signoff sc view sender name revision n phase = do
  key <- idemWith prefix ("signoff-" <> name)
  ready (signoffPhaseGate (scRuntime sc) sender "owner-session" (SignoffRequest key (projectId view) (revisionNumber revision) (revisionDigest revision) ("f" <> T.pack (show n)) phase))

owner :: Sender
owner =
  SenderHuman ApplicationChannel

signoffs :: Scenario -> String -> IO Int
signoffs sc source =
  count sc ("lockstep_phase_signoffs WHERE source = '" <> source <> "'")

-- Cases ------------------------------------------------------------------------------------------

{- | P1: f1. P2 gated on f1: f2. After f1's Done, a revision that adds f3 to P2
and leaves f1 as it was: f3 is released by the signoff f1's Done recorded.
-}
unchangedKeeps :: Assertion
unchangedKeeps =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "kept" (valueFiles 3) True
    let
      first = planOf "Values" Brownfield [inPhase 1 "P1", inPhase 2 "P2"] [needs 2 1 HumanAcceptance]
      revised = first {planTitle = "Values, f3 added", planUnits = planUnits first <> [inPhase 3 "P2"]}
    void (approveIn sc prefix view "kept" first)
    engine <- engineFor sc (fmap valueScripts [1, 2, 3])
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    decide sc view 1 "done"
    signoffs sc "done" >>= (@?= 1)
    void (approveIn sc prefix view "kept-revised" revised)
    gatesOf sc view >>= (@?= [("f2", "f1", "signed-off")])
    passesUntil sc engine 200 ((== 1) <$> handedOver sc view 3)
    signoffs sc "signoff" >>= (@?= 0)

{- | P1: f1, f4. P2 gated on f1: f2 (the edge), f3 (no edge; added by the
revision), f5 (technical edge on f4: another path). P3: f6, ungated (added by
the revision). After f1's Done the owner's revision changes f1: f3 and f5 are
held although f1 is Done, across a restart and replays, a person's own
hand-over is refused, and f6 runs. The owner's signoff of the revision in
effect releases P2; f1's Done and its first signoff are unchanged.
-}
changedNeedsSignoff :: Assertion
changedNeedsSignoff =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "changed" (valueFiles 6) True
    let
      first = planOf "Values" Brownfield [inPhase 1 "P1", inPhase 4 "P1", inPhase 2 "P2"] [needs 2 1 HumanAcceptance]
      revised =
        first
          { planTitle = "Values, f1 changed"
          , planUnits = [f1Changed, inPhase 4 "P1", inPhase 2 "P2", inPhase 3 "P2", inPhase 5 "P2", inPhase 6 "P3"]
          , planEdges = planEdges first <> [needs 5 4 Technical]
          }
    void (approveIn sc prefix view "changed" first)
    engine <- engineFor sc (fmap valueScripts [1 .. 6])
    passesUntil sc engine 120 ((== 2) <$> acceptedCount sc)
    decide sc view 1 "done"
    decide sc view 4 "done"
    passesUntil sc engine 200 ((== 1) <$> handedOver sc view 2)
    doneBefore <- count sc "lockstep_transactions WHERE state = 'done'"
    signoffs sc "done" >>= (@?= 1)
    current <- approveIn sc prefix view "changed-revised" revised
    -- 2: the earlier signoff is of other requirements; 7: f5's path through f4 does not pass; 8: f6 runs.
    passesUntil sc engine 200 ((== 1) <$> handedOver sc view 6)
    passes sc engine 3
    traverse (handedOver sc view) [3, 5] >>= (@?= [0, 0])
    traverse (waitingOf sc view) ["f3", "f5"] >>= (@?= [Just "waiting-for", Just "waiting-for"])
    personAdmits sc view 3 >>= (@?= Left "task-waiting")
    personAdmits sc view 5 >>= (@?= Left "task-waiting")
    gatesOf sc view >>= (@?= [("f2", "f1", "signoff-required")])
    -- 9: a restart and replays keep the hold.
    config <- databaseConfigFor (scAdmin sc) (scDb sc)
    withRuntime config $ \runtime -> traverse_ (const (engineOnceWith runtime engine (folders sc))) [1 :: Int, 2, 3]
    traverse (handedOver sc view) [3, 5] >>= (@?= [0, 0])
    -- 4: the earlier Done stays as it was: nothing reopened, nothing removed.
    count sc "lockstep_transactions WHERE state = 'done'" >>= (@?= doneBefore)
    signoffs sc "done" >>= (@?= 1)
    -- 3: the owner's signoff of the revision in effect releases P2.
    signed <- signoff sc view owner "changed" current 1 "P2" >>= either (assertFailure . T.unpack) pure
    viewRecordedNow signed @?= True
    viewSource signed @?= "signoff"
    gatesOf sc view >>= (@?= [("f2", "f1", "signed-off")])
    passesUntil sc engine 200 ((== 2) . L.sum <$> traverse (handedOver sc view) [3, 5])
    signoffs sc "done" >>= (@?= 1)
    signoffs sc "signoff" >>= (@?= 1)
    count sc "lockstep_transactions WHERE state = 'done'" >>= (@?= doneBefore)

{- | P1: f1. P2: f2, with only a technical edge on f1 (no gate). f1 is Done.
The owner's revision makes the edge a human acceptance (a gate on f1 into P2)
and adds f3 to P2: f1's Done was of no gate, so f3 waits for the owner's
signoff; it then runs.
-}
newGateOnDone :: Assertion
newGateOnDone =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "added" (valueFiles 3) True
    let
      first = planOf "Values" Brownfield [inPhase 1 "P1", inPhase 2 "P2"] [needs 2 1 Technical]
      gated = first {planTitle = "Values, gated", planUnits = planUnits first <> [inPhase 3 "P2"], planEdges = [needs 2 1 HumanAcceptance]}
    void (approveIn sc prefix view "added" first)
    engine <- engineFor sc (fmap valueScripts [1, 2, 3])
    passesUntil sc engine 120 ((== 1) <$> handedOver sc view 2)
    passesUntil sc engine 200 ((== 2) <$> acceptedCount sc)
    decide sc view 1 "done"
    signoffs sc "done" >>= (@?= 0)
    current <- approveIn sc prefix view "added-gated" gated
    passes sc engine 4
    handedOver sc view 3 >>= (@?= 0)
    waitingOf sc view "f3" >>= (@?= Just "waiting-for")
    gatesOf sc view >>= (@?= [("f2", "f1", "signoff-required")])
    void (signoff sc view owner "added" current 1 "P2" >>= either (assertFailure . T.unpack) pure)
    passesUntil sc engine 200 ((== 1) <$> handedOver sc view 3)
    gatesOf sc view >>= (@?= [("f2", "f1", "signed-off")])

{- | R-U5-A2 (review): P1 f1, P2 f2 gated on f1. f1's fix is handed over and
accepted under the first revision; a revision withdraws f1 (and its gate); the
next re-adds it changed, with the gate. Reconciled only against the revision
before it, the re-added f1 is "added", so its accepted fix is not
invalidated; its Done must still not sign off requirements it was never
handed over under: the gate needs the owner's signoff.
-}
readdedChanged :: Assertion
readdedChanged =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "readded" (valueFiles 2) True
    let
      first = planOf "Values" Brownfield [inPhase 1 "P1", inPhase 2 "P2"] [needs 2 1 HumanAcceptance]
      withdrawn = first {planTitle = "Values, f1 withdrawn", planUnits = [inPhase 2 "P2"], planEdges = []}
      readded = first {planTitle = "Values, f1 back changed", planUnits = [f1Changed, inPhase 2 "P2"]}
    void (approveIn sc prefix view "readded" first)
    engine <- engineFor sc (fmap valueScripts [1, 2])
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    void (approveIn sc prefix view "readded-withdrawn" withdrawn)
    current <- approveIn sc prefix view "readded-back" readded
    t <- taskBy sc view 1
    f <- fixOfTask sc (taskId t)
    -- The Done itself is the person's and is recorded (the fix still counts) ...
    void (accepted (ready (decideCompletion (scRuntime sc) (viewId f) owner "done")))
    -- ... but it was handed over under other requirements, so it signs off nothing.
    signoffs sc "done" >>= (@?= 0)
    gatesOf sc view >>= (@?= [("f2", "f1", "signoff-required")])
    void (signoff sc view owner "readded" current 1 "P2" >>= either (assertFailure . T.unpack) pure)
    gatesOf sc view >>= (@?= [("f2", "f1", "signed-off")])

-- | 6: a signoff is of the revision in effect, of a gate it has, of accepted work, by a person.
refusals :: Assertion
refusals =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "refused" (valueFiles 3) True
    let
      first = planOf "Values" Brownfield [inPhase 1 "P1", inPhase 3 "P1", inPhase 2 "P2"] [needs 2 1 HumanAcceptance]
      revised = first {planTitle = "Values, f1 changed", planUnits = [f1Changed, inPhase 3 "P1", inPhase 2 "P2"]}
    old <- approveIn sc prefix view "refused" first
    engine <- engineFor sc (fmap valueScripts [1, 2, 3])
    passesUntil sc engine 120 ((== 2) <$> acceptedCount sc)
    -- Work not accepted yet: the person's Done signs it off, not this.
    signoff sc view owner "not-done" old 1 "P2" >>= (@?= Left "prerequisite-not-done")
    decide sc view 1 "done"
    current <- approveIn sc prefix view "refused-revised" revised
    signoff sc view owner "superseded" old 1 "P2" >>= (@?= Left "superseded")
    signoff sc view owner "other-digest" current {revisionDigest = revisionDigest old} 1 "P2" >>= (@?= Left "stale-digest")
    signoff sc view owner "unknown-revision" current {revisionNumber = 9} 1 "P2" >>= (@?= Left "unknown-revision")
    signoff sc view owner "other-phase" current 1 "P1" >>= (@?= Left "unknown-gate")
    signoff sc view owner "not-a-gate" current 3 "P2" >>= (@?= Left "unknown-gate")
    signoff sc view (SenderPlanner "planner") "planner" current 1 "P2" >>= (@?= Left "not-authorized")
    signoff sc view (SenderAgent "implementer") "agent" current 1 "P2" >>= (@?= Left "not-authorized")
    signoff sc view SenderSupervisor "supervisor" current 1 "P2" >>= (@?= Left "not-authorized")
    signoffs sc "signoff" >>= (@?= 0)
    gatesOf sc view >>= (@?= [("f2", "f1", "signoff-required")])

-- | 10: two signoffs of one requirement at once, a duplicate, a replay and a key reused for another request.
duplicates :: Assertion
duplicates =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "dup" (valueFiles 3) True
    let
      first = planOf "Values" Brownfield [inPhase 1 "P1", inPhase 2 "P2"] [needs 2 1 HumanAcceptance]
      revised = first {planTitle = "Values, f1 changed", planUnits = [f1Changed, inPhase 2 "P2", inPhase 3 "P2"]}
    void (approveIn sc prefix view "dup" first)
    engine <- engineFor sc (fmap valueScripts [1, 2, 3])
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    decide sc view 1 "done"
    current <- approveIn sc prefix view "dup-revised" revised
    config <- databaseConfigFor (scAdmin sc) (scDb sc)
    keyA <- idemWith prefix "signoff-competing-a"
    keyB <- idemWith prefix "signoff-competing-b"
    let
      request key = SignoffRequest key (projectId view) (revisionNumber current) (revisionDigest current) "f1" "P2"
    doneA <- newEmptyMVar
    doneB <- newEmptyMVar
    _ <- forkIO (withRuntime config (\rt -> signoffPhaseGate rt owner "session-a" (request keyA)) >>= putMVar doneA)
    _ <- forkIO (withRuntime config (\rt -> signoffPhaseGate rt owner "session-b" (request keyB)) >>= putMVar doneB)
    a <- takeMVar doneA
    b <- takeMVar doneB
    recordedKey <-
      case (a, b) of
        (Right (Right va), Right (Right vb)) -> do
          L.sort [viewRecordedNow va, viewRecordedNow vb] @?= [False, True]
          viewDigest va @?= viewDigest vb
          pure (if viewRecordedNow va then keyA else keyB)
        other -> assertFailure ("competing signoffs: " <> show other)
    signoffs sc "signoff" >>= (@?= 1)
    -- A third, later, with its own key: the requirement is signed off already.
    signoff sc view owner "later" current 1 "P2" >>= either (assertFailure . T.unpack) (\v -> viewRecordedNow v @?= False)
    -- Both keys again: the same signoff, nothing recorded; the recording key for another request: a conflict.
    againA <- ready (signoffPhaseGate (scRuntime sc) owner "session-a" (request keyA))
    either (assertFailure . T.unpack) (\v -> viewRecordedNow v @?= False) againA
    againB <- ready (signoffPhaseGate (scRuntime sc) owner "session-b" (request keyB))
    either (assertFailure . T.unpack) (\v -> viewRecordedNow v @?= False) againB
    conflicting <- ready (signoffPhaseGate (scRuntime sc) owner "session-a" (request recordedKey) {signoffPhase = "P1"})
    conflicting @?= Left "key-conflict"
    signoffs sc "signoff" >>= (@?= 1)
    passesUntil sc engine 200 ((== 1) <$> handedOver sc view 3)
    assertBool "exactly one signoff row per requirement" . (== 2) =<< count sc "lockstep_phase_signoffs"
