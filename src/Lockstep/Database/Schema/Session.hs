module Lockstep.Database.Schema.Session
  ( sessionTable
  , sessionTokenDigestField
  , sessionRevokedAtField
  , launchGrantTable
  , grantTokenDigestField
  , grantConsumedAtField
  ) where

import Data.Time qualified as Time
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Session qualified as Session
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Database.Schema.Human (humanIdField)

sessionTable :: Entity.Table Session.Session
sessionTable =
  Entity.mkEntityTable "session" (O.coerceField Entity.entityIdField) $
    Session.Session
      <$> O.marshallField Session.sessionHumanId humanIdField
      <*> O.marshallField Session.sessionTokenDigest sessionTokenDigestField
      <*> O.marshallField Session.sessionExpiresAt (O.utcTimestampField "expires_at")
      <*> O.marshallField Session.sessionRevokedAt sessionRevokedAtField

sessionTokenDigestField :: O.FieldDefinition O.NotNull Session.TokenDigest
sessionTokenDigestField =
  O.addUniqueConstraint Session.tokenDigestField

sessionRevokedAtField :: O.FieldDefinition O.Nullable (Maybe Time.UTCTime)
sessionRevokedAtField =
  O.nullableField (O.utcTimestampField "revoked_at")

launchGrantTable :: Entity.Table Session.LaunchGrant
launchGrantTable =
  Entity.mkEntityTable "launch_grant" (O.coerceField Entity.entityIdField) $
    Session.LaunchGrant
      <$> O.marshallField Session.grantHumanId humanIdField
      <*> O.marshallField Session.grantTokenDigest grantTokenDigestField
      <*> O.marshallField Session.grantExpiresAt (O.utcTimestampField "expires_at")
      <*> O.marshallField Session.grantConsumedAt grantConsumedAtField

grantTokenDigestField :: O.FieldDefinition O.NotNull Session.TokenDigest
grantTokenDigestField =
  O.addUniqueConstraint Session.tokenDigestField

grantConsumedAtField :: O.FieldDefinition O.Nullable (Maybe Time.UTCTime)
grantConsumedAtField =
  O.nullableField (O.utcTimestampField "consumed_at")
