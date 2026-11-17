{- | Phase 6 Update 3 §5.3: runs the effective host-boundary attestation
(@scripts/capsule/host-boundary-effective --unattended@) once, finitely (10 s,
small output limits, no shell), and reads its one line
('Lockstep.Kernel.HostBoundary.parseAttestation'). A run that cannot start,
times out or prints too much is unverified, never passed.
-}
module Lockstep.Effects.HostBoundary
  ( attest
  ) where

import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import System.IO (FilePath)

import Lockstep.Effects.Process (RunResult (..), newCancel, runDirect)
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
