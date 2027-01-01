{- | The scheduler's rules, pure: which Engineers may start or continue work
now, within the installation's shared capacity, and when the provider may be
asked again.

Each project's Engineer has an intent its person sets ('Intent'): Running
authorizes it to take eligible Ready work, one Work Unit after another, until
the person pauses or stops it. Creating a project or a card authorizes
nothing.

'schedule' decides, for every Engineer in the installation's priority order,
whether it dispatches its next work now or why it waits. At most one run
writes in a project's repository at a time; what the development VMs hold
(each VM as it was started, until its stop is confirmed, and each working
run's own size) and the verifier slots never exceed the installation's
budget, nor the number of Engineers allowed at once. Priority is strict:
once an Engineer waits for capacity, no Engineer below it takes capacity
before it. A running Engineer is never preempted. A claim decides again with
the same rules ('claimAdmits'), on the state its transaction locked.
-}
module Lockstep.Kernel.Schedule
  ( Intent (..)
  , intentText
  , intentLabel
  , Allocation (..)
  , noAllocation
  , addAllocation
  , largerAllocation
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
  , claimAdmits
  , waitingText
  , ProviderState (..)
  , ProviderWait (..)
  , providerAdmits
  , Allowance (..)
  , AllowanceWait (..)
  , reserveAllowance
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

-- | The larger of the two in each resource: what holds both, one after the other.
largerAllocation :: Allocation -> Allocation -> Allocation
largerAllocation a b =
  Allocation
    (max (allocationCpus a) (allocationCpus b))
    (max (allocationMemoryMib a) (allocationMemoryMib b))
    (max (allocationDiskGib a) (allocationDiskGib b))

-- | What the second adds to the first in each resource (zero where it is not larger).
growth :: Allocation -> Allocation -> Allocation
growth held wanted =
  shortfall held (largerAllocation held wanted)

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
  -- ^ the development VM its next run would have
  , candidateHeld :: Allocation
  {- ^ what it holds now, dispatched or not: its development VM as it was
  started (until its stop is confirmed) and its working run's own size
  -}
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
  initialCount = L.length (L.filter candidateWriting candidates)
  initialReserved = L.foldl' addAllocation (reservedForVerifiers limits) (fmap candidateHeld candidates)
  go count reserved held remaining decided =
    case remaining of
      [] -> decided
      c : rest ->
        let
          decide d = go count reserved held rest ((candidateProject c, d) : decided)
          -- What it holds already (a VM still running or stopping) is counted once: only the growth is added.
          wanted = addAllocation reserved (growth (candidateHeld c) (candidateAllocation c))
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

{- | Whether the project's Engineer may take this work now: the check a claim
makes, with the installation's limits, the project and the Engineer locked,
deciding again exactly as 'schedule' does on the state as it is then (so
priority holds at the claim too: an Engineer above it that waits for
capacity keeps it). Why not, or Nothing. Work other than the one its
Engineer would take now (the queue changed meanwhile) is refused.
-}
claimAdmits :: Limits -> Gate -> [Candidate] -> ProjectId -> Work -> Maybe Waiting
claimAdmits limits gate candidates project work =
  case L.lookup project (schedule limits gate candidates) of
    Just (Dispatch decided)
      | decided == work -> Nothing
      | otherwise -> Just (Refused (T.pack "Other work comes first now; it is taken next."))
    Just (Wait waiting) -> Just waiting
    Nothing -> Just (Refused (T.pack "The project has no Engineer."))

-- | Why an Engineer waits, for a person.
waitingText :: Waiting -> T.Text
waitingText waiting =
  case waiting of
    NotAuthorized -> T.pack "Not started: it takes no work until you start it."
    PausedByPerson -> T.pack "Paused by you."
    GateClosed AllPaused -> T.pack "Engineering is paused (Pause all). Chat and plan requests remain available."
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
  , providerHeld :: Bool
  {- ^ the provider said the account reached a limit 'strikesBeforePerson'
  times in a row: nothing is sent on it, by any run, until a person releases it
  -}
  , providerUncertain :: Bool
  {- ^ an invocation's end is not confirmed: the shared provider's state is
  uncertain, so nothing new is sent, by any run
  -}
  }
  deriving (Eq, Show)

data ProviderWait
  = -- | an invocation's end is not confirmed
    ProviderUnsettled
  | -- | the account is held after repeated limits, until a person releases it
    ProviderHeld
  | -- | the provider refused the account's sign-in
    ProviderSignedOut
  | -- | the account's invocations allowed at once are all running
    ProviderBusy Int
  | -- | the provider said a limit was reached; it is asked again after this
    ProviderCoolingDown UTCTime
  deriving (Eq, Show)

-- | An account's allowance as admission sees it, its row locked.
data Allowance
  = Allowance
  { allowanceTokens :: Maybe Int
  -- ^ what the person allows since its renewal (none: only each run's own allowance applies)
  , allowanceKnown :: Int
  -- ^ reported by its invocations that ended since then (or are still open)
  , allowanceReserved :: Int
  -- ^ reserved by its invocations running now
  , allowanceUnknown :: Int
  -- ^ its invocations since then whose whole usage was not reported
  }
  deriving (Eq, Show)

data AllowanceWait
  = -- | some usage is unknown: what remains cannot be established
    AllowanceUnknown
  | -- | what remains is used or reserved by invocations running now
    AllowanceUsed
  deriving (Eq, Show)

{- | What one more invocation reserves of the account's allowance, or why it
waits: at most what its run may still use, and never more than is neither
used nor reserved by the account's invocations running now, so invocations
at once cannot together spend more than remains. An invocation is cancelled
once it reports more than it reserved; what it used past that (the provider
reports usage as it goes, not before) is recorded as it is. Nothing (0) is
reserved without an allowance.
-}
reserveAllowance :: Allowance -> Int -> Either AllowanceWait Int
reserveAllowance allowance runRemaining =
  case allowanceTokens allowance of
    Nothing -> Right 0
    Just total
      | allowanceUnknown allowance > 0 -> Left AllowanceUnknown
      | remaining total <= 0 -> Left AllowanceUsed
      | otherwise -> Right (max 1 (min (remaining total) runRemaining))
 where
  remaining total = total - allowanceKnown allowance - allowanceReserved allowance

-- | Whether one more invocation may be sent on the account now.
providerAdmits :: UTCTime -> ProviderState -> Either ProviderWait ()
providerAdmits now state =
  case providerCooldownUntil state of
    _ | providerUncertain state -> Left ProviderUnsettled
    _ | providerHeld state -> Left ProviderHeld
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

{- | Limits in a row (from any run on the account) after which the account is
held for a person instead of resting again.
-}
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
