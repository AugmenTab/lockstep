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
  , accountRuntime
  , accountUnavailable
  , newAccount
  , defaultInvocationCap
  , providerField
  , authKindField
  , optionsSchema
  , optionsField
  , VerifierLease (..)
  , VerifierSlotId (..)
  , LeaseState (..)
  , leaseStateText
  , leaseStateField
  , RoleOverride (..)
  , Fallback (..)
  , roleOverridesField
  , RoleConfig (..)
  , roleConfigsField
  , allocationField
  , allocationFieldNamed
  , intentField
  , modelSchema
  ) where

import Data.Maybe (fromMaybe, isJust, isNothing)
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
import Lockstep.Kernel.Identity (HumanId, ProviderAccountId (..), ResourceLimitId (..), RunId, VerifierSlotId (..), identityText, parseIdentity)
import Lockstep.Kernel.Provider (AuthKind (..), Options (..), Provider (..), Runtime (..), authKindText, authSupported, providerText, verbosityText)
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

{- | A provider account: its own sign-in (its own provider container, over
the credentials volume of its name), its own concurrency, cooldown and
ledger. Usage is attributed to it per invocation; no account's limit or usage
is ever another's. Its identity is its key; the label is only what people
call it.
-}
data ProviderAccount
  = ProviderAccount
  { accountName :: T.Text
  {- ^ its runtime's name, fixed when it is made ('runtimeNameValid'): its
  credentials volume (@lockstep-INSTANCE-auth-NAME@, bound to this account's
  identity and installation; the main account's is R2's
  @lockstep-provider-auth-main@ where that exists), its provider container and its exchange
  folder
  -}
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
  , accountIncident :: Maybe T.Text
  , accountHeldSince :: Maybe Time.UTCTime
  {- ^ when the provider had said it reached a limit
  'Lockstep.Kernel.Schedule.strikesBeforePerson' times in a row: nothing is
  sent on it, by any run, until a person releases it in Settings
  -}
  , accountProvider :: Provider
  -- ^ fixed when it is made: an account never changes provider
  , accountAuth :: AuthKind
  , accountDisconnectedAt :: Maybe Time.UTCTime
  {- ^ when a person disconnected it: nothing more is sent on it; its runtime
  is stopped once none of its invocations may still run, and its history and
  attribution are kept
  -}
  , accountSpendLimitMicros :: Maybe Int64
  {- ^ a metered account's spending limit per UTC day, in millionths of a US
  dollar (none: nothing is sent on a metered account)
  -}
  , accountInvocationCapMicros :: Maybe Int64
  {- ^ what one invocation of a metered account may spend at most (the CLI's
  own bound), reserved of the day's limit while it runs; none: 'defaultInvocationCap'
  -}
  , accountAuthChange :: Maybe T.Text
  {- ^ the last sign-in or sign-out begun on it (its invocation's name in the
  exchange), recorded before its request is published: its sign-in gate is
  lifted only by a check made after that one was closed, and while it was
  still the last; no other may begin before it is closed
  -}
  , accountAuthClosedAt :: Maybe Time.UTCTime
  {- ^ when that sign-in or sign-out was closed: confirmed ended, or abandoned
  before its request was published (then it never will be). None while it is
  open: it may be published, or may still run.
  -}
  }

-- | Half a US dollar, in millionths: what one metered invocation may spend unless a person sets otherwise.
defaultInvocationCap :: Int64
defaultInvocationCap =
  500000

type instance Entity.EntityKey ProviderAccount = ProviderAccountId

{- | The account R2 signed in: the provider container's @lockstep-provider-auth-main@
(the one credentials volume kept unbound, as it was made before R5).
-}
mainAccountName :: T.Text
mainAccountName =
  T.pack "main"

{- | Whether work may be sent on the account at all: not disconnected, and
of a kind Lockstep can send work on ('authSupported'). Whether its runtime is
running and signed in is the launcher's and the CLI's to say
("Lockstep.ProviderAccount"); admission asks both.
-}
accountConnected :: ProviderAccount -> Bool
accountConnected account =
  isNothing (accountDisconnectedAt account)
    && isRight (authSupported (accountProvider account) (accountAuth account))

-- | The account's runtime: its fixed name, its provider, bound to the account's identity.
accountRuntime :: ProviderAccountId -> ProviderAccount -> Runtime
accountRuntime key account =
  Runtime (accountName account) (accountProvider account) (identityText key)

{- | Why nothing can be sent on the account now, by its own state, or Nothing:
disconnected, of a kind Lockstep cannot send on, its sign-in refused, held
after repeated limits, or cooling down. (Its runtime, concurrency and
allowance are admission's to decide.)
-}
accountUnavailable :: Time.UTCTime -> ProviderAccount -> Maybe T.Text
accountUnavailable now account
  | isJust (accountDisconnectedAt account) = Just (T.pack "the account " <> accountLabel account <> T.pack " was disconnected")
  | Left reason <- authSupported (accountProvider account) (accountAuth account) = Just reason
  | isJust (accountSignInNeeded account) = Just (T.pack "the account " <> accountLabel account <> T.pack " needs to be signed in again")
  | Just incident <- accountIncident account = Just incident
  | isJust (accountHeldSince account) = Just (T.pack "the account " <> accountLabel account <> T.pack " is held after repeated limits")
  | Just until' <- accountCooldownUntil account, until' > now = Just (T.pack "the account " <> accountLabel account <> T.pack " is resting after a limit")
  | otherwise = Nothing

-- | Two invocations at once, as the owner first authorized.
newAccount :: T.Text -> T.Text -> Provider -> AuthKind -> Time.UTCTime -> ProviderAccount
newAccount name label provider auth now =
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
    , accountIncident = Nothing
    , accountHeldSince = Nothing
    , accountProvider = provider
    , accountAuth = auth
    , accountDisconnectedAt = Nothing
    , accountSpendLimitMicros = Nothing
    , accountInvocationCapMicros = Nothing
    , accountAuthChange = Nothing
    , accountAuthClosedAt = Nothing
    }

