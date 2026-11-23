{- | Storage for phase-gate signoffs (Phase 6 Update 5, owner decision
DG08-U4-1). Each signoff authorizes entry into one gated phase on one gate
prerequisite as one approved content digest states it. A row is written once
and never changed: a later revision that changes the prerequisite leaves the
old signoff as history and needs a new one. At most one row per project,
prerequisite, phase and digest; writers are serialized by 'lockSignoffs'.
-}
module Lockstep.Persistence.PhaseSignoffs
  ( SignoffRow (..)
  , lockSignoffs
  , insertSignoff
  , findSignoffByKey
  , findSignoffFor
  , projectSignoffs
  ) where

import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql
import Text.Show (Show)

import Lockstep.Kernel.Identity (PlanRevisionId (..), ProjectId (..), TaskId (..), TransactionId (..), Uuid)
import Lockstep.Persistence.Entity (identityField)

data SignoffRow
  = SignoffRow
  { signoffRowId :: Uuid
  , signoffRowKey :: T.Text
  , signoffRowRequestDigest :: T.Text
  , signoffRowProject :: ProjectId
  , signoffRowRevision :: PlanRevisionId
  -- ^ The effective revision when it was recorded (history; validity is the digest's).
  , signoffRowPrerequisiteKey :: T.Text
  , signoffRowPrerequisiteTask :: TaskId
  , signoffRowPhase :: T.Text
  , signoffRowDigest :: T.Text
  -- ^ The prerequisite unit's content digest in that revision: what was signed off.
  , signoffRowSource :: T.Text
  -- ^ @done@ (recorded with the person's Done) or @signoff@ (the person's own signoff).
  , signoffRowTransaction :: Maybe TransactionId
  , signoffRowActor :: T.Text
  }
  deriving (Eq, Show)

signoffTable :: O.TableDefinition O.NoKey SignoffRow SignoffRow
signoffTable =
  O.mkTableDefinitionWithoutKey "lockstep_phase_signoffs" $
    SignoffRow
      <$> O.marshallField signoffRowId (O.uuidField "id")
      <*> O.marshallField signoffRowKey signoffKeyField
      <*> O.marshallField signoffRowRequestDigest (O.unboundedTextField "request_digest")
      <*> O.marshallField signoffRowProject signoffProjectField
      <*> O.marshallField signoffRowRevision (identityField "revision_id")
      <*> O.marshallField signoffRowPrerequisiteKey signoffPrerequisiteField
      <*> O.marshallField signoffRowPrerequisiteTask (identityField "prerequisite_task_id")
      <*> O.marshallField signoffRowPhase signoffPhaseField
      <*> O.marshallField signoffRowDigest signoffDigestField
      <*> O.marshallField signoffRowSource (O.unboundedTextField "source")
      <*> O.marshallField signoffRowTransaction (O.nullableField (identityField "transaction_id"))
      <*> O.marshallField signoffRowActor (O.unboundedTextField "actor")

signoffKeyField :: O.FieldDefinition O.NotNull T.Text
signoffKeyField =
  O.unboundedTextField "idempotency_key"

signoffProjectField :: O.FieldDefinition O.NotNull ProjectId
signoffProjectField =
  identityField "project_id"

signoffPrerequisiteField :: O.FieldDefinition O.NotNull T.Text
signoffPrerequisiteField =
  O.unboundedTextField "prerequisite_key"

signoffPhaseField :: O.FieldDefinition O.NotNull T.Text
signoffPhaseField =
  O.unboundedTextField "gated_phase"

signoffDigestField :: O.FieldDefinition O.NotNull T.Text
signoffDigestField =
  O.unboundedTextField "prerequisite_digest"

{- | Serializes signoff writers (the person's Done and the person's signoff)
until the transaction ends; reads stay possible. Always taken after any other
lock the writer holds. The table has no foreign key into a table writers lock
EXCLUSIVE (projects, tasks), so an insert here waits on no such lock either
(R-U5-A1: otherwise a Done holding its transaction row would wait on
lockTasks while an approval holding lockTasks waits on that row).
-}
lockSignoffs :: O.MonadOrville m => m ()
lockSignoffs =
  O.executeVoid O.OtherQuery (RawSql.fromString "LOCK TABLE lockstep_phase_signoffs IN EXCLUSIVE MODE")

insertSignoff :: O.MonadOrville m => SignoffRow -> m ()
insertSignoff =
  O.insertEntity signoffTable

findSignoffByKey :: O.MonadOrville m => T.Text -> m (Maybe SignoffRow)
findSignoffByKey k =
  O.findFirstEntityBy signoffTable (O.where_ (O.fieldEquals signoffKeyField k))

-- | The signoff of exactly this requirement, if one is recorded.
findSignoffFor :: O.MonadOrville m => ProjectId -> T.Text -> T.Text -> T.Text -> m (Maybe SignoffRow)
findSignoffFor project prerequisite phase digest =
  O.findFirstEntityBy
    signoffTable
    ( O.where_
        ( O.fieldEquals signoffProjectField project
            `O.andExpr` O.fieldEquals signoffPrerequisiteField prerequisite
            `O.andExpr` O.fieldEquals signoffPhaseField phase
            `O.andExpr` O.fieldEquals signoffDigestField digest
        )
    )

-- | Every signoff of a project.
projectSignoffs :: O.MonadOrville m => ProjectId -> m [SignoffRow]
projectSignoffs project =
  O.findEntitiesBy signoffTable (O.where_ (O.fieldEquals signoffProjectField project))
