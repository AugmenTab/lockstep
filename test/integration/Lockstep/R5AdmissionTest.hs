{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 8B (R5): the Supervisor takes the same host-boundary
admission decision as the preflight and the helper's per-run gate. The
attestation is the REAL @scripts/capsule/host-boundary-effective@, run by the
Supervisor's own 'Lockstep.Effects.HostBoundary.attest' over each evidence
scenario of @test/fixtures/host-boundary/r5-scenarios.txt@ (built by
@scripts/lib/r5-scenario@; @scripts/lib/check-r5-admission@ holds the shell
deciders to the same table). Then, through the real scheduler, engine, Git and
PostgreSQL with scripted roles: valid evidence admits work; a policy lost after
that admission holds the next pass (no earlier pass authorizes it); restored, the
work goes on. Model-free; this is not D-11.
-}
module Lockstep.R5AdmissionTest
  ( tests
  ) where

import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.IO qualified as TIO
import Flipstone.Prelude
import System.Exit (ExitCode (..))
import System.IO (FilePath)
import System.Process qualified as Process
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Application.EngineWorker (PassFailure (..), engineOnceAttested)
import Lockstep.Effects.HostBoundary (attest)
import Lockstep.Kernel.HostBoundary (Attestation (..), BoundaryDecision, BoundaryMode (..), boundaryDecision)
import Lockstep.Kernel.Plan (PlanMode (..))
import Lockstep.Support.Scheduling (Scenario (..), acceptedCount, approveIn, count, engineFor, folders, planOf, projectWith, valueFiles, valueScripts, valueUnit, withScenario)

tests :: TestTree
tests =
  testGroup
    "U8B R5 the Supervisor's admission over the real attestation (real Git, processes, PostgreSQL; scripted roles; fixture evidence)"
    [ testCase "every evidence scenario: the Supervisor decides exactly as the shared table says" everyScenario
    , testCase "valid evidence admits work; a policy lost after admission holds the next pass; restored, it goes on" admitsThenHolds
    ]

prefix :: T.Text
prefix =
  "test-r5-admission-"

-- | Builds SCENARIO's evidence in DIR (scripts/lib/r5-scenario); fails the test if it cannot.
scenarioIn :: FilePath -> String -> IO ()
scenarioIn dir name = do
  (code, _, err) <- Process.readProcessWithExitCode "scripts/lib/r5-scenario" [name, dir] ""
  case code of
    ExitSuccess -> pure ()
    ExitFailure n -> assertFailure ("scripts/lib/r5-scenario " <> name <> " exited " <> show n <> ": " <> err)

decisionText :: Attestation -> T.Text
decisionText a =
  case a of
    AttestationPassed -> "pass"
    AttestationFailed code -> "fail " <> code
    AttestationUnverified -> "unverified"

everyScenario :: Assertion
everyScenario =
  withScenario $ \sc -> do
    content <- TIO.readFile "test/fixtures/host-boundary/r5-scenarios.txt"
    let
      rows = L.filter (\l -> not (T.null (T.strip l)) && not (T.isPrefixOf "#" l)) (T.lines content)
    assertBool "the scenario table is too short" (L.length rows >= 15)
    traverse_ (one sc) rows
 where
  one sc row =
    case T.splitOn "|" row of
      [name, want] -> do
        let
          dir = scTmp sc <> "/" <> T.unpack name
        scenarioIn dir (T.unpack name)
        got <- attest (dir <> "/attest") "/" (dir <> "/hstate")
        (name, decisionText got) @?= (name, want)
      _ -> assertFailure ("a malformed scenario row: " <> T.unpack row)

boundaryOf :: FilePath -> IO BoundaryDecision
boundaryOf dir =
  boundaryDecision BoundaryRequired <$> attest (dir <> "/attest") "/" (dir <> "/hstate")

held :: T.Text -> [(T.Text, Either PassFailure T.Text)] -> Bool
held code =
  L.elem (T.pack "host boundary", Left (PassRefused code))

admitsThenHolds :: Assertion
admitsThenHolds =
  withScenario $ \sc -> do
    let
      dir = scTmp sc <> "/evidence"
    scenarioIn dir "valid"
    (view, _) <- projectWith sc prefix "admitted" (valueFiles 1) True
    void (approveIn sc prefix view "admitted" (planOf "Values" Brownfield [valueUnit 1] []))
    engine <- engineFor sc [valueScripts 1]
    let
      pass = engineOnceAttested (scRuntime sc) engine (folders sc) (boundaryOf dir)
    -- Valid, qualified evidence: the work is handed over and started (a positive admission, not only refusals).
    first <- pass
    assertBool ("valid evidence held the pass: " <> show first) (not (L.any (\(n, _) -> n == "host boundary") first))
    traverse_ (const pass) [1 :: Int, 2]
    invocations <- count sc "lockstep_invocations"
    assertBool "valid evidence admitted no work" (invocations > 0)
    under <- count sc "lockstep_transaction_records"
    -- The child flushed after that admission: the next pass holds, nothing new starts, nothing is recorded.
    scenarioIn dir "anchor-flushed"
    reports <- traverse (const pass) [1 :: Int, 2]
    assertBool ("a lost policy did not hold the pass: " <> show reports) (L.all (held "host-boundary-lost anchor-absent") reports)
    count sc "lockstep_transaction_records" >>= (@?= under)
    count sc "lockstep_invocations" >>= (@?= invocations)
    -- lo0 re-skipped: held too, for that reason.
    scenarioIn dir "lo0-skipped"
    skipped <- pass
    assertBool "a re-skipped lo0 did not hold the pass" (held "host-boundary-lost interface-skipped" skipped)
    -- Restored: the work goes on to acceptance.
    scenarioIn dir "valid"
    let
      until' n = do
        a <- acceptedCount sc
        if a == 1 || n == (0 :: Int) then pure () else pass >> until' (n - 1)
    until' 120
    acceptedCount sc >>= (@?= 1)
