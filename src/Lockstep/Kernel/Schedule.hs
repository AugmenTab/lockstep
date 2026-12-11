{- | The scheduler's rules, pure: which Engineers may start or continue work
now, within the installation's shared capacity, and when the provider may be
asked again.

Each project's Engineer has an intent its person sets ('Intent'): Running
authorizes it to take eligible Ready work, one Work Unit after another, until
the person pauses or stops it. Creating a project or a card authorizes
nothing.

'schedule' decides, for every Engineer in the installation's priority order,
whether it dispatches its next work now or why it waits. At most one run
writes in a project's repository at a time; the active Engineers' development
VMs and the reserved verifier slots never exceed the installation's budget,
nor the number of Engineers allowed at once. Priority is strict: once an
Engineer waits for capacity, no Engineer below it takes capacity before it.
A running Engineer is never preempted.
-}
module Lockstep.Kernel.Schedule
  ( Intent (..)
  , intentText
  , intentLabel
  , Allocation (..)
  , noAllocation
  , addAllocation
  , scaleAllocation
  , fitsWithin
  , shortfall
  , allocationLabel
  , Limits (..)
  , defaultLimits
  , reservedForVerifiers
  , HostSize (..)
  , hostReserve
  , limitsProblem
  , Work (..)
  , Candidate (..)
  , Gate (..)
  , Waiting (..)
  , Decision (..)
  , schedule
  , admits
  , waitingText
  , ProviderState (..)
  , ProviderWait (..)
  , providerAdmits
  , cooldownAfter
  , strikesBeforePerson
  , rateLimited
  , signInRequired
  , consecutiveFailuresBeforePerson
  ) where

import Data.List qualified as L
import Data.Text qualified as T
import Data.Time (NominalDiffTime, UTCTime, addUTCTime)
import Flipstone.Prelude
import Text.Show (Show, show)

import Lockstep.Kernel.Identity (ProjectId, RunId, WorkUnitId)

-- | What the person authorized the project's Engineer to do.
data Intent
  = -- | not authorized to engineer (the state of every new project)
    Idle
  | -- | authorized to take eligible Ready work continuously
    Running
  | -- | authorized, but held by its person: nothing new starts, the current run pauses at a safe boundary
    Paused
  deriving (Bounded, Enum, Eq, Show)

intentText :: Intent -> T.Text
intentText intent =
  T.pack $
    case intent of
      Idle -> "idle"
      Running -> "running"
      Paused -> "paused"

intentLabel :: Intent -> T.Text
intentLabel intent =
  T.pack $
    case intent of
      Idle -> "Not started"
      Running -> "Running"
      Paused -> "Paused"

-- | What a VM reserves of the host: virtual CPUs, memory and disk.
data Allocation
  = Allocation
  { allocationCpus :: Int
  , allocationMemoryMib :: Int
  , allocationDiskGib :: Int
  }
  deriving (Eq, Show)

noAllocation :: Allocation
noAllocation =
  Allocation 0 0 0

addAllocation :: Allocation -> Allocation -> Allocation
addAllocation a b =
  Allocation
    (allocationCpus a + allocationCpus b)
    (allocationMemoryMib a + allocationMemoryMib b)
    (allocationDiskGib a + allocationDiskGib b)

scaleAllocation :: Int -> Allocation -> Allocation
scaleAllocation n a =
  Allocation (n * allocationCpus a) (n * allocationMemoryMib a) (n * allocationDiskGib a)

-- | Whether the allocation fits within the budget, in every resource.
fitsWithin :: Allocation -> Allocation -> Bool
fitsWithin budget a =
  allocationCpus a <= allocationCpus budget
    && allocationMemoryMib a <= allocationMemoryMib budget
    && allocationDiskGib a <= allocationDiskGib budget

-- | How far the allocation exceeds the budget, per resource (zero where it fits).
shortfall :: Allocation -> Allocation -> Allocation
shortfall budget a =
  Allocation
    (max 0 (allocationCpus a - allocationCpus budget))
    (max 0 (allocationMemoryMib a - allocationMemoryMib budget))
    (max 0 (allocationDiskGib a - allocationDiskGib budget))

