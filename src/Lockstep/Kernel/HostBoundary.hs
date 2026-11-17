{- | Phase 6 Update 3 §5.3 (P6.10c, nonprivileged part): what the Supervisor
does with a host-boundary attestation at an execution boundary. Pure.

Unattended capsule execution requires the host-enforced boundary. Where it is
required, every engine pass and every step of a fix first re-attests. A pass
that cannot show the boundary (absent, changed, unverified, or the
attestation could not run) starts no new work and holds every active fix at
the stage boundary it is at; nothing is replayed, nothing is assumed, and an
uncertain outcome stays the person's. The check is made only at these
boundaries: a role already running when the boundary is lost finishes its
invocation (up to its own time limit) before the next check holds the fix.
This is not an instantaneous network kill switch, and it is not claimed to be.
Where the boundary is not required (attended use), nothing is held.
-}
module Lockstep.Kernel.HostBoundary
  ( BoundaryMode (..)
  , Attestation (..)
  , BoundaryDecision (..)
  , boundaryDecision
  , parseAttestation
  , holdCode
  ) where

import Data.Char qualified as Char
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (Show)

data BoundaryMode
  = -- | Attended use: the boundary is not a condition for work.
    BoundaryNotRequired
  | -- | Unattended capsule execution: no work without a passing attestation.
    BoundaryRequired
  deriving (Eq, Show)

data Attestation
  = AttestationPassed
  | -- | A refusal code from the attestation (e.g. @anchor-altered@).
    AttestationFailed T.Text
  | -- | The attestation did not run or said nothing readable.
    AttestationUnverified
  deriving (Eq, Show)

data BoundaryDecision
  = Proceed
  | -- | Start nothing; hold every active fix where it is; with the code to show.
    HoldAtSafeBoundary T.Text
  deriving (Eq, Show)

boundaryDecision :: BoundaryMode -> Attestation -> BoundaryDecision
boundaryDecision mode attestation =
  case (mode, attestation) of
    (BoundaryNotRequired, _) -> Proceed
    (BoundaryRequired, AttestationPassed) -> Proceed
    (BoundaryRequired, AttestationFailed code) -> HoldAtSafeBoundary (holdCode <> T.pack " " <> code)
    (BoundaryRequired, AttestationUnverified) -> HoldAtSafeBoundary (holdCode <> T.pack " unverified")

-- | The code a held pass reports.
holdCode :: T.Text
holdCode =
  T.pack "host-boundary-lost"

{- | The attestation's one line (@scripts/capsule/host-boundary-effective@) and
its exit status. Only @PASS@ with exit 0 passes; a @FAIL@ line gives its code;
anything else, a @WARN@ included (an unattended check never warns), is
unverified.
-}
parseAttestation :: Int -> T.Text -> Attestation
parseAttestation status output =
  case L.find (\l -> T.pack "host-boundary-effective" `T.isInfixOf` l) (T.lines output) of
    Just line
      | status == 0 && T.strip line == T.pack "PASS host-boundary-effective" -> AttestationPassed
      | status == 1
      , Just rest <- T.stripPrefix (T.pack "FAIL host-boundary-effective: ") line
      , code <- T.takeWhile (/= ':') rest
      , not (T.null code)
      , T.all (\c -> c == '-' || Char.isAsciiLower c) code ->
          AttestationFailed code
    _ -> AttestationUnverified
