{- | Phase 6 Update 3 §5.3: runs the effective host-boundary attestation
(@scripts/capsule/host-boundary-effective --unattended@) once, finitely (10 s,
small output limits, no shell), and reads its one line
('Lockstep.Kernel.HostBoundary.parseAttestation'). A run that cannot start,
times out or prints too much is unverified, never passed.

Phase 6 Update 8C (review R1): the deployed Supervisor runs in the service
container, which cannot read the Mac's policy. There it asks the host helper
instead ('attestThroughRunner'): one signed @attest-boundary@ request over the
runner channel the service already holds the key of, answered by the helper
with the decision its own per-run gate takes (@capsule_admission_decision@ in
@scripts/capsule/helper-capsule.sh@), signed with the same key and bound to the
request's id, a fresh challenge, the time it was asked and the owner's capsule
configuration. Anything else (no helper, no answer in time, a forged, stale,
replayed, oversized, malformed or mismatched answer) is never a pass. The
request carries no command, names no run and starts nothing.
-}
module Lockstep.Effects.HostBoundary
  ( attest
  , attestThroughRunner
  , helperAttestation
  , attestWaitTicks
  ) where

import Control.Exception (SomeException, try)
import Data.Char qualified as Char
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Time.Clock.POSIX (getPOSIXTime)
import Flipstone.Prelude
import System.IO (FilePath)
import System.Timeout (timeout)

import Lockstep.Effects.HelperRunner (AttestExchange (..), openRunnerChannel, requestAttestation)
import Lockstep.Effects.Process (RunResult (..), newCancel, runDirect)
import Lockstep.Foundation.RunnerProtocol (RunnerOp (AttestOp), RunnerResult (..), resultField, runnerOpName)
import Lockstep.Kernel.HostBoundary (Attestation (..), parseAttestation)
import Lockstep.Kernel.Runner (Limits (..), RunOutcome (..), RunSpec (..))

-- | The attestation for this helper state, by the script at this absolute path, run from this directory.
attest :: FilePath -> FilePath -> FilePath -> IO Attestation
attest script directory helperState = do
  cancel <- newCancel
  ran <-
    runDirect
      cancel
      RunSpec
        { runArgv = [T.pack script, T.pack "--helper-state", T.pack helperState, T.pack "--unattended"]
        , runDirectory = T.pack directory
        , runEnvironment = [(T.pack "PATH", T.pack "/usr/bin:/bin:/usr/sbin:/sbin"), (T.pack "LC_ALL", T.pack "C")]
        , runLimits = Limits {limitWallMillis = 10000, limitStdoutBytes = 4096, limitStderrBytes = 4096}
        }
  pure $
    case ran of
      Left _ -> AttestationUnverified
      Right result ->
        case resultOutcome result of
          Exited status -> parseAttestation status (TE.decodeUtf8With lenientDecode (resultStdout result))
          _ -> AttestationUnverified

{- | How long the Supervisor waits for the helper's answer, in tenths of a
second: the helper's own attestation is bounded at 10 s, its path check adds
little. A helper that has stopped answers nothing, which holds the work.
-}
attestWaitTicks :: Int
attestWaitTicks =
  150

{- | Update 8C (R1): the attestation asked of the host helper over the runner
channel at this directory, bound to the owner's capsule configuration with
this digest (@sha256:HEX@, as @scripts/service@ passes it). Bounded overall;
an exception or a channel that cannot be opened is unverified.
-}
attestThroughRunner :: FilePath -> T.Text -> IO Attestation
attestThroughRunner runnerDir expected =
  case expectedDigest expected of
    Nothing -> pure AttestationUnverified
    Just digest -> do
      outcome <- try (timeout 20000000 (exchangeWith runnerDir digest))
      pure $
        case outcome of
          Right (Just a) -> a
          Right Nothing -> AttestationUnverified
          Left (_ :: SomeException) -> AttestationUnverified

exchangeWith :: FilePath -> T.Text -> IO Attestation
exchangeWith runnerDir digest = do
  opened <- openRunnerChannel runnerDir
  case opened of
    Left _ -> pure AttestationUnverified
    Right channel -> do
      before <- seconds
      answer <- requestAttestation channel attestWaitTicks
      after <- seconds
      pure (either (const AttestationUnverified) (helperAttestation digest before after) answer)
 where
  seconds :: IO Integer
  seconds = floor <$> getPOSIXTime

-- | @sha256:@ and 64 lower-case hex characters: the hex; anything else is no expectation at all.
expectedDigest :: T.Text -> Maybe T.Text
expectedDigest text =
  case T.stripPrefix (T.pack "sha256:") text of
    Just hex | T.length hex == 64 && T.all isLowerHex hex -> Just hex
    _ -> Nothing

{- | What the helper's signed answer shows, for this configuration digest,
asked between these two times (Unix seconds). Pure. The signature, the
request id and the size were checked when it was read
('Lockstep.Effects.HelperRunner.requestAttestation').

* Not the attestation operation, not @ok@, not this request's challenge, or
  started or finished outside the time it was asked ('clockSlack' either side): the
  answer shows nothing ('AttestationUnverified').
* @decision fail CODE@: the helper refuses for that code, whatever else it says.
* @decision pass@ from a helper serving another configuration than the one this
  service was started for: @helper-identity-mismatch@, never a pass.
* @decision pass@ for this configuration: passed. Any other decision: unverified.
-}
helperAttestation :: T.Text -> Integer -> Integer -> AttestExchange -> Attestation
helperAttestation digest before after ex
  | runnerResultOp r /= runnerOpName AttestOp = AttestationUnverified
  | runnerOutcome r /= T.pack "ok" = AttestationUnverified
  | resultField (T.pack "challenge") r /= Just (exchangeChallenge ex) = AttestationUnverified
  | runnerStarted r < before - clockSlack || runnerFinished r > after + clockSlack || runnerStarted r > runnerFinished r = AttestationUnverified
  | otherwise =
      case resultField (T.pack "decision") r of
        Just d
          | Just code <- T.stripPrefix (T.pack "fail ") d
          , validCode code ->
              AttestationFailed code
          | d == T.pack "pass" && resultField (T.pack "config-sha256") r == Just digest -> AttestationPassed
          | d == T.pack "pass" -> AttestationFailed (T.pack "helper-identity-mismatch")
        _ -> AttestationUnverified
 where
  r = exchangeResult ex
  validCode code =
    not (T.null code) && T.length code <= 64 && T.all (\c -> c == '-' || Char.isAsciiLower c) code

{- | Seconds the helper's clock (the Mac's) may differ from this one (the
service container's VM) either way (review A2: two clock domains). Replay is
prevented by the fresh id and challenge, not by the times; the times only
refuse an answer made long before or after the request.
-}
clockSlack :: Integer
clockSlack =
  30

isLowerHex :: Char -> Bool
isLowerHex c =
  Char.isDigit c || (c >= 'a' && c <= 'f')