allocationLabel :: Allocation -> T.Text
allocationLabel a =
  T.pack (show (allocationCpus a) <> " CPU \183 " <> show (allocationMemoryMib a) <> " MiB \183 " <> show (allocationDiskGib a) <> " GiB disk")

-- | The installation's shared limits, which its person sets.
data Limits
  = Limits
  { limitEngineers :: Int
  -- ^ Engineers actively executing at once
  , limitBudget :: Allocation
  -- ^ what every VM of Lockstep's may reserve together
  , limitVerifiers :: Int
  -- ^ verifier slots (one, or two when the budget allows)
  , limitVerifier :: Allocation
  -- ^ what one verifier reserves
  }
  deriving (Eq, Show)

{- | Two Engineers at once, a budget of 6 CPUs, 6 GiB and 96 GiB of disk, one
verifier: R2's measured 2-CPU, 2-GiB VMs (about 1.3 GiB resident each) for
two development VMs and the verifier, a starting point and not a measure of
any host.
-}
defaultLimits :: Allocation -> Limits
defaultLimits vm =
  Limits
    { limitEngineers = 2
    , limitBudget = Allocation 6 6144 96
    , limitVerifiers = 1
    , limitVerifier = vm
    }

-- | What the verifier slots reserve, always, so verification can progress.
reservedForVerifiers :: Limits -> Allocation
reservedForVerifiers limits =
  scaleAllocation (limitVerifiers limits) (limitVerifier limits)

-- | The host as the launcher measured it.
data HostSize
  = HostSize
  { hostCpus :: Int
  , hostMemoryMib :: Int
  , hostFreeDiskGib :: Int
  }
  deriving (Eq, Show)

{- | What is kept for the person's own use of the computer: a quarter of its
CPUs and memory (at least 2 CPUs and 4 GiB), and 20 GiB of free disk.
-}
hostReserve :: HostSize -> Allocation
hostReserve host =
  Allocation
    (max 2 ((hostCpus host + 3) `div` 4))
    (max 4096 (hostMemoryMib host `div` 4))
    20

{- | Why the limits cannot be used, or Nothing: 1–8 Engineers, 1–2 verifier
slots, a budget that holds the verifiers and at least one development VM of
the given size, and (when the host was measured) no more than the host has
beyond what is kept for its person.
-}
limitsProblem :: Maybe HostSize -> Allocation -> Limits -> Maybe T.Text
limitsProblem host development limits =
  L.find (const True) [T.pack reason | (True, reason) <- rules]
 where
  needed = addAllocation (reservedForVerifiers limits) development
  available h =
    Allocation
      (hostCpus h - allocationCpus (hostReserve h))
      (hostMemoryMib h - allocationMemoryMib (hostReserve h))
      (hostFreeDiskGib h - allocationDiskGib (hostReserve h))
  rules =
    [ (limitEngineers limits < 1 || limitEngineers limits > 8, "Between 1 and 8 Engineers may work at once.")
    , (limitVerifiers limits < 1 || limitVerifiers limits > 2, "There are 1 or 2 verifier slots.")
    , (not (fitsWithin (limitBudget limits) needed), "The budget must hold the verifier slots and at least one Engineer's development VM (" <> T.unpack (allocationLabel needed) <> ").")
    ,
      ( maybe False (\h -> not (fitsWithin (available h) (limitBudget limits))) host
      , "The budget is more than this computer can give while staying usable (it keeps "
          <> maybe "" (T.unpack . allocationLabel . hostReserve) host
          <> " for you)."
      )
    ]

-- | What an Engineer would do next.
data Work
  = -- | continue its run that is waiting to go on (paused, answered, or interrupted and settled)
    ContinueRun RunId
  | -- | start its project's first eligible Ready Work Unit
    StartUnit WorkUnitId
  deriving (Eq, Show)