providerField :: O.FieldDefinition O.NotNull Provider
providerField =
  enumFieldDefaulting ClaudeCode providerText "provider"

authKindField :: O.FieldDefinition O.NotNull AuthKind
authKindField =
  enumFieldDefaulting Subscription authKindText "auth"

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
  , overrideOptions :: Maybe Options
  -- ^ the activity's advanced options; each one left out is inherited
  , overrideFallback :: Maybe Fallback
  {- ^ an account to fall back to when this one cannot take the work (signed
  out, held, cooling down): only a compatible subscription account, chosen
  explicitly; or explicitly none, whatever a more general level says; left
  out, inherited (and with none anywhere, the activity waits)
  -}
  }

-- | A fallback a level of the configuration chose explicitly.
data Fallback
  = -- | this account, while the activity's own cannot take the work
    FallbackTo ProviderAccountId
  | -- | none: the activity waits, whatever a more general level chose
    FallbackOff
  deriving (Eq)

-- | Stored as the account's identity, or @off@.
fallbackSchema :: FC.Fleece t => FC.Schema t Fallback
fallbackSchema =
  FC.validate
    ( \choice -> case choice of
        FallbackTo account -> identityText account
        FallbackOff -> T.pack "off"
    )
    ( \t ->
        if t == T.pack "off"
          then Right FallbackOff
          else maybe (Left ("not an account or off: " <> T.unpack t)) (Right . FallbackTo) (parseIdentity t)
    )
    FC.text

roleOverrideSchema :: FC.Fleece t => FC.Schema t RoleOverride
roleOverrideSchema =
  FC.object $
    FC.constructor RoleOverride
      #+ FC.required "role" overrideRole (FC.boundedEnum roleText)
      #+ FC.optional "model" overrideModel modelSchema
      #+ FC.optional "effort" overrideEffort (FC.boundedEnum effortText)
      #+ FC.optional "account" overrideAccount identitySchema
      #+ FC.optional "options" overrideOptions optionsSchema
      #+ FC.optional "fallback" overrideFallback fallbackSchema

-- | The options as they are stored, with a run or an override.
optionsSchema :: FC.Fleece t => FC.Schema t Options
optionsSchema =
  FC.object $
    FC.constructor (\context compact output verbosity guidance -> Options context compact output verbosity (fromMaybe T.empty guidance))
      #+ FC.optional "context_tokens" optionContextTokens FC.int
      #+ FC.optional "compact_tokens" optionCompactTokens FC.int
      #+ FC.optional "output_tokens" optionOutputTokens FC.int
      #+ FC.optional "verbosity" optionVerbosity (FC.boundedEnum verbosityText)
      #+ FC.optional "guidance" (\o -> if T.null (optionGuidance o) then Nothing else Just (optionGuidance o)) FC.text

roleOverridesField :: String -> O.FieldDefinition O.Nullable (Maybe [RoleOverride])
roleOverridesField =
  O.nullableField . fleeceField (FC.list roleOverrideSchema)

modelSchema :: FC.Fleece t => FC.Schema t Model
modelSchema =
  FC.validate modelText (\t -> maybe (Left ("not a model name: " <> T.unpack t)) Right (parseModel t)) FC.text

{- | What one activity of a run is configured with, fixed when the run starts
(a configuration recorded before R5 has no options and no origin: the CLI's
defaults applied).
-}
data RoleConfig
  = RoleConfig
  { configRole :: Role
  , configModel :: Model
  , configEffort :: Maybe Effort
  , configAccount :: ProviderAccountId
  , configOptions :: Maybe Options
  , configOrigin :: Maybe T.Text
  -- ^ where its account and model came from, as a person reads it
  , configFallback :: Maybe ProviderAccountId
  , configInstructions :: Maybe T.Text
  {- ^ the Skills' text the activity is given below its fixed instructions,
  exactly, fixed with the run (a later edit of a Skill is not this run's)
  -}
  , configSkills :: Maybe [T.Text]
  -- ^ which Skills that text came from: each one's name and revision
  }

roleConfigSchema :: FC.Fleece t => FC.Schema t RoleConfig
roleConfigSchema =
  FC.object $
    FC.constructor RoleConfig
      #+ FC.required "role" configRole (FC.boundedEnum roleText)
      #+ FC.required "model" configModel modelSchema
      #+ FC.optional "effort" configEffort (FC.boundedEnum effortText)
      #+ FC.required "account" configAccount identitySchema
      #+ FC.optional "options" configOptions optionsSchema
      #+ FC.optional "origin" configOrigin FC.text
      #+ FC.optional "fallback" configFallback identitySchema
      #+ FC.optional "instructions" configInstructions FC.text
      #+ FC.optional "skills" configSkills (FC.list FC.text)

-- | Options as a JSONB column (an invocation's, as it was sent).
optionsField :: String -> O.FieldDefinition O.Nullable (Maybe Options)
optionsField =
  O.nullableField . fleeceField optionsSchema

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
