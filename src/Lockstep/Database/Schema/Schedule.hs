module Lockstep.Database.Schema.Schedule
  ( installationLimitTable
  , limitScopeField
  , providerAccountTable
  , accountIdField
  , accountNameField
  , verifierLeaseTable
  , leaseSlotField
  , leaseRunField
  ) where

import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Identity (identityField)
import Lockstep.Data.Schedule qualified as Schedule
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Database.Schema.Human (humanIdField)
import Lockstep.Kernel.Identity (ProviderAccountId, RunId (..))

installationLimitTable :: Entity.Table Schedule.InstallationLimit
installationLimitTable =
  Entity.mkEntityTable "installation_limit" (O.coerceField Entity.entityIdField) $
    Schedule.InstallationLimit
      <$> O.marshallField Schedule.limitScope limitScopeField
      <*> O.marshallField Schedule.limitEngineers (O.integerField "engineers")
      <*> O.marshallField Schedule.limitCpus (O.integerField "cpus")
      <*> O.marshallField Schedule.limitMemoryMib (O.integerField "memory_mib")
      <*> O.marshallField Schedule.limitDiskGib (O.integerField "disk_gib")
      <*> O.marshallField Schedule.limitVerifierSlots (O.integerField "verifier_slots")
      <*> O.marshallField Schedule.limitPausedAll (O.booleanField "paused_all")
      <*> O.marshallField Schedule.limitPausedBy (O.nullableField (O.prefixField "paused_by" humanIdField))

-- | One row for the installation.
limitScopeField :: O.FieldDefinition O.NotNull T.Text
limitScopeField =
  O.addUniqueConstraint (O.boundedTextField "scope" 32)

providerAccountTable :: Entity.Table Schedule.ProviderAccount
providerAccountTable =
  Entity.mkEntityTable "provider_account" (O.coerceField Entity.entityIdField) $
    Schedule.ProviderAccount
      <$> O.marshallField Schedule.accountName accountNameField
      <*> O.marshallField Schedule.accountLabel (O.boundedTextField "label" 120)
      <*> O.marshallField Schedule.accountConcurrency (O.integerField "concurrency")
      <*> O.marshallField Schedule.accountCooldownUntil (O.nullableField (O.utcTimestampField "cooldown_until"))
      <*> O.marshallField Schedule.accountStrikes (O.integerField "strikes")
      <*> O.marshallField Schedule.accountLastLimit (O.unboundedTextField "last_limit")
      <*> O.marshallField Schedule.accountAllowance (O.nullableField (O.bigIntegerField "allowance"))
      <*> O.marshallField Schedule.accountAllowanceSince (O.utcTimestampField "allowance_since")
      <*> O.marshallField Schedule.accountSignInNeeded (O.nullableField (O.utcTimestampField "sign_in_needed_at"))
      <*> O.marshallField Schedule.accountIncident (O.nullableField (O.unboundedTextField "incident"))
      <*> O.marshallField Schedule.accountHeldSince (O.nullableField (O.utcTimestampField "held_since"))
      <*> O.marshallField Schedule.accountProvider Schedule.providerField
      <*> O.marshallField Schedule.accountAuth Schedule.authKindField
      <*> O.marshallField Schedule.accountDisconnectedAt (O.nullableField (O.utcTimestampField "disconnected_at"))
      <*> O.marshallField Schedule.accountSpendLimitMicros (O.nullableField (O.bigIntegerField "spend_limit_micros"))
      <*> O.marshallField Schedule.accountInvocationCapMicros (O.nullableField (O.bigIntegerField "invocation_cap_micros"))
      <*> O.marshallField Schedule.accountAuthChange (O.nullableField (O.boundedTextField "auth_change" 64))
      <*> O.marshallField Schedule.accountAuthClosedAt (O.nullableField (O.utcTimestampField "auth_change_closed_at"))

-- | Its credentials' name: one account per sign-in.
accountNameField :: O.FieldDefinition O.NotNull T.Text
accountNameField =
  O.addUniqueConstraint (O.boundedTextField "name" 32)

accountIdField :: O.FieldDefinition O.NotNull ProviderAccountId
accountIdField =
  Entity.addPrefixedForeignKeyConstraintTo providerAccountTable "account"

verifierLeaseTable :: Entity.Table Schedule.VerifierLease
verifierLeaseTable =
  Entity.mkEntityTable "verifier_lease" (O.coerceField Entity.entityIdField) $
    Schedule.VerifierLease
      <$> O.marshallField Schedule.leaseSlot leaseSlotField
      <*> O.marshallField Schedule.leaseRun leaseRunField
      <*> O.marshallField Schedule.leaseToken (O.nullableField (O.boundedTextField "token" 64))
      <*> O.marshallField Schedule.leaseState Schedule.leaseStateField
      <*> O.marshallField Schedule.leaseSince (O.utcTimestampField "since")
      <*> O.marshallField Schedule.leaseDetail (O.unboundedTextField "detail")

-- | One row per slot.
leaseSlotField :: O.FieldDefinition O.NotNull Int32
leaseSlotField =
  O.addUniqueConstraint (O.integerField "slot")

leaseRunField :: O.FieldDefinition O.Nullable (Maybe RunId)
leaseRunField =
  O.nullableField (identityField "run_id")
