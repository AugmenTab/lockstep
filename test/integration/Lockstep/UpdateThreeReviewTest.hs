{-# LANGUAGE OverloadedStrings #-}

{- | The independent review of Update 3 (R-U3; docs/gates/P6-U3/review.md),
against real PostgreSQL, Git and processes with scripted roles and a counting
stand-in attestation (it passes its first N checks, then refuses), so the
boundary can be lost in the middle of a pass. R-U3-5: a boundary lost after
the pass began holds a plan draft (a role invocation) that would otherwise
run. R-U3-9: a boundary lost between the pass's first check and a fix's step
holds that step. R-U3-10: an ancestor rejected while its descendant is under
way, with the descendant's scripts available: it is never accepted.
-}
module Lockstep.UpdateThreeReviewTest
  ( tests
  ) where

import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import System.Directory (Permissions, createDirectoryIfMissing, emptyPermissions, setOwnerExecutable, setOwnerReadable, setOwnerWritable, setPermissions)
import System.IO (writeFile)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Application.Conversation (Channel (..), Sender (..))
import Lockstep.Application.Engine (Engine (..), TransactionView (..), decideCompletion)
import Lockstep.Application.EngineWorker (PassFailure (..), engineOnceAttested, engineOnceWith)
import Lockstep.Application.PlanDocument (encodePlanDocument)
import Lockstep.Application.Plans (requestDraft)
import Lockstep.Application.Profiles (sha256Hasher)
import Lockstep.Application.Projects (ProjectView (..))
import Lockstep.Application.Tasks (TaskView (..))
import Lockstep.Effects.HostBoundary (attest)
import Lockstep.Effects.Process (newCancel)
import Lockstep.Effects.Roles (directRunner, scriptedAdapter)
import Lockstep.Kernel.HostBoundary (BoundaryDecision, BoundaryMode (..), boundaryDecision)
import Lockstep.Kernel.Plan (EdgeKind (..), PlanDocument (..), PlanEdge (..), PlanMode (..), PlanSource (..))
import Lockstep.Kernel.Profile (Hasher (..), contentDigestText)
import Lockstep.Kernel.Roles (Role (..))
import Lockstep.Support.Scheduling (Scenario (..), accepted, acceptedCount, approveIn, count, engineFor, fixOfTask, folders, idemWith, k, passesUntil, planOf, projectWith, ready, tasksOf, valueFiles, valueScripts, valueTitle, valueUnit, withScenario)

tests :: TestTree
tests =
  testGroup
    "R-U3 the review of Update 3 (real Git, processes, PostgreSQL; scripted roles; counting stand-in attestation)"
    [ testCase "a boundary lost after the pass began holds a plan draft that would otherwise run; shown again, it runs (R-U3-5)" draftHeld
    , testCase "a boundary lost between the pass's first check and a fix's step holds that step (R-U3-9)" stepHeld
    , testCase "an ancestor rejected while its descendant is under way, scripts available: the descendant is never accepted (R-U3-10)" rejectionWithScripts
    ]

prefix :: T.Text
prefix =
  "test-update3-review-"

-- | A stand-in attestation that passes its first LIMIT checks (DIR/limit), counting in DIR/n, then refuses.
counting :: Scenario -> Int -> IO (IO BoundaryDecision, Int -> IO ())
counting sc limit = do
  let
    script = scTmp sc <> "/attest-counting"
    state = scTmp sc <> "/hstate-counting"
    setLimit n = writeFile (state <> "/limit") (show n) >> writeFile (state <> "/n") "0"
  createDirectoryIfMissing True state
  writeFile
    script
    "#!/bin/sh\nn=$(cat \"$2/n\")\nn=$((n + 1))\necho \"$n\" > \"$2/n\"\nif [ \"$n\" -le \"$(cat \"$2/limit\")\" ]; then echo 'PASS host-boundary-effective'; exit 0; fi\necho 'FAIL host-boundary-effective: anchor-altered: stand-in'\nexit 1\n"
  setPermissions script executable
  setLimit limit
  pure (boundaryDecision BoundaryRequired <$> attest script "/" state, setLimit)
 where
  executable :: Permissions
  executable = setOwnerExecutable True (setOwnerWritable True (setOwnerReadable True emptyPermissions))

held :: [(T.Text, Either PassFailure T.Text)] -> Bool
held =
  L.elem (T.pack "host boundary", Left (PassRefused "host-boundary-lost anchor-altered"))

draftHeld :: Assertion
draftHeld =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "draft" (valueFiles 1) False
    let
      prd = "# Values\n\nOne value.\n"
      sha text = case sha256Hasher of Hasher f -> contentDigestText (f text)
      plan = (planOf "Values" Brownfield [valueUnit 1] []) {planSources = [PlanSource "prd" (sha prd)]}
      answer = "{\"result\":{\"kind\":\"plan\",\"plan\":" <> encodePlanDocument plan <> "}}"
    dk <- idemWith prefix "draft"
    _ <- accepted (ready (requestDraft (scRuntime sc) dk (projectId view) "owner-session" prd Nothing))
    cancel <- newCancel
    runner <- directRunner cancel (scTmp sc <> "/work")
    let
      planner = Engine runner (\role _ -> if role == Planner then Just (scriptedAdapter "scripts/runner/scripted-role" (TE.encodeUtf8 ("{\"steps\":[" <> answer <> "]}"))) else Nothing)
    -- The pass's first check and the check before clarifications pass; the boundary is lost before the draft.
    (boundary, setLimit) <- counting sc 2
    reports <- engineOnceAttested (scRuntime sc) planner (folders sc) boundary
    count sc "lockstep_plan_revisions" >>= (@?= 0)
    count sc "lockstep_plan_drafts WHERE finished_at IS NULL" >>= (@?= 1)
    assertBool ("the draft ran or the pass did not say why: " <> show reports) (L.null [r | r@(w, _) <- reports, "draft " `T.isPrefixOf` w])
    -- Shown again: the draft runs.
    setLimit 100
    void (engineOnceAttested (scRuntime sc) planner (folders sc) boundary)
    count sc "lockstep_plan_revisions" >>= (@?= 1)

stepHeld :: Assertion
stepHeld =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "step" (valueFiles 1) True
    void (approveIn sc prefix view "step" (planOf "Values" Brownfield [valueUnit 1] []))
    engine <- engineFor sc [valueScripts 1]
    (boundary, setLimit) <- counting sc 100
    -- Shown: f1 is handed over and started.
    void (engineOnceAttested (scRuntime sc) engine (folders sc) boundary)
    before <- count sc "lockstep_transaction_records"
    assertBool "f1 did not start" (before > 0)
    -- The pass's first check passes; the check before f1's step refuses.
    setLimit 1
    reports <- engineOnceAttested (scRuntime sc) engine (folders sc) boundary
    assertBool ("the step was not held: " <> show reports) (held reports)
    count sc "lockstep_transaction_records" >>= (@?= before)

rejectionWithScripts :: Assertion
rejectionWithScripts =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "rejection" (valueFiles 2) True
    void (approveIn sc prefix view "rejection" (planOf "Values" Brownfield [valueUnit 1, valueUnit 2] [PlanEdge (k "f2") (k "f1") Technical]))
    engine <- engineFor sc (fmap valueScripts [1, 2])
    -- f1 accepted; f2 handed over and started on it, not yet accepted.
    passesUntil sc engine 80 ((\a t -> a == 1 && t == 2) <$> acceptedCount sc <*> count sc "lockstep_transactions")
    acceptedCount sc >>= (@?= 1)
    ts <- tasksOf sc view
    t1 <- maybe (assertFailure "no f1 task") pure (L.find ((== valueTitle 1) . taskTitle) ts)
    f1 <- fixOfTask sc (taskId t1)
    void (accepted (ready (decideCompletion (scRuntime sc) (viewId f1) (SenderHuman ApplicationChannel) "not-done")))
    -- f2 has its scripts, and many passes: it is halted for the rejection and never accepted.
    passesUntil sc engine 40 ((== 1) <$> count sc "lockstep_transactions WHERE halt_code = 'ancestor-rejected'")
    traverse_ (const (engineOnceWith (scRuntime sc) engine (folders sc))) [1 :: Int .. 10]
    count sc "lockstep_transactions WHERE state = 'accepted'" >>= (@?= 0)