-- | One Engineer as the scheduler sees it.
data Candidate
  = Candidate
  { candidateProject :: ProjectId
  , candidateIntent :: Intent
  , candidateWriting :: Bool
  {- ^ a run holds its repository: it is active, or an invocation of it may
  still be running; its development VM is counted as reserved
  -}
  , candidateWork :: Maybe Work
  , candidateAllocation :: Allocation
  }
  deriving (Eq, Show)

-- | What holds every new dispatch in the installation.
data Gate
  = Open
  | -- | the person paused every Engineer
    AllPaused
  | -- | a folder change waits for running work to finish (it restarts the service)
    Draining
  | -- | the provider's state is uncertain (an invocation's end is not confirmed)
    ProviderUncertain
  deriving (Eq, Show)

-- | Why an Engineer does not dispatch now.
data Waiting
  = NotAuthorized
  | PausedByPerson
  | GateClosed Gate
  | -- | its run is working
    Working
  | NoEligibleWork
  | -- | every Engineer allowed at once is working
    NoSlot Int
  | -- | the budget lacks this much
    NoCapacity Allocation
  | -- | capacity goes first to this higher-priority Engineer, which waits for it
    BehindHigherPriority ProjectId
  | -- | its last claim was just refused, for this reason
    Refused T.Text
  deriving (Eq, Show)

data Decision
  = Dispatch Work
  | Wait Waiting
  deriving (Eq, Show)

{- | Every Engineer's decision, in the order given (the installation's
priority order, highest first). Deterministic: the same inputs give the same
decisions.
-}
schedule :: Limits -> Gate -> [Candidate] -> [(ProjectId, Decision)]
schedule limits gate candidates =
  L.reverse (go initialCount initialReserved Nothing candidates [])
 where
  writing = L.filter candidateWriting candidates
  initialCount = L.length writing
  initialReserved = L.foldl' addAllocation (reservedForVerifiers limits) (fmap candidateAllocation writing)
  go count reserved held remaining decided =
    case remaining of
      [] -> decided
      c : rest ->
        let
          decide d = go count reserved held rest ((candidateProject c, d) : decided)
          wanted = addAllocation reserved (candidateAllocation c)
          admissible work =
            case held of
              Just higher -> decide (Wait (BehindHigherPriority higher))
              Nothing
                | count >= limitEngineers limits ->
                    go count reserved (Just (candidateProject c)) rest ((candidateProject c, Wait (NoSlot (limitEngineers limits))) : decided)
                | not (fitsWithin (limitBudget limits) wanted) ->
                    go count reserved (Just (candidateProject c)) rest ((candidateProject c, Wait (NoCapacity (shortfall (limitBudget limits) wanted))) : decided)
                | otherwise ->
                    go (count + 1) wanted held rest ((candidateProject c, Dispatch work) : decided)
        in
          {- A run waiting to go on was authorized by its person (started, or
          answered): it goes on unless they paused the Engineer. New work is
          taken only by a running Engineer. -}
          case (candidateWriting c, candidateIntent c, candidateWork c) of
            (True, _, _) -> decide (Wait Working)
            (_, Paused, _) -> decide (Wait PausedByPerson)
            (_, _, Just (ContinueRun run)) | gate == Open -> admissible (ContinueRun run)
            (_, Idle, _) -> decide (Wait NotAuthorized)
            _ | gate /= Open -> decide (Wait (GateClosed gate))
            (_, _, Nothing) -> decide (Wait NoEligibleWork)
            (_, _, Just work) -> admissible work

