{-# LANGUAGE TypeFamilies #-}

{- | The records of continuous engineering: the installation's shared limits
and its Pause all, its provider accounts (each with its own concurrency,
cooldown and ledger), the verifier slots' leases, and the model configuration
a person sets per activity, for the installation or one Engineer. The rules
are in "Lockstep.Kernel.Schedule"; the scheduler that reads these is
"Lockstep.Scheduler".
-}
module Lockstep.Data.Schedule
  ( InstallationLimit (..)
  , ResourceLimitId (..)
  , installationScope
  , limitsOf
  , defaultInstallationLimit
  , ProviderAccount (..)
  , ProviderAccountId (..)
  , mainAccountName
  , accountConnected
  , newAccount
  , VerifierLease (..)
  , VerifierSlotId (..)
  , LeaseState (..)
  , leaseStateText
  , leaseStateField
  , RoleOverride (..)
  , roleOverridesField
  , RoleConfig (..)
  , roleConfigsField
  , allocationField
  , allocationFieldNamed
  , intentField
  , modelSchema
  ) where

import Data.Text qualified as T
import Data.Time qualified as Time
import Fleece.Core ((#+))
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Text.Show (Show)

import Lockstep.Data.Fleece (fleeceField)
import Lockstep.Data.Identity (identitySchema)
import Lockstep.Data.Text (enumField, enumFieldDefaulting)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Engineering (Effort, Model, Role, effortText, modelText, parseModel, roleText)
import Lockstep.Kernel.Identity (HumanId, ProviderAccountId (..), ResourceLimitId (..), RunId, VerifierSlotId (..))
import Lockstep.Kernel.Schedule (Allocation (..), Intent (..), intentText)
import Lockstep.Kernel.Schedule qualified as Schedule

{- | The installation's shared limits and its Pause all: one row
('installationScope'), made as the service starts, so admission can lock it.
-}
data InstallationLimit
  = InstallationLimit
  { limitScope :: T.Text
  , limitEngineers :: Int32
  , limitCpus :: Int32
  , limitMemoryMib :: Int32
  , limitDiskGib :: Int32
  , limitVerifierSlots :: Int32
  , limitPausedAll :: Bool
  , limitPausedBy :: Maybe HumanId
  }

type instance Entity.EntityKey InstallationLimit = ResourceLimitId

installationScope :: T.Text
installationScope =
  T.pack "installation"

-- | The kernel's defaults ('Schedule.defaultLimits'), for VMs of this size.
defaultInstallationLimit :: Allocation -> InstallationLimit
defaultInstallationLimit vm =
  let
    defaults = Schedule.defaultLimits vm
    budget = Schedule.limitBudget defaults
  in
    InstallationLimit
      { limitScope = installationScope
      , limitEngineers = fromIntegral (Schedule.limitEngineers defaults)
      , limitCpus = fromIntegral (allocationCpus budget)
      , limitMemoryMib = fromIntegral (allocationMemoryMib budget)
      , limitDiskGib = fromIntegral (allocationDiskGib budget)
      , limitVerifierSlots = fromIntegral (Schedule.limitVerifiers defaults)
      , limitPausedAll = False
      , limitPausedBy = Nothing
      }

-- | The kernel's limits from the stored row, every verifier of the installation's VM size.
limitsOf :: Allocation -> InstallationLimit -> Schedule.Limits
limitsOf vm row =
  Schedule.Limits
    { Schedule.limitEngineers = fromIntegral (limitEngineers row)
    , Schedule.limitBudget = Allocation (fromIntegral (limitCpus row)) (fromIntegral (limitMemoryMib row)) (fromIntegral (limitDiskGib row))
    , Schedule.limitVerifiers = fromIntegral (limitVerifierSlots row)
    , Schedule.limitVerifier = vm
    }

{- | A provider account: its own sign-in (the provider container's
credentials volume of its name), its own concurrency, cooldown and ledger.
Usage is attributed to it per invocation; no account's limit or usage is ever
another's.
-}
data ProviderAccount
  = ProviderAccount
  { accountName :: T.Text
  -- ^ the credentials it signs in with: @lockstep-provider-auth-NAME@
  , accountLabel :: T.Text
  , accountConcurrency :: Int32
  -- ^ invocations at once
  , accountCooldownUntil :: Maybe Time.UTCTime
  -- ^ after the provider said a rate or usage limit was reached: nothing is sent before then
  , accountStrikes :: Int32
  -- ^ limits in a row (reset by an invocation that ends otherwise)
  , accountLastLimit :: T.Text
  -- ^ what the provider last said about a limit
  , accountAllowance :: Maybe Int64
  {- ^ tokens the person allows the account since 'accountAllowanceSince'
  (none: only each run's own allowance applies)
  -}
  , accountAllowanceSince :: Time.UTCTime
  , accountSignInNeeded :: Maybe Time.UTCTime
  {- ^ when the provider refused its sign-in: nothing is sent until a person
  has signed in again (and says so: Settings' Check again)
  -}
  , accountHeldSince :: Maybe Time.UTCTime
  {- ^ when the provider had said it reached a limit
  'Lockstep.Kernel.Schedule.strikesBeforePerson' times in a row: nothing is
  sent on it, by any run, until a person releases it in Settings
  -}
  }

type instance Entity.EntityKey ProviderAccount = ProviderAccountId

-- | The account R2 signed in: the provider container's @lockstep-provider-auth-main@.
mainAccountName :: T.Text
mainAccountName =
  T.pack "main"

{- | Whether the account's sign-in is served: each account needs a provider
container of its own, over its own credentials volume, so no account's
credentials are ever another's. This release runs one, the main account's;
another account is recorded and kept apart (its own concurrency, cooldown
and ledger) but nothing is sent on it.
-}
accountConnected :: ProviderAccount -> Bool
accountConnected account =
  accountName account == mainAccountName

-- | Two invocations at once, as the owner first authorized.
newAccount :: T.Text -> T.Text -> Time.UTCTime -> ProviderAccount
newAccount name label now =
  ProviderAccount
    { accountName = name
    , accountLabel = label
    , accountConcurrency = 2
    , accountCooldownUntil = Nothing
    , accountStrikes = 0
    , accountLastLimit = T.empty
    , accountAllowance = Nothing
    , accountAllowanceSince = now
    , accountSignInNeeded = Nothing
    , accountHeldSince = Nothing
    }

data LeaseState
  = -- | no run holds the slot; its VM was confirmed stopped
    LeaseFree
  | LeaseHeld
  | -- | its VM could not be confirmed stopped: nothing uses the slot until it is
    LeaseUnconfirmed
  deriving (Bounded, Enum, Eq, Show)

leaseStateText :: LeaseState -> T.Text
leaseStateText state =
  T.pack $
    case state of
      LeaseFree -> "free"
      LeaseHeld -> "held"
      LeaseUnconfirmed -> "unconfirmed"

leaseStateField :: O.FieldDefinition O.NotNull LeaseState
leaseStateField =
  enumField leaseStateText "state"

{- | One verifier slot: which run holds it, under which lease (a token of its
own, the VM's start token), so only that holder releases it, and only that
lease.
-}
data VerifierLease
  = VerifierLease
  { leaseSlot :: Int32
  , leaseRun :: Maybe RunId
  , leaseToken :: Maybe T.Text
  , leaseState :: LeaseState
  , leaseSince :: Time.UTCTime
  , leaseDetail :: T.Text
  }

type instance Entity.EntityKey VerifierLease = VerifierSlotId

{- | A person's model configuration for one activity, for the installation or
one Engineer: each part left out is inherited.
-}
data RoleOverride
  = RoleOverride
  { overrideRole :: Role
  , overrideModel :: Maybe Model
  , overrideEffort :: Maybe Effort
  , overrideAccount :: Maybe ProviderAccountId
  }

roleOverrideSchema :: FC.Fleece t => FC.Schema t RoleOverride
roleOverrideSchema =
  FC.object $
    FC.constructor RoleOverride
      #+ FC.required "role" overrideRole (FC.boundedEnum roleText)
      #+ FC.optional "model" overrideModel modelSchema
      #+ FC.optional "effort" overrideEffort (FC.boundedEnum effortText)
      #+ FC.optional "account" overrideAccount identitySchema

roleOverridesField :: String -> O.FieldDefinition O.Nullable (Maybe [RoleOverride])
roleOverridesField =
  O.nullableField . fleeceField (FC.list roleOverrideSchema)

modelSchema :: FC.Fleece t => FC.Schema t Model
modelSchema =
  FC.validate modelText (\t -> maybe (Left ("not a model name: " <> T.unpack t)) Right (parseModel t)) FC.text

-- | What one activity of a run is configured with, fixed when the run starts.
data RoleConfig
  = RoleConfig
  { configRole :: Role
  , configModel :: Model
  , configEffort :: Maybe Effort
  , configAccount :: ProviderAccountId
  }

roleConfigSchema :: FC.Fleece t => FC.Schema t RoleConfig
roleConfigSchema =
  FC.object $
    FC.constructor RoleConfig
      #+ FC.required "role" configRole (FC.boundedEnum roleText)
      #+ FC.required "model" configModel modelSchema
      #+ FC.optional "effort" configEffort (FC.boundedEnum effortText)
      #+ FC.required "account" configAccount identitySchema

roleConfigsField :: O.FieldDefinition O.Nullable (Maybe [RoleConfig])
roleConfigsField =
  O.nullableField (fleeceField (FC.list roleConfigSchema) "roles")

allocationSchema :: FC.Fleece t => FC.Schema t Allocation
allocationSchema =
  FC.object $
    FC.constructor Allocation
      #+ FC.required "cpus" allocationCpus FC.int
      #+ FC.required "memory_mib" allocationMemoryMib FC.int
      #+ FC.required "disk_gib" allocationDiskGib FC.int

-- | An Engineer's own development VM size; none: the installation's.
allocationField :: O.FieldDefinition O.Nullable (Maybe Allocation)
allocationField =
  allocationFieldNamed "allocation"

-- | A VM size, under this name; none where there is none.
allocationFieldNamed :: String -> O.FieldDefinition O.Nullable (Maybe Allocation)
allocationFieldNamed =
  O.nullableField . fleeceField allocationSchema

-- | Every Engineer that existed before R3 is Idle: installing R3 starts nothing.
intentField :: O.FieldDefinition O.NotNull Intent
intentField =
  enumFieldDefaulting Idle intentText "intent"
