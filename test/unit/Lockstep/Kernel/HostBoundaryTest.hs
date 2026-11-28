{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 3 §5.3: the Supervisor's host-boundary decision. Required
and shown: proceed. Required and refused, unverified or unreadable: hold, with
the code. Not required (attended): proceed. Only a PASS line with exit 0
passes; a WARN, a mangled line or a mismatched exit status never does.
-}
module Lockstep.Kernel.HostBoundaryTest
  ( tests
  ) where

import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.IO qualified as TIO
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Read (readMaybe)
import Text.Show (show)

import Lockstep.Kernel.HostBoundary (Attestation (..), BoundaryDecision (..), BoundaryMode (..), boundaryDecision, parseAttestation)

tests :: TestTree
tests =
  testGroup
    "U3 §5.3 the host-boundary decision at execution boundaries"
    [ testCase "required: a pass proceeds; a refusal or an unverified check holds, with its code" $ do
        boundaryDecision BoundaryRequired AttestationPassed @?= Proceed
        boundaryDecision BoundaryRequired (AttestationFailed "anchor-altered") @?= HoldAtSafeBoundary "host-boundary-lost anchor-altered"
        boundaryDecision BoundaryRequired AttestationUnverified @?= HoldAtSafeBoundary "host-boundary-lost unverified"
    , testCase "not required (attended): nothing is held" $
        traverse_ (\a -> boundaryDecision BoundaryNotRequired a @?= Proceed) [AttestationPassed, AttestationFailed "pf-disabled", AttestationUnverified]
    , testCase "only PASS with exit 0 passes; FAIL gives its code; anything else is unverified" $ do
        parseAttestation 0 "PASS host-boundary-effective\n" @?= AttestationPassed
        parseAttestation 1 "FAIL host-boundary-effective: anchor-absent: the anchor has no rules\n" @?= AttestationFailed "anchor-absent"
        parseAttestation 1 "PASS host-boundary-effective\n" @?= AttestationUnverified
        parseAttestation 0 "FAIL host-boundary-effective: anchor-absent: x\n" @?= AttestationUnverified
        parseAttestation 0 "WARN host-boundary-effective: pf-disabled: x (an unattended run would not start)\n" @?= AttestationUnverified
        parseAttestation 0 "" @?= AttestationUnverified
        parseAttestation 1 "FAIL host-boundary-effective: Anchor Absent: x\n" @?= AttestationUnverified
        parseAttestation 0 "PASS host-boundary\n" @?= AttestationUnverified
    , testCase "U8B R5: the shared case table (the preflight's and the helper's decider is held to the same rows)" sharedTable
    ]

{- | Update 8B (R5): every row of test/fixtures/host-boundary/attestation-decisions.txt
(EXIT|OUTPUT|DECISION) gives its decision here; scripts/lib/check-r5-admission
holds boundary-lib's bl_attestation_decision to the same rows.
-}
sharedTable :: Assertion
sharedTable = do
  content <- TIO.readFile "test/fixtures/host-boundary/attestation-decisions.txt"
  let
    rows = L.filter (\l -> not (T.null (T.strip l)) && not (T.isPrefixOf "#" l)) (T.lines content)
  assertBool ("the shared table has only " <> show (L.length rows) <> " rows") (L.length rows >= 20)
  traverse_ checkRow rows
 where
  checkRow row =
    case T.splitOn "|" row of
      [exitText, output, want]
        | Just status <- readMaybe (T.unpack exitText) ->
            (row, decision (parseAttestation status (T.replace "\\n" "\n" output))) @?= (row, want)
      _ -> assertFailure ("a malformed row in the shared table: " <> T.unpack row)
  decision a =
    case a of
      AttestationPassed -> "pass"
      AttestationFailed code -> "fail " <> code
      AttestationUnverified -> "unverified"