{- | Whether one more Engineer of this size may start now beside those
working (their development VMs' sizes), the verifier slots reserved: why not,
or Nothing. The check a claim makes, with the installation's limits locked.
-}
admits :: Limits -> [Allocation] -> Allocation -> Maybe Waiting
admits limits working own
  | L.length working >= limitEngineers limits = Just (NoSlot (limitEngineers limits))
  | not (fitsWithin (limitBudget limits) wanted) = Just (NoCapacity (shortfall (limitBudget limits) wanted))
  | otherwise = Nothing
 where
  wanted = L.foldl' addAllocation (reservedForVerifiers limits) (own : working)

-- | Why an Engineer waits, for a person.
waitingText :: Waiting -> T.Text
waitingText waiting =
  case waiting of
    NotAuthorized -> T.pack "Not started: it takes no work until you start it."
    PausedByPerson -> T.pack "Paused by you."
    GateClosed AllPaused -> T.pack "Every Engineer is paused (Pause all)."
    GateClosed Draining -> T.pack "Waiting for running work to finish before a folder change is applied (it restarts Lockstep)."
    GateClosed ProviderUncertain -> T.pack "Waiting: a provider invocation could not be confirmed ended, so nothing new is sent until it is."
    GateClosed Open -> T.pack "Ready."
    Working -> T.pack "Working."
    NoEligibleWork -> T.pack "No eligible work in Ready."
    NoSlot n -> T.pack ("Waiting for an Engineer slot: " <> show n <> " may work at once.")
    NoCapacity short -> T.pack "Waiting for capacity: the shared budget lacks " <> allocationLabel short <> T.pack "."
    BehindHigherPriority _ -> T.pack "Waiting: capacity goes first to a higher-priority Engineer."
    Refused reason -> reason

-- | One provider account as admission sees it.
data ProviderState
  = ProviderState
  { providerConcurrency :: Int
  -- ^ invocations the person allows at once on this account
  , providerRunning :: Int
  -- ^ invocations of the account not known to have ended
  , providerCooldownUntil :: Maybe UTCTime
  -- ^ after a rate or usage limit: nothing is sent before then
  , providerSignInNeeded :: Bool
  -- ^ the provider refused its sign-in: nothing is sent until a person has signed in again
  }
  deriving (Eq, Show)

data ProviderWait
  = -- | the provider refused the account's sign-in
    ProviderSignedOut
  | -- | the account's invocations allowed at once are all running
    ProviderBusy Int
  | -- | the provider said a limit was reached; it is asked again after this
    ProviderCoolingDown UTCTime
  deriving (Eq, Show)

-- | Whether one more invocation may be sent on the account now.
providerAdmits :: UTCTime -> ProviderState -> Either ProviderWait ()
providerAdmits now state =
  case providerCooldownUntil state of
    _ | providerSignInNeeded state -> Left ProviderSignedOut
    Just until' | until' > now -> Left (ProviderCoolingDown until')
    _
      | providerRunning state >= providerConcurrency state -> Left (ProviderBusy (providerConcurrency state))
      | otherwise -> Right ()

{- | How long the account rests after its nth limit in a row (5, 15, then 60
minutes), so a limit is never answered by a storm of retries.
-}
cooldownAfter :: Int -> UTCTime -> UTCTime
cooldownAfter strikes =
  addUTCTime (minutes * 60)
 where
  minutes :: NominalDiffTime
  minutes
    | strikes <= 1 = 5
    | strikes == 2 = 15
    | otherwise = 60

-- | Limits in a row after which a person is asked instead of waiting again.
strikesBeforePerson :: Int
strikesBeforePerson =
  4

{- | Whether what the provider said is a rate or usage limit of the account
(the CLI's result text or error output), not a failure of the work: such an
invocation is retried after a rest, not reported as the Engineer's failure.
-}
rateLimited :: T.Text -> Bool
rateLimited said =
  L.any ((`T.isInfixOf` T.toLower said) . T.pack) ["rate limit", "rate_limit", "usage limit", "limit reached", "overloaded", "429 ", "status 429", "too many requests"]

{- | Whether what the provider said is that the account must sign in again (its
sign-in expired or was refused): that too is the account's, not the work's,
so it holds the account instead of using up one Work Unit after another.
-}
signInRequired :: T.Text -> Bool
signInRequired said =
  L.any ((`T.isInfixOf` T.toLower said) . T.pack) ["failed to authenticate", "authentication_error", "api error: 401", "oauth token has expired", "not logged in", "run /login"]

-- | Runs of one Work Unit failing in a row before it waits for a person instead of being taken again.
consecutiveFailuresBeforePerson :: Int
consecutiveFailuresBeforePerson =
  3
