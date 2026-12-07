{- | Startup migration with two safeguards. A database that holds the previous
Lockstep's schema is refused outright: the reset never migrates, alters or
reads it. Otherwise Orville plans the migration from the schema definitions,
and a plan that would drop a table or column or change a column's type is
refused before anything runs.
-}
module Lockstep.Database.Migrate
  ( MigrationRefusal (..)
  , renderMigrationRefusal
  , migrate
  , destructiveStep
  ) where

import Data.List qualified as L
import Data.Maybe (mapMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.AutoMigration qualified as AM
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql

import Lockstep.Database.Schema (lockstepSchema)

data MigrationRefusal
  = LegacyDatabase
  | DestructivePlan [T.Text]
  deriving (Eq)

renderMigrationRefusal :: MigrationRefusal -> T.Text
renderMigrationRefusal refusal =
  case refusal of
    LegacyDatabase ->
      T.pack
        "This database holds the previous Lockstep's data (lockstep_schema_migrations). The reset uses its own database and never migrates the old one; check the database settings in the configuration file."
    DestructivePlan steps ->
      T.pack "The schema migration would remove or rewrite data, so it was not run:\n" <> T.unlines steps

migrate :: O.MonadOrville m => m (Either MigrationRefusal ())
migrate = do
  legacy <- legacyMarkerPresent
  if legacy
    then pure (Left LegacyDatabase)
    else do
      plan <- AM.generateMigrationPlan AM.defaultOptions lockstepSchema
      case mapMaybe destructiveStep (AM.migrationPlanSteps plan) of
        [] -> Right <$> AM.executeMigrationPlan AM.defaultOptions plan
        steps -> pure (Left (DestructivePlan steps))

-- | The step's SQL when it would drop a table or column or change a column's type.
destructiveStep :: AM.MigrationStep -> Maybe T.Text
destructiveStep step =
  let
    statement = TE.decodeUtf8Lenient (RawSql.toExampleBytes step)
    upper = T.toUpper statement
    markers = fmap T.pack ["DROP TABLE", "DROP COLUMN", " TYPE ", "TRUNCATE", "DELETE FROM"]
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
