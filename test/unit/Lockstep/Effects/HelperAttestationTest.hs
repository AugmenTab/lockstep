{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 8C (review R1): the Supervisor's attestation request over
the runner channel and what the helper's signed answer shows. The request's
MAC was computed independently with @openssl dgst -sha256 -mac HMAC -macopt
hexkey:…@ over the exact body. Every answer that is not a fresh, matching
pass is never a pass.
-}
module Lockstep.Effects.HelperAttestationTest
  ( tests
  ) where

import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BS8
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertFailure, testCase, (@?=))

import Lockstep.Effects.HelperRunner (AttestExchange (..))
import Lockstep.Effects.HostBoundary (helperAttestation)
import Lockstep.Foundation.ControlProtocol (ChannelKey, parseChannelKey, parseRequestId)
import Lockstep.Foundation.RunnerProtocol (RunnerOp (..), RunnerRequest (..), RunnerResult (..), encodeRunnerRequest, runnerOpName)
import Lockstep.Kernel.HostBoundary (Attestation (..))

tests :: TestTree
tests =
  testGroup
    "U8C R1 the Supervisor's attestation over the runner channel"
    [ testCase "an attestation request is the helper's seven lines, a challenge and no argument vector, signed" requestBytes
    , testCase "the operation is attest-boundary" (runnerOpName AttestOp @?= "attest-boundary")
    , testCase "a fresh pass for this configuration passes" passes
    , testCase "a refusal gives its code, whatever the identity" refusals
    , testCase "a pass from another configuration is helper-identity-mismatch" mismatched
    , testCase "wrong operation, outcome or challenge, stale or reordered times, or an unknown decision: unverified" unverified
    ]

keyOf :: IO ChannelKey
keyOf =
  maybe (assertFailure "the test key does not parse") pure (parseChannelKey "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff")

requestBytes :: IO ()
requestBytes = do
  key <- keyOf
  rid <- maybe (assertFailure "the test request id does not parse") pure (parseRequestId "0123456789abcdef0123456789abcdef")
  encodeRunnerRequest
    key
    RunnerRequest
      { runnerRequestId = rid
      , runnerIssued = 1700000000
      , runnerOp = AttestOp
      , runnerRun = "fedcba9876543210fedcba9876543210"
      , runnerArgvDigest = Nothing
      }
    @?= body <> "mac eacfd8cfc528cb80cff54c1ee49fbc9aa90addcd3d72951e576e4a6a09fcaf65\n"
 where
  body :: BS.ByteString
  body =
    BS8.pack $
      "lockstep-runner-request 1\n"
        <> "id 0123456789abcdef0123456789abcdef\n"
        <> "issued 1700000000\n"
        <> "op attest-boundary\n"
        <> "expect attest-fedcba9876543210fedcba9876543210\n"
        <> "argv none\n"

digest :: T.Text
digest =
  T.replicate 64 "a"

challenge :: T.Text
challenge =
  "fedcba9876543210fedcba9876543210"

-- | The helper's answer for this challenge, asked between 1000 and 1003.
answer :: [(T.Text, T.Text)] -> RunnerResult
answer fields =
  RunnerResult
    { runnerResultId = "0123456789abcdef0123456789abcdef"
    , runnerResultOp = "attest-boundary"
    , runnerOutcome = "ok"
    , runnerReason = "-"
    , runnerStarted = 1001
    , runnerFinished = 1002
    , runnerFields = fields
    }

base :: T.Text -> [(T.Text, T.Text)]
base decision =
  [("challenge", challenge), ("decision", decision), ("config-sha256", digest), ("rules-sha256", digest), ("runtime-release", digest), ("boundary-uid", "401")]

decided :: RunnerResult -> Attestation
decided r =
  helperAttestation digest 1000 1003 (AttestExchange challenge r)

passes :: IO ()
passes =
  decided (answer (base "pass")) @?= AttestationPassed

refusals :: IO ()
refusals = do
  decided (answer (base "fail anchor-absent")) @?= AttestationFailed "anchor-absent"
  decided (answer (base "fail capsule-boundary-refused")) @?= AttestationFailed "capsule-boundary-refused"
  decided (answer (base "fail capsule-boundary-unconfigured")) @?= AttestationFailed "capsule-boundary-unconfigured"
  decided (answer (replaceField "config-sha256" "-" (base "fail capsule-mode-unavailable"))) @?= AttestationFailed "capsule-mode-unavailable"

mismatched :: IO ()
mismatched = do
  decided (answer (replaceField "config-sha256" (T.replicate 64 "b") (base "pass"))) @?= AttestationFailed "helper-identity-mismatch"
  decided (answer (replaceField "config-sha256" "-" (base "pass"))) @?= AttestationFailed "helper-identity-mismatch"
  decided (answer (L.filter ((/= "config-sha256") . fst) (base "pass"))) @?= AttestationFailed "helper-identity-mismatch"

unverified :: IO ()
unverified = do
  let
    ok = answer (base "pass")
  decided ok {runnerResultOp = "run-write"} @?= AttestationUnverified
  decided ok {runnerOutcome = "refused", runnerReason = "stale"} @?= AttestationUnverified
  decided (answer (replaceField "challenge" (T.replicate 32 "0") (base "pass"))) @?= AttestationUnverified
  decided (answer (L.filter ((/= "challenge") . fst) (base "pass"))) @?= AttestationUnverified
  -- An answer older than the request (a replayed answer) or from the future, or with its times reversed.
  decided ok {runnerStarted = 900, runnerFinished = 901} @?= AttestationUnverified
  decided ok {runnerStarted = 1001, runnerFinished = 1100} @?= AttestationUnverified
  decided ok {runnerStarted = 1002, runnerFinished = 1001} @?= AttestationUnverified
  decided (answer (base "unverified")) @?= AttestationUnverified
  decided (answer (base "PASS")) @?= AttestationUnverified
  decided (answer (base "fail ")) @?= AttestationUnverified
  decided (answer (base "fail Anchor-Absent")) @?= AttestationUnverified
  decided (answer (base ("fail " <> T.replicate 65 "a"))) @?= AttestationUnverified
  decided (answer (L.filter ((/= "decision") . fst) (base "pass"))) @?= AttestationUnverified

replaceField :: T.Text -> T.Text -> [(T.Text, T.Text)] -> [(T.Text, T.Text)]
replaceField name value =
  fmap (\(n, v) -> if n == name then (n, value) else (n, v))
