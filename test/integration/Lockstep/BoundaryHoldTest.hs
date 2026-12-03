{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 3 §5.3 (P6.10c, nonprivileged part): the Supervisor's
periodic host-boundary re-attestation, through the real scheduler, engine,
Git and PostgreSQL with scripted roles. The attestation is the real
'Lockstep.Effects.HostBoundary.attest' running a stand-in script whose verdict
the test switches (model-free; this is not D-11). Where the boundary is
required: a pass that cannot show it hands nothing over and starts nothing; a
boundary lost while a fix is under way holds it at its stage boundary (no
further record, no role) until the boundary is shown again, then it goes on;
an attestation that cannot run holds as unverified.
-}
module Lockstep.BoundaryHoldTest
  ( tests
  ) where

import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import System.Directory (Permissions, createDirectoryIfMissing, emptyPermissions, setOwnerExecutable, setOwnerReadable, setOwnerWritable, setPermissions)
import System.IO (FilePath, writeFile)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, testCase, (@?=))
import Text.Show (show)

import Lockstep.Application.EngineWorker (PassFailure (..), engineOnceAttested)
import Lockstep.Effects.HostBoundary (attest)
import Lockstep.Kernel.HostBoundary (BoundaryDecision, BoundaryMode (..), boundaryDecision)
import Lockstep.Kernel.Plan (EdgeKind (..), PlanEdge (..), PlanMode (..))
import Lockstep.Support.Scheduling (Scenario (..), acceptedCount, approveIn, count, engineFor, folders, k, planOf, projectWith, valueFiles, valueScripts, valueUnit, withScenario)

tests :: TestTree
tests =
  testGroup
    "U3 §5.3 host-boundary re-attestation at execution boundaries (real Git, processes, PostgreSQL; scripted roles; stand-in attestation)"
    [ testCase "a required boundary that is not shown: nothing is handed over or started, and the pass says why" refusesNewWork
    , testCase "a boundary lost while a fix is under way holds it at its stage boundary; shown again, it goes on to acceptance" holdsAndResumes
    , testCase "an attestation that cannot run holds the work as unverified (fail closed)" unverifiedHolds
    ]

prefix :: T.Text
prefix =
  "test-boundary-hold-"

-- | A stand-in attestation: prints PASS, or FAIL with the code written in DIR/verdict.
standIn :: Scenario -> IO (FilePath, FilePath)
standIn sc = do
  let
    script = scTmp sc <> "/attest"
    state = scTmp sc <> "/hstate"
  writeFile
    script
    "#!/bin/sh\nv=$(cat \"$2/verdict\" 2>/dev/null)\nif [ \"$v\" = PASS ]; then echo 'PASS host-boundary-effective'; exit 0; fi\necho \"FAIL host-boundary-effective: ${v:-boundary-expected-missing}: stand-in\"\nexit 1\n"
  setPermissions script executable
  pure (script, state)
 where
  executable :: Permissions
  executable = setOwnerExecutable True (setOwnerWritable True (setOwnerReadable True emptyPermissions))

verdict :: FilePath -> String -> IO ()
verdict state =
  writeFile (state <> "/verdict")

boundaryOf :: FilePath -> FilePath -> IO BoundaryDecision
boundaryOf script state =
  boundaryDecision BoundaryRequired <$> attest script "/" state

held :: T.Text -> [(T.Text, Either PassFailure T.Text)] -> Bool
held code =
  L.elem (T.pack "host boundary", Left (PassRefused code))

records :: Scenario -> IO Int
records sc =
  count sc "lockstep_transaction_records"

refusesNewWork :: Assertion
refusesNewWork =
  withScenario $ \sc -> do
    (script, state) <- standIn sc
    createDirectoryIn state
    verdict state "anchor-absent"
    (view, _) <- projectWith sc prefix "refused" (valueFiles 1) True
    void (approveIn sc prefix view "refused" (planOf "Values" Brownfield [valueUnit 1] []))
    engine <- engineFor sc [valueScripts 1]
    reports <- traverse (const (engineOnceAttested (scRuntime sc) engine (folders sc) (boundaryOf script state))) [1 :: Int, 2, 3]
    assertBool ("a pass did not say why it held: " <> show reports) (L.all (held "host-boundary-lost anchor-absent") reports)
    count sc "lockstep_bug_admissions" >>= (@?= 0)
    count sc "lockstep_transactions" >>= (@?= 0)
    count sc "lockstep_invocations" >>= (@?= 0)

holdsAndResumes :: Assertion
holdsAndResumes =
  withScenario $ \sc -> do
    (script, state) <- standIn sc
    createDirectoryIn state
    verdict state "PASS"
    (view, _) <- projectWith sc prefix "held" (valueFiles 2) True
    void (approveIn sc prefix view "held" (planOf "Values" Brownfield [valueUnit 1, valueUnit 2] [PlanEdge (k "f2") (k "f1") Technical]))
    engine <- engineFor sc (fmap valueScripts [1, 2])
    let
      pass = engineOnceAttested (scRuntime sc) engine (folders sc) (boundaryOf script state)
    -- Shown: f1 is handed over, started and makes progress.
    traverse_ (const pass) [1 :: Int, 2, 3]
    acceptedCount sc >>= (@?= 0)
    under <- records sc
    assertBool "f1 made no progress while the boundary was shown" (under > 0)
    invocations <- count sc "lockstep_invocations"
    -- Lost: f1 is held where it is; nothing new starts.
    verdict state "anchor-altered"
    reports <- traverse (const pass) [1 :: Int, 2, 3, 4]
    assertBool "a held pass did not say why" (L.all (held "host-boundary-lost anchor-altered") reports)
    records sc >>= (@?= under)
    count sc "lockstep_invocations" >>= (@?= invocations)
    count sc "lockstep_invocations WHERE finished_at IS NULL" >>= (@?= 0)
    count sc "lockstep_bug_admissions" >>= (@?= 1)
    -- Shown again: it goes on, and f2 after it.
    verdict state "PASS"
    let
      until' n = do
        a <- acceptedCount sc
        if a == 2 || n == (0 :: Int) then pure () else pass >> until' (n - 1)
    until' 120
    acceptedCount sc >>= (@?= 2)

unverifiedHolds :: Assertion
unverifiedHolds =
  withScenario $ \sc -> do
    (view, _) <- projectWith sc prefix "unverified" (valueFiles 1) True
    void (approveIn sc prefix view "unverified" (planOf "Values" Brownfield [valueUnit 1] []))
    engine <- engineFor sc [valueScripts 1]
    reports <- engineOnceAttested (scRuntime sc) engine (folders sc) (boundaryOf (scTmp sc <> "/no-such-attestation") (scTmp sc))
    assertBool "an attestation that cannot run did not hold" (held "host-boundary-lost unverified" reports)
    count sc "lockstep_bug_admissions" >>= (@?= 0)

createDirectoryIn :: FilePath -> IO ()
createDirectoryIn =
  createDirectoryIfMissing True
