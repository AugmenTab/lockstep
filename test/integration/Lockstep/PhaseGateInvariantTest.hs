{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 3 §2.2: the DG-08 human-gate representation (a human
gate is a human-acceptance edge from a unit of one phase to a unit of
another, part of the approved, digest-bound plan) against the owner's
invariants, through the real scheduler, engine, Git and PostgreSQL with
scripted roles.

'tests' are the invariants the representation holds today: an ordinary phase
boundary advances provisionally; the gated unit is refused until the person's
signoff (Done) and released by it, also across a restart and replay; a Planner
refinement that removes, reclassifies or moves a gated unit out of its phase
is refused; a stale approval of another revision is refused; a rejection
before signoff keeps the gate closed until the prerequisite is redone and
signed off.

'invariantGaps' are the invariants it does NOT hold today (U3 §2.2: "an explicit
phase gate must block every entry path into the gated phase"): an entry unit
of the gated phase with no predecessor in the earlier phase, one reached by
another path, and one a Planner refinement adds to the phase each start
before the signoff. They are not registered in the runner: the repair needs a
frozen-test amendment (C-U2 @PhaseGateTest.gateHolds@ expects an ungated unit
of the gated phase to advance), which is the owner's to authorize
(docs/gates/P6-U3/dg08-qualification.md).
-}
module Lockstep.PhaseGateInvariantTest
  ( tests
  , invariantGaps
  ) where

import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Application.Conversation (Channel (..), Sender (..))
import Lockstep.Application.Dispatch (DispatchView (..), dispatchView)
import Lockstep.Application.Engine (Engine (..), TransactionView (..), decideCompletion)
import Lockstep.Application.EngineWorker (engineOnceWith)
import Lockstep.Application.Execution (admitBug)
import Lockstep.Application.PhaseGates (phaseGatesOf)
import Lockstep.Application.PlanDocument (encodePlanDocument)
import Lockstep.Application.Plans (DraftOutcome (..), DraftReport (..), PlanDecision (..), PlanView (..), RevisionView (..), decidePlan, draftPlansUntil, planView, requestDraft)
import Lockstep.Application.Profiles (sha256Hasher)
import Lockstep.Application.Projects (ProjectView (..))
import Lockstep.Application.Tasks (TaskView (..))
import Lockstep.Effects.Process (newCancel)
import Lockstep.Effects.Roles (directRunner, scriptedAdapter)
import Lockstep.Kernel.Plan (EdgeKind (..), PlanDocument (..), PlanEdge (..), PlanMode (..), PlanSource (..), PlanUnit (..))
import Lockstep.Kernel.Profile (Hasher (..), contentDigestText)
import Lockstep.Kernel.Roles (Role (..))
import Lockstep.Support.Postgres (databaseConfigFor, withRuntime)
import Lockstep.Support.Scheduling (Scenario (..), accepted, acceptedCount, approveIn, count, engineFor, fixOfTask, folders, idemWith, k, passesUntil, planOf, projectWith, proposeIn, ready, tasksOf, valueFiles, valueScripts, valueTitle, valueUnit, withScenario)

tests :: TestTree
tests =
  testGroup
    "DG-08 human gates, the invariants the edge representation holds (real Git, processes, PostgreSQL; scripted roles)"
    [ testCase "an ordinary phase boundary advances provisionally: no Done needed (DG-08 B)" ordinaryBoundary
    , testCase "the gated unit is refused until the person's signoff, across a restart and replays; the signoff releases it (DG-08 C)" gatedUntilSignoff
    , testCase "a rejection before signoff keeps the gate closed until the prerequisite is redone and signed off" rejectionKeepsGate
    , testCase "a Planner refinement cannot drop, weaken or move the gated unit into its prerequisite's phase; a stale approval is refused" refinementAndStaleApproval
    ]

invariantGaps :: TestTree
invariantGaps =
  testGroup
    "DG-08 human gates, invariants the edge representation does not hold (U3 §2.2; not registered)"
    [ testCase "an entry unit of the gated phase with no predecessor waits for the signoff" entryWithoutPredecessor
    , testCase "a unit of the gated phase reached by another path waits for the signoff" otherPath
    , testCase "a unit a Planner refinement adds to the gated phase waits for the signoff" plannerAddsUnit
    ]

-- Fixtures ---------------------------------------------------------------------------------------

prefix :: T.Text
prefix =
  "test-phase-gate-invariants-"

inPhase :: Int -> T.Text -> PlanUnit
inPhase n phase =
  (valueUnit n) {unitPhase = phase, unitSubphase = phase <> ".1"}

fixBy :: Scenario -> ProjectView -> Int -> IO TransactionView
fixBy sc view n = do
  t <- taskBy sc view n
  fixOfTask sc (taskId t)

taskBy :: Scenario -> ProjectView -> Int -> IO TaskView
taskBy sc view n = do
  ts <- tasksOf sc view
  maybe (assertFailure ("no task " <> T.unpack (valueTitle n))) pure (L.find ((== valueTitle n) . taskTitle) ts)

decide :: Scenario -> ProjectView -> Int -> T.Text -> IO ()
decide sc view n choice = do
  f <- fixBy sc view n
  void (accepted (ready (decideCompletion (scRuntime sc) (viewId f) (SenderHuman ApplicationChannel) choice)))

waitingOf :: Scenario -> ProjectView -> T.Text -> IO (Maybe T.Text)
waitingOf sc view key = do
  v <- accepted (ready (dispatchView (scRuntime sc) (projectId view)))
  pure (L.lookup key (dispatchViewWaiting v))

admissions :: Scenario -> IO Int
admissions sc =
  count sc "lockstep_bug_admissions"

handedOver :: Scenario -> ProjectView -> Int -> IO Int
handedOver sc view n = do
  t <- taskBy sc view n
  count sc ("lockstep_bug_admissions WHERE task_id = '" <> T.unpack (taskId t) <> "'")

sha :: T.Text -> T.Text
sha text =
  case sha256Hasher of
    Hasher f -> contentDigestText (f text)

-- | A Planner draft answering this plan; what the drafting did.
plannerDrafts :: Scenario -> ProjectView -> T.Text -> PlanDocument -> IO [DraftOutcome]
plannerDrafts sc view prd document = do
  dk <- idemWith prefix ("draft-" <> planTitle document)
  _ <- accepted (ready (requestDraft (scRuntime sc) dk (projectId view) "owner-session" prd Nothing))
  cancel <- newCancel
  runner <- directRunner cancel (scTmp sc <> "/work")
  let
    answer = "{\"result\":{\"kind\":\"plan\",\"plan\":" <> encodePlanDocument document {planSources = [PlanSource "prd" (sha prd)]} <> "}}"
    planner = Engine runner (\role _ -> if role == Planner then Just (scriptedAdapter "scripts/runner/scripted-role" (TE.encodeUtf8 ("{\"steps\":[" <> answer <> "]}"))) else Nothing)
  fmap reportOutcome <$> ready (draftPlansUntil (scRuntime sc) planner (pure False))

-- | f1 in P1; f2 in P2 behind a human gate on f1.
gatedPair :: [PlanUnit] -> [PlanEdge] -> PlanDocument
gatedPair units edges =
  planOf "Values" Brownfield ([inPhase 1 "P1", inPhase 2 "P2"] <> units) (PlanEdge (k "f2") (k "f1") HumanAcceptance : edges)

-- Cases that hold --------------------------------------------------------------------------------

ordinaryBoundary :: Assertion
ordinaryBoundary =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "ordinary" (valueFiles 2) True
    void (approveIn sc prefix view "ordinary" (planOf "Values" Brownfield [inPhase 1 "P1", inPhase 2 "P2"] [PlanEdge (k "f2") (k "f1") Technical]))
    engine <- engineFor sc (fmap valueScripts [1, 2])
    passesUntil sc engine 120 ((== 2) <$> acceptedCount sc)
    count sc "lockstep_transactions WHERE state = 'done'" >>= (@?= 0)
    accepted (ready (phaseGatesOf (scRuntime sc) (projectId view))) >>= (@?= [])

gatedUntilSignoff :: Assertion
gatedUntilSignoff =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "gated" (valueFiles 2) True
    void (approveIn sc prefix view "gated" (gatedPair [] []))
    engine <- engineFor sc (fmap valueScripts [1, 2])
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 :: Int, 2, 3]
    handedOver sc view 2 >>= (@?= 0)
    waitingOf sc view "f2" >>= (@?= Just "waiting-for")
    -- A person's own hand-over is refused too: the gate is the plan's, not the scheduler's habit.
    t2 <- taskBy sc view 2
    ak <- idemWith prefix "person-admit-f2"
    ready (admitBug (scRuntime sc) (folders sc) ak (taskId t2) (taskTicketRevision t2)) >>= (@?= Left "task-waiting") . fmap (const ())
    -- A restart and replays keep it closed.
    config <- databaseConfigFor (scAdmin sc) (scDb sc)
    withRuntime config $ \runtime -> traverse_ (const (engineOnceWith runtime engine (folders sc))) [1 :: Int, 2]
    handedOver sc view 2 >>= (@?= 0)
    accepted (ready (phaseGatesOf (scRuntime sc) (projectId view))) >>= (@?= [("f2", "f1", "waiting-for-signoff")])
    -- The signoff releases exactly the gated unit, once.
    decide sc view 1 "done"
    passesUntil sc engine 80 ((== 1) <$> count sc "lockstep_transactions WHERE state = 'accepted'")
    handedOver sc view 2 >>= (@?= 1)
    withRuntime config $ \runtime -> traverse_ (const (engineOnceWith runtime engine (folders sc))) [1 :: Int, 2]
    admissions sc >>= (@?= 2)
    accepted (ready (phaseGatesOf (scRuntime sc) (projectId view))) >>= (@?= [("f2", "f1", "signed-off")])

