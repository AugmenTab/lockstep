{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 3 §5.3: the Supervisor's host-boundary decision. Required
and shown: proceed. Required and refused, unverified or unreadable: hold, with
the code. Not required (attended): proceed. Only a PASS line with exit 0
passes; a WARN, a mangled line or a mismatched exit status never does.
-}
module Lockstep.Kernel.HostBoundaryTest
  ( tests
  ) where

import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (testCase, (@?=))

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
    ]
