{- | R-U2-8 (Phase 6 Update 3): the one finite rule for where a person's cancel
of a task's live fix stands, read from the Supervisor's own records only.

A cancel names one hand-over (its Work Order). Its disposition is, in this
order:

1. already settled: nothing more happens;
2. superseded: a newer hand-over of the task exists, so the cancel settles
   @not-canceled@ and never acts on the newer fix (R-U2-3);
3. never started: the hand-over has no transaction, so no stage and no role
   ran for it; the cancel settles @canceled@ and the hand-over can never start
   afterwards (the start refuses @cancel-settled@). This is what makes a cancel
   of a hand-over whose start is refused every pass (another fix holds the
   Engineer's writer, the project is no longer enabled) reach a stable end
   instead of waiting for a start that may never come;
4. stopped: settles @canceled@;
5. accepted or Done first: settles @not-canceled@ (the person decides);
6. halted with an uncertain outcome outstanding: waits for the person; an
   unknown effect is never turned into an assumed cancellation;
7. otherwise (running, or halted for a decision): the engine stops the fix at
   its next safe point, then 4 applies.

No rule here uses time: nothing is ever settled because a wait was long.
-}
module Lockstep.Kernel.Cancellation
  ( FixStart (..)
  , CancelFacts (..)
  , CancelDisposition (..)
  , cancelDisposition
  , dispositionCode
  , settles
  ) where

import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (Show)

import Lockstep.Kernel.Transaction (TxState (..))

-- | Whether the cancel's hand-over ever started.
data FixStart
  = -- | No transaction exists for the hand-over: no stage ran.
    NotStarted
  | -- | Its transaction, in this state.
    StartedAs TxState
  deriving (Eq, Show)

-- | What the records say about one cancel.
data CancelFacts
  = CancelFacts
  { factSettled :: Bool
  -- ^ A settlement is recorded for the cancel's hand-over.
  , factSuperseded :: Bool
  -- ^ The task's latest hand-over is another one.
  , factStart :: FixStart
  , factUncertain :: Bool
  -- ^ An uncertain outcome is recorded after the fix's latest resume.
  }
  deriving (Eq, Show)

data CancelDisposition
  = CancelAlreadySettled
  | CancelSuperseded
  | CancelNeverStarted
  | CancelAfterStop
  | CancelAfterAccepted
  | CancelAfterDone
  | CancelWaitsForPerson
  | CancelWaitsForSafePoint
  deriving (Eq, Show, Enum, Bounded)

cancelDisposition :: CancelFacts -> CancelDisposition
cancelDisposition facts
  | factSettled facts = CancelAlreadySettled
  | factSuperseded facts = CancelSuperseded
  | otherwise =
      case factStart facts of
        NotStarted -> CancelNeverStarted
        StartedAs (Stopped _) -> CancelAfterStop
        StartedAs Accepted -> CancelAfterAccepted
        StartedAs Done -> CancelAfterDone
        StartedAs (Halted _ _)
          | factUncertain facts -> CancelWaitsForPerson
        StartedAs _ -> CancelWaitsForSafePoint

-- | The stored or shown code of a disposition.
dispositionCode :: CancelDisposition -> T.Text
dispositionCode disposition =
  T.pack $
    case disposition of
      CancelAlreadySettled -> "already-settled"
      CancelSuperseded -> "superseded"
      CancelNeverStarted -> "never-started"
      CancelAfterStop -> "stopped"
      CancelAfterAccepted -> "accepted"
      CancelAfterDone -> "done"
      CancelWaitsForPerson -> "waiting-for-you"
      CancelWaitsForSafePoint -> "stopping"

{- | The settlement a disposition writes, if any: @(outcome, reason)@. A
disposition that waits writes nothing.
-}
settles :: CancelDisposition -> Maybe (T.Text, T.Text)
settles disposition =
  case disposition of
    CancelSuperseded -> Just (T.pack "not-canceled", T.pack "a newer fix of the task was handed over after this cancel")
    CancelNeverStarted -> Just (T.pack "canceled", T.pack "its fix never started")
    CancelAfterStop -> Just (T.pack "canceled", T.pack "its fix stopped first")
    CancelAfterAccepted -> Just (T.pack "not-canceled", T.pack "its fix was accepted before it stopped; decide Done or Not done")
    CancelAfterDone -> Just (T.pack "not-canceled", T.pack "its fix was marked Done before it stopped")
    CancelAlreadySettled -> Nothing
    CancelWaitsForPerson -> Nothing
    CancelWaitsForSafePoint -> Nothing
