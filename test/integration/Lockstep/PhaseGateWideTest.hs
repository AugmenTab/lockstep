{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 4 §2.4 (A-U3-1): a human gate governs every unit of its
gated phase, through the real scheduler, engine, Git and PostgreSQL with
scripted roles. These complete the DG-08 qualification of
'Lockstep.PhaseGateInvariantTest' (whose 'invariantGaps' are now registered):

* every way into the gated phase waits for the signoff (entry units with no
  predecessor, one reached by another path, the edge's own dependent), also
  across a restart and replays, while unrelated work goes on;
* the signoff releases exactly its own phase;
* a signoff of the old prerequisite does not release a phase a later revision
  gates on another prerequisite too;
* an acceptance that no longer counts cannot be signed off, and the phase
  stays held until the prerequisite is redone and signed off;
* a Planner refinement cannot move a governed unit out of the gated phase;
* a plan whose gates could never open is refused (@gate-cycle@).
-}
module Lockstep.PhaseGateWideTest
  ( tests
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
import Lockstep.Application.Plans (DraftOutcome (..), DraftReport (..), ProposalRefusal (..), draftPlansUntil, requestDraft)
import Lockstep.Application.Profiles (sha256Hasher)
import Lockstep.Application.Projects (ProjectView (..))
import Lockstep.Application.Tasks (TaskView (..))
import Lockstep.Effects.Process (newCancel)
import Lockstep.Effects.Roles (directRunner, scriptedAdapter)
import Lockstep.Kernel.Plan (EdgeKind (..), PlanDocument (..), PlanEdge (..), PlanMode (..), PlanSource (..), PlanUnit (..), RiskClass (..))
import Lockstep.Kernel.Profile (Hasher (..), contentDigestText)
import Lockstep.Kernel.Roles (Role (..))
import Lockstep.Support.Postgres (databaseConfigFor, withRuntime)
import Lockstep.Support.Scheduling (Scenario (..), accepted, acceptedCount, approveIn, count, engineFor, fixOfTask, folders, idemWith, k, passesUntil, planOf, projectWith, proposeIn, ready, tasksOf, valueFiles, valueScripts, valueTitle, valueUnit, withScenario)

tests :: TestTree
tests =
  testGroup
    "DG-08 a human gate governs its whole phase (Update 4, A-U3-1; real Git, processes, PostgreSQL; scripted roles)"
    [ testCase "every way into the gated phase waits for the signoff, across a restart and replays; unrelated work goes on" everyEntry
    , testCase "the signoff releases its own phase only; another gated phase waits for its own signoff" ownPhaseOnly
    , testCase "a signoff of the old prerequisite does not release a phase a revision also gates on another" staleSignoff
    , testCase "an acceptance that no longer counts cannot be signed off; the phase stays held until it is redone and signed off" invalidatedAuthority
    , testCase "a Planner refinement cannot move a governed unit out of the gated phase" movedOut
    , testCase "a plan whose gates could never open is refused (gate-cycle), from the owner or the Planner" gateCycles
    ]

-- Fixtures ---------------------------------------------------------------------------------------

prefix :: T.Text
prefix =
  "test-phase-gate-wide-"

inPhase :: Int -> T.Text -> PlanUnit
inPhase n phase =
  (valueUnit n) {unitPhase = phase, unitSubphase = phase <> ".1"}

needs :: Int -> Int -> EdgeKind -> PlanEdge
needs a b =
  PlanEdge (k ("f" <> T.pack (show a))) (k ("f" <> T.pack (show b)))

taskBy :: Scenario -> ProjectView -> Int -> IO TaskView
taskBy sc view n = do
  ts <- tasksOf sc view
  maybe (assertFailure ("no task " <> T.unpack (valueTitle n))) pure (L.find ((== valueTitle n) . taskTitle) ts)

decideOn :: Scenario -> ProjectView -> Int -> T.Text -> IO (Either T.Text TransactionView)
decideOn sc view n choice = do
  t <- taskBy sc view n
  f <- fixOfTask sc (taskId t)
  ready (decideCompletion (scRuntime sc) (viewId f) (SenderHuman ApplicationChannel) choice)

decide :: Scenario -> ProjectView -> Int -> T.Text -> IO ()
decide sc view n choice =
  void (accepted (decideOn sc view n choice))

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

-- | A person's own hand-over of unit fN: refused while the gate holds it.
personAdmits :: Scenario -> ProjectView -> Int -> IO (Either T.Text ())
personAdmits sc view n = do
  t <- taskBy sc view n
  ak <- idemWith prefix ("person-admit-f" <> T.pack (show n) <> "-" <> taskTicketRevision' t)
  fmap (const ()) <$> ready (admitBug (scRuntime sc) (folders sc) ak (taskId t) (taskTicketRevision t))
 where
  taskTicketRevision' t = T.pack (show (taskTicketRevision t))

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

-- Cases ------------------------------------------------------------------------------------------

{- | P1: f1, f4. P2 (gated on f1): f2 by the gate's edge, f3 with no edge at
all, f5 by a technical edge on f4 (another path). P3: f6, unrelated.
-}
everyEntry :: Assertion
everyEntry =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "entry" (valueFiles 6) True
    void (approveIn sc prefix view "entry" (planOf "Values" Brownfield [inPhase 1 "P1", inPhase 4 "P1", inPhase 2 "P2", inPhase 3 "P2", inPhase 5 "P2", inPhase 6 "P3"] [needs 2 1 HumanAcceptance, needs 5 4 Technical]))
    engine <- engineFor sc (fmap valueScripts [1 .. 6])
    -- f1, f4 and the unrelated f6 are accepted, with no Done; nothing of P2 starts.
    passesUntil sc engine 200 ((== 3) <$> acceptedCount sc)
    passes sc engine 3
    traverse (handedOver sc view) [2, 3, 5] >>= (@?= [0, 0, 0])
    handedOver sc view 6 >>= (@?= 1)
    traverse (waitingOf sc view) ["f2", "f3", "f5"] >>= (@?= [Just "waiting-for", Just "waiting-for", Just "waiting-for"])
    -- A person's own hand-over of the unit with no edge is refused too.
    personAdmits sc view 3 >>= (@?= Left "task-waiting")
    -- A restart and replays keep the whole phase held.
    config <- databaseConfigFor (scAdmin sc) (scDb sc)
    withRuntime config $ \runtime -> traverse_ (const (engineOnceWith runtime engine (folders sc))) [1 :: Int, 2, 3]
    traverse (handedOver sc view) [2, 3, 5] >>= (@?= [0, 0, 0])
    count sc "lockstep_transactions WHERE state = 'done'" >>= (@?= 0)
    gatesOf sc view >>= (@?= [("f2", "f1", "waiting-for-signoff")])
    -- The signoff releases every unit of P2, each once, by the scheduler.
    decide sc view 1 "done"
    passesUntil sc engine 200 ((== 5) <$> acceptedCount sc)
    withRuntime config $ \runtime -> traverse_ (const (engineOnceWith runtime engine (folders sc))) [1 :: Int, 2]
    traverse (handedOver sc view) [1 .. 6] >>= (@?= [1, 1, 1, 1, 1, 1])
    count sc "lockstep_bug_admissions WHERE actor = 'scheduler'" >>= (@?= 6)
    gatesOf sc view >>= (@?= [("f2", "f1", "signed-off")])

-- | P1: f1, f4. P2 gated on f1: f2, f3. P3 gated on f4: f5.
ownPhaseOnly :: Assertion
ownPhaseOnly =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "own" (valueFiles 5) True
    void (approveIn sc prefix view "own" (planOf "Values" Brownfield [inPhase 1 "P1", inPhase 4 "P1", inPhase 2 "P2", inPhase 3 "P2", inPhase 5 "P3"] [needs 2 1 HumanAcceptance, needs 5 4 HumanAcceptance]))
    engine <- engineFor sc (fmap valueScripts [1 .. 5])
    passesUntil sc engine 120 ((== 2) <$> acceptedCount sc)
    decide sc view 1 "done"
    -- P2 is released (f4 stays accepted, f2 and f3 join it); P3 still waits for f4's signoff.
    passesUntil sc engine 200 ((== 3) <$> acceptedCount sc)
    passes sc engine 3
    traverse (handedOver sc view) [2, 3, 5] >>= (@?= [1, 1, 0])
    waitingOf sc view "f5" >>= (@?= Just "waiting-for")
    gatesOf sc view >>= (@?= [("f2", "f1", "signed-off"), ("f5", "f4", "waiting-for-signoff")])
    decide sc view 4 "done"
    passesUntil sc engine 120 ((== 1) <$> handedOver sc view 5)
    gatesOf sc view >>= (@?= [("f2", "f1", "signed-off"), ("f5", "f4", "signed-off")])

{- | P1: f1. P2 gated on f1: f2, f3. After f1's signoff, the owner's revision
adds f4 to P1 and gates P2 on it too: the old signoff no longer releases P2.
-}
staleSignoff :: Assertion
staleSignoff =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "stale" (valueFiles 4) True
    let
      first = planOf "Values" Brownfield [inPhase 1 "P1", inPhase 2 "P2", inPhase 3 "P2"] [needs 2 1 HumanAcceptance]
      revised = first {planTitle = "Values, revised", planUnits = planUnits first <> [inPhase 4 "P1"], planEdges = planEdges first <> [needs 3 4 HumanAcceptance]}
    void (approveIn sc prefix view "stale" first)
    engine <- engineFor sc (fmap valueScripts [1 .. 4])
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    decide sc view 1 "done"
    void (approveIn sc prefix view "stale-revised" revised)
    -- f4 runs; nothing of P2 starts on f1's signoff alone.
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    passes sc engine 3
    traverse (handedOver sc view) [2, 3, 4] >>= (@?= [0, 0, 1])
    traverse (waitingOf sc view) ["f2", "f3"] >>= (@?= [Just "waiting-for", Just "waiting-for"])
    gatesOf sc view >>= (@?= [("f2", "f1", "signed-off"), ("f3", "f4", "waiting-for-signoff")])
    decide sc view 4 "done"
    passesUntil sc engine 200 ((== 2) <$> acceptedCount sc)
    traverse (handedOver sc view) [2, 3] >>= (@?= [1, 1])

{- | P1: f1. P2 gated on f1: f2, f3. f1 is accepted; the owner's revision
changes f1, so its acceptance stops counting: it cannot be signed off, and P2
stays held until f1 is redone and signed off.
-}
invalidatedAuthority :: Assertion
invalidatedAuthority =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "invalid" (valueFiles 3) True
    let
      first = planOf "Values" Brownfield [inPhase 1 "P1", inPhase 2 "P2", inPhase 3 "P2"] [needs 2 1 HumanAcceptance]
      changed = first {planTitle = "Values, f1 changed", planUnits = [(inPhase 1 "P1") {unitRisk = RiskNormal}, inPhase 2 "P2", inPhase 3 "P2"]}
    void (approveIn sc prefix view "invalid" first)
    engine <- engineFor sc (fmap valueScripts [1, 2, 3])
    passesUntil sc engine 60 ((== 1) <$> acceptedCount sc)
    void (approveIn sc prefix view "invalid-changed" changed)
    decideOn sc view 1 "done" >>= (@?= Left "acceptance-invalidated") . fmap (const ())
    passes sc engine 3
    traverse (handedOver sc view) [2, 3] >>= (@?= [0, 0])
    personAdmits sc view 3 >>= (@?= Left "task-waiting")
    gatesOf sc view >>= (@?= [("f2", "f1", "waiting-for-signoff")])
    -- Redone (rejected, handed over again, accepted) and signed off: then P2 runs.
    decide sc view 1 "not-done"
    personAdmits sc view 1 >>= (@?= Right ())
    passesUntil sc engine 80 ((== 1) <$> acceptedCount sc)
    traverse (handedOver sc view) [2, 3] >>= (@?= [0, 0])
    decide sc view 1 "done"
    passesUntil sc engine 200 ((== 2) <$> acceptedCount sc)
    traverse (handedOver sc view) [2, 3] >>= (@?= [1, 1])

-- | P1: f1. P2 gated on f1: f2, f3 (no edge). A Planner draft moving f3 to P1, or to an ungated P3, is refused.
movedOut :: Assertion
movedOut =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "moved" (valueFiles 3) True
    let
      gated = planOf "Values" Brownfield [inPhase 1 "P1", inPhase 2 "P2", inPhase 3 "P2"] [needs 2 1 HumanAcceptance]
      prd = "# Values\n\nThree values; the second phase signed off after the first.\n"
    void (approveIn sc prefix view "moved" gated)
    plannerDrafts sc view prd gated {planTitle = "into-P1", planUnits = [inPhase 1 "P1", inPhase 2 "P2", inPhase 3 "P1"]} >>= (@?= [DraftRefused ["human-gate-removed"]])
    plannerDrafts sc view prd gated {planTitle = "into-P3", planUnits = [inPhase 1 "P1", inPhase 2 "P2", inPhase 3 "P3"]} >>= (@?= [DraftRefused ["human-gate-removed"]])
    count sc "lockstep_plan_revisions" >>= (@?= 1)
    -- Adding a unit to the gated phase is allowed: it is held like the others.
    plannerDrafts sc view prd (gated {planTitle = "added", planUnits = planUnits gated <> [inPhase 4 "P2"]}) >>= (@?= [DraftProposed 2])

{- | Two phases each gated on a unit of the other, and a gate whose
prerequisite needs a unit of its own gated phase: neither could ever open.
-}
gateCycles :: Assertion
gateCycles =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "cycle" (valueFiles 4) True
    let
      mutual = planOf "Mutual" Brownfield [inPhase 1 "P1", inPhase 3 "P1", inPhase 2 "P2", inPhase 4 "P2"] [needs 2 1 HumanAcceptance, needs 3 4 HumanAcceptance]
      selfHeld = planOf "Self-held" Brownfield [inPhase 1 "P1", inPhase 2 "P2", inPhase 3 "P2"] [needs 2 1 HumanAcceptance, needs 1 3 Technical]
      prd = "# Values\n\nFour values.\n"
    proposeIn sc prefix view "mutual" mutual >>= (@?= Left (ProposalRefusal "invalid-plan" ["gate-cycle"])) . fmap (const ())
    proposeIn sc prefix view "self-held" selfHeld >>= (@?= Left (ProposalRefusal "invalid-plan" ["gate-cycle"])) . fmap (const ())
    count sc "lockstep_plan_revisions" >>= (@?= 0)
    plannerDrafts sc view prd mutual >>= (@?= [DraftRefused ["gate-cycle"]])
    count sc "lockstep_plan_revisions" >>= (@?= 0)