rejectionKeepsGate :: Assertion
rejectionKeepsGate =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "rejected" (valueFiles 2) True
    void (approveIn sc prefix view "rejected" (gatedPair [] []))
    engine <- engineFor sc (fmap valueScripts [1, 2])
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    decide sc view 1 "not-done"
    traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 :: Int, 2, 3]
    handedOver sc view 2 >>= (@?= 0)
    accepted (ready (phaseGatesOf (scRuntime sc) (projectId view))) >>= (@?= [("f2", "f1", "waiting-for-signoff")])
    -- Redone and signed off: then the gated unit runs.
    t1 <- taskBy sc view 1
    rk <- idemWith prefix "redo-f1"
    _ <- accepted (ready (admitBug (scRuntime sc) (folders sc) rk (taskId t1) (taskTicketRevision t1)))
    passesUntil sc engine 80 ((== 1) <$> acceptedCount sc)
    handedOver sc view 2 >>= (@?= 0)
    decide sc view 1 "done"
    passesUntil sc engine 80 ((== 1) <$> acceptedCount sc)
    handedOver sc view 2 >>= (@?= 1)

refinementAndStaleApproval :: Assertion
refinementAndStaleApproval =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "refined" (valueFiles 3) True
    let
      gated = gatedPair [inPhase 3 "P1"] []
      prd = "# Values\n\nThree values; the second signed off after the first.\n"
    r1 <- approveIn sc prefix view "refined" gated
    -- Dropped, weakened, or the gated unit moved into its prerequisite's phase: each refused, nothing proposed.
    plannerDrafts sc view prd gated {planTitle = "dropped", planEdges = []} >>= (@?= [DraftRefused ["human-gate-removed"]])
    plannerDrafts sc view prd gated {planTitle = "weakened", planEdges = [PlanEdge (k "f2") (k "f1") Technical]} >>= (@?= [DraftRefused ["human-gate-removed"]])
    plannerDrafts sc view prd gated {planTitle = "moved", planUnits = [inPhase 1 "P1", inPhase 2 "P1", inPhase 3 "P1"]} >>= (@?= [DraftRefused ["human-gate-removed"]])
    count sc "lockstep_plan_revisions" >>= (@?= 1)
    -- A stale approval: the digest of revision 1 does not approve revision 2.
    r2 <- proposeIn sc prefix view "second" gated {planTitle = "Values, again"} >>= either (\e -> assertFailure ("refused: " <> show e)) pure
    ready (decidePlan (scRuntime sc) "owner-session" (projectId view) (revisionNumber r2) (revisionDigest r1) ApprovePlan) >>= (@?= Left "stale-digest") . fmap (const ())
    count sc "lockstep_plan_decisions WHERE decision = 'approved'" >>= (@?= 1)
    -- Approving it with its own digest keeps the gate (bound to the revision in effect).
    _ <- accepted (ready (decidePlan (scRuntime sc) "owner-session" (projectId view) (revisionNumber r2) (revisionDigest r2) ApprovePlan))
    accepted (ready (phaseGatesOf (scRuntime sc) (projectId view))) >>= (@?= [("f2", "f1", "waiting-for-signoff")])
    -- Revision 1's decision cannot be replayed onto the newer plan.
    ready (decidePlan (scRuntime sc) "owner-session" (projectId view) (revisionNumber r1) (revisionDigest r1) ApprovePlan) >>= (@?= Left "already-decided") . fmap (const ())

