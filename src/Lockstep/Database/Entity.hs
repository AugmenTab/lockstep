{-# LANGUAGE RoleAnnotations #-}
{-# LANGUAGE TypeFamilies #-}

{- | Artificer's shared Entity: a domain record with its typed key and the
row's metadata. Keys are UUIDs the database generates on insert
(@gen_random_uuid()@), so a record is written without its key and read back
with it.
-}
module Lockstep.Database.Entity
  ( Entity (..)
  , EntityKey
  , Table
  , mkEntityTable
  , addForeignKeyConstraintTo
  , addPrefixedForeignKeyConstraintTo
  , entityIdField
  , insertedAtField
  , updatedAtField
  ) where

import Data.Coerce (Coercible)
import Data.Time qualified as Time
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr
import Orville.PostgreSQL.Marshall qualified as Marshall
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql

import Lockstep.Database.Functions (updateUpdatedAtFunction)
import Lockstep.Database.Triggers (updatedAtTrigger)
import Lockstep.Kernel.Identity (UUID)

type role Entity nominal

data Entity entity
  = Entity
  { entityKey :: EntityKey entity
  , entityInsertedAt :: Time.UTCTime
  , entityUpdatedAt :: Time.UTCTime
  , entity :: entity
  }

type family EntityKey entity

type Table entity =
  O.TableDefinition (O.HasKey (EntityKey entity)) entity (Entity entity)

mkEntityTable ::
  String ->
  O.FieldDefinition O.NotNull (EntityKey writeEntity) ->
  O.SqlMarshaller writeEntity writeEntity ->
  Table writeEntity
mkEntityTable tableName idField =
  O.addTableTriggers [updatedAtTrigger updateUpdatedAtFunction]
    . O.mkTableDefinition tableName (O.primaryKey idField)
    . entityMarshaller idField

-- | A field referring to the table's key, named @<table>_id@.
addForeignKeyConstraintTo ::
  Coercible UUID key =>
  O.TableDefinition (O.HasKey key) writeEntity (Entity writeEntity) ->
  O.FieldDefinition O.NotNull key
addForeignKeyConstraintTo foreignTable =
  addPrefixedForeignKeyConstraintTo
    foreignTable
    (O.tableIdUnqualifiedNameString (O.tableIdentifier foreignTable))

-- | A field referring to the table's key, named @<prefix>_id@.
addPrefixedForeignKeyConstraintTo ::
  Coercible UUID key =>
  O.TableDefinition (O.HasKey key) writeEntity (Entity writeEntity) ->
  String ->
  O.FieldDefinition O.NotNull key
addPrefixedForeignKeyConstraintTo foreignTable prefix =
  Marshall.addForeignKeyConstraint
    (O.tableIdentifier foreignTable)
    (O.fieldName entityIdField)
    (O.prefixField prefix (O.coerceField (O.uuidField "id")))

entityMarshaller ::
  O.FieldDefinition O.NotNull (EntityKey entity) ->
  O.SqlMarshaller entity entity ->
  O.SqlMarshaller entity (Entity entity)
entityMarshaller idField marshaller =
  Entity
    <$> O.marshallReadOnlyField idField
    <*> O.marshallReadOnlyField insertedAtField
    <*> O.marshallReadOnlyField updatedAtField
    <*> marshaller

-- | The key column: a UUID the database generates.
entityIdField :: O.FieldDefinition O.NotNull UUID
entityIdField =
  defaulted "gen_random_uuid()" (O.uuidField "id")

insertedAtField :: O.FieldDefinition O.NotNull Time.UTCTime
insertedAtField =
  defaulted "now()" (O.utcTimestampField "inserted_at")

updatedAtField :: O.FieldDefinition O.NotNull Time.UTCTime
updatedAtField =
  defaulted "now()" (O.utcTimestampField "updated_at")

defaulted :: String -> O.FieldDefinition O.NotNull a -> O.FieldDefinition O.NotNull a
defaulted expression =
  let
    valueExpression :: Expr.ValueExpression
    valueExpression = RawSql.unsafeSqlExpression expression
  in
    O.setDefaultValue (O.rawSqlDefault valueExpression)
