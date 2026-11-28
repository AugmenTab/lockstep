{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 8C (F-U8B-3): the genuine positive product admission, on
the real Mac, model-free. Run by @scripts/capsule/u8c-admission@ (D-11 V21)
in the dev container as the owner's uid, with the D-11 run's REAL helper
(version 2: boundary-user execution, the installed runtime, the disposable
D-11 capsules) serving the runner channel at its own path, and this process's
environment exactly as @scripts/service@ gives the deployed service in
unattended mode (@LOCKSTEP_UNATTENDED_HELPER_STATE@, @..._TRANSPORT=runner@,
@..._CONFIG=sha256:…@).

1. The Supervisor's own boundary check ('boundaryFromEnvironment') proceeds.
2. A harmless, bounded, scripted engineering task (make @f1.value()@ return 1,
   red first) runs through the real scheduler, engine and PostgreSQL, every
   pass attested through the helper ('engineOnceAttested' with
   'boundaryFromEnvironment'), every role run and check in the capsules, to
   acceptance; no pass is held.
3. Through the same path, a helper serving another configuration holds the
   next pass (@host-boundary-lost helper-identity-mismatch@) and nothing new
   starts.

Every pass's report goes to @LOCKSTEP_U8C_EVIDENCE/passes.txt@; the counts to
@counts.txt@; the verdict to @verdict.txt@ (written last).
-}
module Main
  ( main
  ) where

import Control.Concurrent (threadDelay)
import Data.ByteString qualified as BS
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.IO qualified as TIO
import Flipstone.Prelude
import System.Environment (lookupEnv, setEnv)
import Test.Tasty (defaultMain, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Application.Engine (Engine (..))
import Lockstep.Application.EngineWorker (PassFailure (..), boundaryFromEnvironment, engineOnceAttested)
import Lockstep.Effects.HelperRunner (openRunnerChannel)
import Lockstep.Effects.Roles (Adapter (..), Workspace (..), helperRunner, scriptedAdapter)
import Lockstep.Kernel.HostBoundary (BoundaryDecision (..))
import Lockstep.Kernel.Plan (PlanMode (..))
import Lockstep.Support.Scheduling (Scenario (..), acceptedCount, approveIn, count, folders, planOf, projectWith, scriptsOf, valueFiles, valueScripts, valueUnit, withScenario)

main :: IO ()
main =
  defaultMain $
    testGroup
      "U8C F-U8B-3 the Supervisor's positive admission through the real helper, in the real capsules (scripted roles, no provider)"
      [testCase "admitted through the helper, a scripted task runs to acceptance; another configuration holds" admission]

admission :: IO ()
admission = do
  runnerDir <- lookupEnv "LOCKSTEP_U8C_RUNNER_DIR" >>= maybe (assertFailure "NOT_RUN: no LOCKSTEP_U8C_RUNNER_DIR (run scripts/capsule/u8c-admission)") pure
  out <- lookupEnv "LOCKSTEP_U8C_EVIDENCE" >>= maybe (assertFailure "NOT_RUN: no LOCKSTEP_U8C_EVIDENCE") pure
  config <- lookupEnv "LOCKSTEP_HOST_BOUNDARY_CONFIG" >>= maybe (assertFailure "the production configuration is not in the environment") pure
  transport <- lookupEnv "LOCKSTEP_HOST_BOUNDARY_TRANSPORT"
  transport @?= Just "runner"
  let
    note file line = TIO.appendFile (out <> "/" <> file) (line <> "\n")
  -- 1 the Supervisor's own check, as the deployed service makes it
  first <- boundaryFromEnvironment
  note "passes.txt" ("boundary-check " <> T.pack (show first))
  assertBool ("the Supervisor's boundary check did not proceed: " <> show first) (first == Proceed)
  channel <- openRunnerChannel runnerDir >>= either (\code -> assertFailure ("the runner channel: " <> T.unpack code)) pure
  withScenario $ \sc -> do
    (view, _) <- projectWith sc "test-u8c-live-" "admitted" (valueFiles 1) True
    void (approveIn sc "test-u8c-live-" view "admitted" (planOf "Values" Brownfield [valueUnit 1] []))
    let
      table = [valueScripts 1]
      adapter role n =
        Adapter
          { adapterName = "scripted-by-title"
          , adapterPrepare = \workspace -> do
              context <- TE.decodeUtf8 <$> BS.readFile (workspaceInput workspace <> "/context.json")
              let
                chosen = L.find ((`T.isInfixOf` context) . fst) table >>= \(_, s) -> L.lookup n (L.zip [0 ..] (scriptsOf s role))
              adapterPrepare (scriptedAdapter "scripts/runner/scripted-role" (TE.encodeUtf8 ("{\"steps\":[" <> fromMaybe "" chosen <> "]}"))) workspace
          }
      engine = Engine (helperRunner channel) (\role n -> Just (adapter role n))
      pass = engineOnceAttested (scRuntime sc) engine (folders sc) boundaryFromEnvironment
      heldIn = L.any (\(name, r) -> name == "host boundary" && either (const True) (const False) r)
      loop :: Int -> Bool -> IO Bool
      loop n anyHeld = do
        done <- (== 1) <$> acceptedCount sc
        if done || n <= 0
          then pure anyHeld
          else do
            reports <- pass
            note "passes.txt" (T.pack (show reports))
            threadDelay 1000000
            loop (n - 1) (anyHeld || heldIn reports)
    -- 2 the positive admission begins: passes until the task's first role runs have happened, never held
    let
      started :: Int -> Bool -> IO Bool
      started n anyHeld = do
        inv <- count sc "lockstep_invocations"
        if inv >= 2 || n <= 0
          then pure anyHeld
          else do
            reports <- pass
            note "passes.txt" (T.pack (show reports))
            threadDelay 1000000
            started (n - 1) (anyHeld || heldIn reports)
    heldEarly <- started 60 False
    midway <- count sc "lockstep_invocations"
    assertBool "the task did not start through the helper" (midway >= 2)
    acceptedCount sc >>= (@?= 0)
    -- 3 (review P1) WHILE the task is pending, the same path with a helper serving another configuration: held, twice,
    -- and nothing new runs
    setEnv "LOCKSTEP_HOST_BOUNDARY_CONFIG" ("sha256:" <> L.replicate 64 '0')
    held <- traverse (const pass) [1 :: Int, 2]
    setEnv "LOCKSTEP_HOST_BOUNDARY_CONFIG" config
    note "passes.txt" ("mismatch " <> T.pack (show held))
    assertBool ("another configuration did not hold: " <> show held) (L.all ((("host boundary", Left (PassRefused "host-boundary-lost helper-identity-mismatch")) `L.elem`)) held)
    count sc "lockstep_invocations" >>= (@?= midway)
    acceptedCount sc >>= (@?= 0)
    -- 4 the configured helper again: the task runs on to acceptance, never held
    heldLate <- loop 400 False
    accepted <- acceptedCount sc
    invocations <- count sc "lockstep_invocations"
    note "counts.txt" ("accepted " <> T.pack (show accepted) <> "\ninvocations-before-mismatch " <> T.pack (show midway) <> "\ninvocations " <> T.pack (show invocations) <> "\nheld-during-admission " <> T.pack (show (heldEarly || heldLate)))
    assertBool "a pass was held during the positive admission" (not (heldEarly || heldLate))
    accepted @?= 1
    assertBool "no invocation after the mismatch" (invocations > midway)
    note "verdict.txt" "u8c-admission: PASS (admitted through the helper; held for another configuration while pending, nothing ran; then accepted)"