-- Gaps (not registered) --------------------------------------------------------------------------

-- | f3 in P2 has no edge at all: an entry into the gated phase with no predecessor.
entryWithoutPredecessor :: Assertion
entryWithoutPredecessor =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "entry" (valueFiles 3) True
    void (approveIn sc prefix view "entry" (gatedPair [inPhase 3 "P2"] []))
    engine <- engineFor sc (fmap valueScripts [1, 2, 3])
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 :: Int, 2, 3, 4, 5]
    handedOver sc view 3 >>= (@?= 0)

-- | f3 in P2 depends technically on f4 in P1 (not the gate's prerequisite).
otherPath :: Assertion
otherPath =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "path" (valueFiles 4) True
    void (approveIn sc prefix view "path" (gatedPair [inPhase 3 "P2", inPhase 4 "P1"] [PlanEdge (k "f3") (k "f4") Technical]))
    engine <- engineFor sc (fmap valueScripts [1, 2, 3, 4])
    passesUntil sc engine 120 ((== 2) <$> acceptedCount sc)
    traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 :: Int, 2, 3, 4, 5]
    handedOver sc view 3 >>= (@?= 0)

-- | A Planner refinement adds f3 to P2 with no edge: refused, or held behind the gate.
plannerAddsUnit :: Assertion
plannerAddsUnit =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "added" (valueFiles 3) True
    void (approveIn sc prefix view "added" (gatedPair [] []))
    let
      prd = "# Values\n\nThree values.\n"
    outcomes <- plannerDrafts sc view prd (gatedPair [inPhase 3 "P2"] []) {planTitle = "added"}
    case outcomes of
      [DraftRefused _] -> pure ()
      [DraftProposed n] -> do
        pv <- accepted (ready (planView (scRuntime sc) (projectId view)))
        r <- maybe (assertFailure "no Planner revision") pure (L.find ((== n) . revisionNumber) (planViewRevisions pv))
        void (accepted (ready (decidePlan (scRuntime sc) "owner-session" (projectId view) n (revisionDigest r) ApprovePlan)))
      other -> assertFailure ("the Planner's draft gave " <> show other)
    -- If it was proposed, the owner approves it: the added unit must still wait for the signoff.
    engine <- engineFor sc (fmap valueScripts [1, 2, 3])
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 :: Int, 2, 3]
    handedOver sc view 3 >>= (@?= 0)
