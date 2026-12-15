-- | The tables of R5's Bard: numbered project events, their counter, briefings, what they covered and check-ins.
module Lockstep.Database.Schema.Bard
  ( projectEventTable
  , eventSequenceField
  , eventProjectField
  , eventCounterTable
  , briefingTable
  , briefingHumanField
  , briefingProjectField
  , briefingStateField
  , briefingInvocationField
  , briefingCoverTable
  , coverBriefingField
  , coverProjectField
  , checkpointTable
  , checkpointHumanField
  , checkpointProjectField
  ) where

import Data.List.NonEmpty (NonEmpty ((:|)))
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Bard qualified as Bard
import Lockstep.Data.Identity (identityField)
import Lockstep.Data.Text (enumField)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Database.Schema.Human (humanIdField)
import Lockstep.Database.Schema.Project (projectIdField)
import Lockstep.Kernel.Identity (BriefingId (..), HumanId, InvocationId (..), ProjectId, RunId (..), WorkUnitId (..))

-- | Each event's number is unique: the counter gave it.
projectEventTable :: Entity.Table Bard.ProjectEvent
projectEventTable =
  O.addTableConstraints [O.uniqueConstraint (O.fieldName eventSequenceField :| [])]
    . O.addTableIndexes [O.nonUniqueIndex (O.fieldName eventProjectField :| [O.fieldName eventSequenceField])]
    . Entity.mkEntityTable "project_event" (O.coerceField Entity.entityIdField)
    $ Bard.ProjectEvent
      <$> O.marshallField Bard.eventSequence eventSequenceField
      <*> O.marshallField Bard.eventProject eventProjectField
      <*> O.marshallField Bard.eventKind (enumField Bard.eventKindText "kind")
      <*> O.marshallField Bard.eventUnit (O.nullableField (identityField "work_unit_id"))
      <*> O.marshallField Bard.eventRun (O.nullableField (identityField "run_id"))
      <*> O.marshallField Bard.eventText (O.unboundedTextField "text")

eventSequenceField :: O.FieldDefinition O.NotNull Int64
eventSequenceField =
  O.bigIntegerField "sequence"

eventProjectField :: O.FieldDefinition O.NotNull ProjectId
eventProjectField =
  projectIdField

eventCounterTable :: Entity.Table Bard.EventCounter
eventCounterTable =
  Entity.mkEntityTable "event_counter" (O.coerceField Entity.entityIdField) $
    Bard.EventCounter
      <$> O.marshallField Bard.counterLast (O.bigIntegerField "last")

briefingTable :: Entity.Table Bard.Briefing
briefingTable =
  O.addTableIndexes [O.nonUniqueIndex (O.fieldName briefingProjectField :| [])]
    . Entity.mkEntityTable "briefing" (O.coerceField Entity.entityIdField)
    $ Bard.Briefing
      <$> O.marshallField Bard.briefingHuman briefingHumanField
      <*> O.marshallField Bard.briefingProject briefingProjectField
      <*> O.marshallField Bard.briefingFrom (O.bigIntegerField "from_sequence")
      <*> O.marshallField Bard.briefingTo (O.bigIntegerField "to_sequence")
      <*> O.marshallField Bard.briefingTopic (O.unboundedTextField "topic")
      <*> O.marshallField Bard.briefingSources (O.unboundedTextField "sources")
      <*> O.marshallField Bard.briefingState briefingStateField
      <*> O.marshallField Bard.briefingDetail (O.unboundedTextField "detail")
      <*> O.marshallField Bard.briefingOutput (O.nullableField (O.unboundedTextField "output"))
      <*> O.marshallField Bard.briefingInvocation briefingInvocationField
      <*> O.marshallField Bard.briefingFinishedAt (O.nullableField (O.utcTimestampField "finished_at"))
      <*> O.marshallField Bard.briefingOmitted (O.nullableField (O.unboundedTextField "omitted"))

briefingHumanField :: O.FieldDefinition O.NotNull HumanId
briefingHumanField =
  humanIdField

-- | None: a briefing of all the person's projects.
briefingProjectField :: O.FieldDefinition O.Nullable (Maybe ProjectId)
briefingProjectField =
  O.nullableField projectIdField

-- | One cover per briefing and project.
briefingCoverTable :: Entity.Table Bard.BriefingCover
briefingCoverTable =
  O.addTableConstraints [O.uniqueConstraint (O.fieldName coverBriefingField :| [O.fieldName coverProjectField])]
    . Entity.mkEntityTable "briefing_cover" (O.coerceField Entity.entityIdField)
    $ Bard.BriefingCover
      <$> O.marshallField Bard.coverBriefing coverBriefingField
      <*> O.marshallField Bard.coverProject coverProjectField
      <*> O.marshallField Bard.coverFrom (O.bigIntegerField "from_sequence")
      <*> O.marshallField Bard.coverTo (O.bigIntegerField "to_sequence")

coverBriefingField :: O.FieldDefinition O.NotNull BriefingId
coverBriefingField =
  identityField "briefing_id"

coverProjectField :: O.FieldDefinition O.NotNull ProjectId
coverProjectField =
  projectIdField

briefingStateField :: O.FieldDefinition O.NotNull Bard.BriefingState
briefingStateField =
  enumField Bard.briefingStateText "state"

briefingInvocationField :: O.FieldDefinition O.Nullable (Maybe InvocationId)
briefingInvocationField =
  O.nullableField (identityField "invocation_id")

-- | One checkpoint per person and project.
checkpointTable :: Entity.Table Bard.Checkpoint
checkpointTable =
  O.addTableConstraints [O.uniqueConstraint (O.fieldName checkpointHumanField :| [O.fieldName checkpointProjectField])]
    . Entity.mkEntityTable "checkpoint" (O.coerceField Entity.entityIdField)
    $ Bard.Checkpoint
      <$> O.marshallField Bard.checkpointHuman checkpointHumanField
      <*> O.marshallField Bard.checkpointProject checkpointProjectField
      <*> O.marshallField Bard.checkpointSequence (O.bigIntegerField "sequence")
      <*> O.marshallField Bard.checkpointBriefing (O.nullableField (identityField "briefing_id" :: O.FieldDefinition O.NotNull BriefingId))

checkpointHumanField :: O.FieldDefinition O.NotNull HumanId
checkpointHumanField =
  humanIdField

checkpointProjectField :: O.FieldDefinition O.NotNull ProjectId
checkpointProjectField =
  projectIdField
