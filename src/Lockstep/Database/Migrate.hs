{- | Startup migration, with three safeguards.

1. A database that holds the previous Lockstep's schema is refused outright:
   the reset never migrates, alters or reads it.

2. Orville's automatic migration drops a table, sequence, function, extension
   or column only when the schema asks for it (a @SchemaDrop…@ item, or
   'O.dropColumns' on a table). 'schemaDrops' lists such requests, and a schema
   with any is refused before the database is even read.

3. Otherwise the plan Orville derives from the definitions and the database is
   inspected before anything runs: a step that would change an existing
   column's type (which can rewrite or truncate stored values) or drop
   anything is refused, and nothing runs. The other steps create tables,
   columns (with defaults), indexes, constraints and triggers.

Orville runs the plan's steps under its migration lock, in one transaction.
-}
module Lockstep.Database.Migrate
  ( MigrationRefusal (..)
  , renderMigrationRefusal
  , migrate
  , migrateSchema
  , schemaDrops
  , destructiveStep
  ) where

import Data.List qualified as L
import Data.Maybe (mapMaybe)
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.AutoMigration qualified as AM
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql

import Lockstep.Database.Schema (lockstepSchema)

data MigrationRefusal
  = LegacyDatabase
  | DropRequested [T.Text]
  | DestructivePlan [T.Text]
  deriving (Eq)

renderMigrationRefusal :: MigrationRefusal -> T.Text
renderMigrationRefusal refusal =
  case refusal of
    LegacyDatabase ->
      T.pack
        "This database holds the previous Lockstep's data (lockstep_schema_migrations). The reset uses its own database and never migrates the old one; check the database settings in the configuration file."
    DropRequested items ->
      T.pack "The schema asks to drop stored data, which this release never does:\n" <> T.unlines items
    DestructivePlan steps ->
      T.pack "The schema migration would remove or rewrite stored data, so it was not run:\n" <> T.unlines steps

migrate :: O.MonadOrville m => m (Either MigrationRefusal ())
migrate =
  migrateSchema lockstepSchema

-- | 'migrate' for any schema (tests use others).
migrateSchema :: O.MonadOrville m => [AM.SchemaItem] -> m (Either MigrationRefusal ())
migrateSchema schema =
  case schemaDrops schema of
    drops@(_ : _) -> pure (Left (DropRequested drops))
    [] -> do
      legacy <- legacyMarkerPresent
      if legacy
        then pure (Left LegacyDatabase)
        else do
          plan <- AM.generateMigrationPlan AM.defaultOptions schema
          case mapMaybe destructiveStep (AM.migrationPlanSteps plan) of
            [] -> Right <$> AM.executeMigrationPlan AM.defaultOptions plan
            steps -> pure (Left (DestructivePlan steps))

-- | Every drop the schema asks Orville for.
schemaDrops :: [AM.SchemaItem] -> [T.Text]
schemaDrops =
  let
    named kind item = T.pack (kind <> " " <> AM.schemaItemSummary item)
    drops item =
      case item of
        AM.SchemaTable table ->
          [ T.pack ("column " <> column <> " of " <> AM.schemaItemSummary item)
          | column <- Set.toList (O.columnsToDrop table)
          ]
        AM.SchemaDropTable _ -> [named "drop" item]
        AM.SchemaDropSequence _ -> [named "drop" item]
        AM.SchemaDropFunction _ -> [named "drop" item]
        AM.SchemaDropExtension _ -> [named "drop" item]
        AM.SchemaSequence _ -> []
        AM.SchemaFunction _ -> []
        AM.SchemaExtension _ -> []
  in
    L.concatMap drops

{- | The step's SQL when it would change a column's type or drop anything (a
column, table, sequence, function or extension; with safeguard 2 in place,
only a column's type can reach here).
-}
destructiveStep :: AM.MigrationStep -> Maybe T.Text
destructiveStep step =
  let
    statement = TE.decodeUtf8Lenient (RawSql.toExampleBytes step)
    upper = T.toUpper statement
    markers = fmap T.pack ["DROP TABLE", "DROP COLUMN", "DROP SEQUENCE", "DROP FUNCTION", "DROP EXTENSION", " TYPE ", "TRUNCATE", "DELETE FROM"]
  in
    if L.any (`T.isInfixOf` upper) markers
      then Just statement
      else Nothing

legacyMarkerPresent :: O.MonadOrville m => m Bool
legacyMarkerPresent = do
  rows <-
    O.executeAndDecode
      O.SelectQuery
      (RawSql.fromString "SELECT count(*)::integer AS present FROM pg_catalog.pg_tables WHERE schemaname = 'public' AND tablename = 'lockstep_schema_migrations'")
      (O.annotateSqlMarshallerEmptyAnnotation (O.marshallField id (O.integerField "present")))
  pure (L.any (> (0 :: Int32)) rows)
