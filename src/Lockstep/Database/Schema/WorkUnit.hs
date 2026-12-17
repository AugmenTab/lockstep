module Lockstep.Database.Schema.WorkUnit
  ( workUnitTable
  , workUnitProjectField
  , workUnitTitleField
  , workUnitDescriptionField
  , workUnitAcceptanceField
  , workUnitPlanEntryField
  , workUnitAmendedByField
  , dependencyTable
  , dependencyProjectField
  , dependencyUnitField
  , dependencyPrerequisiteField
  ) where

import Data.Bifunctor (first)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Dependency qualified as Dependency
import Lockstep.Data.Identity (identityField)
import Lockstep.Data.Project (ProjectId)
import Lockstep.Data.Text (enumField)
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Database.Schema.Human (humanIdField)
import Lockstep.Database.Schema.Project (projectIdField)
import Lockstep.Kernel.Identity (MessageId (..), PlanId (..))
import Lockstep.Kernel.Plan (EntryKey, entryKeyFromText, entryKeyText)

{- | A unit's project and id are unique together so that dependencies can
refer to both: a dependency cannot join units of different projects.
-}
workUnitTable :: Entity.Table WorkUnit.WorkUnit
workUnitTable =
  O.addTableConstraints
    [ O.uniqueConstraint (O.fieldName workUnitProjectField :| [O.fieldName Entity.entityIdField])
    , O.uniqueConstraint (O.fieldName workUnitProjectField :| [O.fieldName workUnitPlanEntryField])
    , O.uniqueConstraint (O.fieldName sourceMessageField :| [O.fieldName sourceProposalField])
    ]
    . O.addTableIndexes
      [ O.nonUniqueIndex (O.fieldName workUnitProjectField :| [O.fieldName WorkUnit.columnField, O.fieldName WorkUnit.positionField])
      ]
    $ Entity.mkEntityTable "work_unit" (O.coerceField Entity.entityIdField)
    $ WorkUnit.WorkUnit
      <$> O.marshallField WorkUnit.workUnitProjectId workUnitProjectField
      <*> O.marshallField WorkUnit.workUnitTitle workUnitTitleField
      <*> O.marshallField WorkUnit.workUnitDescription workUnitDescriptionField
      <*> O.marshallField WorkUnit.workUnitAcceptance workUnitAcceptanceField
      <*> O.marshallField WorkUnit.workUnitColumn WorkUnit.columnField
      <*> O.marshallField WorkUnit.workUnitPosition WorkUnit.positionField
      <*> O.marshallField WorkUnit.workUnitRevision WorkUnit.revisionField
      <*> O.marshallNested WorkUnit.workUnitSource sourceMarshaller
      <*> O.marshallField WorkUnit.workUnitAmendedBy workUnitAmendedByField

-- | The later plan revision that governs a plan's unit ('WorkUnit.governingPlan').
workUnitAmendedByField :: O.FieldDefinition O.Nullable (Maybe PlanId)
workUnitAmendedByField =
  O.nullableField (identityField "amended_by_plan_id")

workUnitProjectField :: O.FieldDefinition O.NotNull ProjectId
workUnitProjectField =
  projectIdField

workUnitTitleField :: O.FieldDefinition O.NotNull WorkUnit.WorkUnitTitle
workUnitTitleField =
  WorkUnit.workUnitTitleField

workUnitDescriptionField :: O.FieldDefinition O.NotNull T.Text
workUnitDescriptionField =
  O.unboundedTextField "description"

workUnitAcceptanceField :: O.FieldDefinition O.NotNull T.Text
workUnitAcceptanceField =
  O.unboundedTextField "acceptance"

{- | Which kind of source, and its references: who put the unit in the queue;
for a plan's entry, the plan revision and the entry's key; for the
conversation, its message.
-}
data SourceKind
  = DirectRequestSource
  | PlanEntrySource
  | ConversationMessageSource
  deriving (Bounded, Enum, Eq)

sourceKindText :: SourceKind -> T.Text
sourceKindText kind =
  T.pack $
    case kind of
      DirectRequestSource -> "direct"
      PlanEntrySource -> "plan"
      ConversationMessageSource -> "conversation"

sourceMarshaller :: O.SqlMarshaller WorkUnit.WorkSource WorkUnit.WorkSource
sourceMarshaller =
  O.marshallPartial $
    toSource
      <$> O.marshallField kindOf (enumField sourceKindText "source_kind")
      <*> O.marshallField WorkUnit.workSourceHuman (O.prefixField "requested_by" humanIdField)
      <*> O.marshallField planOf (O.nullableField (identityField "source_plan_id"))
      <*> O.marshallField entryOf workUnitPlanEntryField
      <*> O.marshallField messageOf sourceMessageField
      <*> O.marshallField proposalOf sourceProposalField
 where
  kindOf source =
    case source of
      WorkUnit.DirectRequest _ -> DirectRequestSource
      WorkUnit.PlanSource {} -> PlanEntrySource
      WorkUnit.ConversationSource {} -> ConversationMessageSource
  planOf source =
    case source of
      WorkUnit.PlanSource _ plan _ -> Just plan
      _ -> Nothing
  entryOf source =
    case source of
      WorkUnit.PlanSource _ _ key -> Just key
      _ -> Nothing
  messageOf source =
    case source of
      WorkUnit.ConversationSource _ message _ -> Just message
      _ -> Nothing
  proposalOf source =
    case source of
      WorkUnit.ConversationSource _ _ proposal -> proposal
      _ -> Nothing
  toSource kind human plan entry message proposal =
    case (kind, plan, entry, message, proposal) of
      (DirectRequestSource, Nothing, Nothing, Nothing, Nothing) -> Right (WorkUnit.DirectRequest human)
      (PlanEntrySource, Just p, Just e, Nothing, Nothing) -> Right (WorkUnit.PlanSource human p e)
      (ConversationMessageSource, Nothing, Nothing, Just m, index) -> Right (WorkUnit.ConversationSource human m index)
      _ -> Left "a Work Unit's source does not match its kind"

sourceMessageField :: O.FieldDefinition O.Nullable (Maybe MessageId)
sourceMessageField =
  O.nullableField (identityField "source_message_id")

sourceProposalField :: O.FieldDefinition O.Nullable (Maybe Int32)
sourceProposalField =
  O.nullableField (O.integerField "source_proposal_index")

{- | The plan entry a unit was made from: one unit per entry key per project
(the table's unique constraint), so approving a plan twice never makes two.
-}
workUnitPlanEntryField :: O.FieldDefinition O.Nullable (Maybe EntryKey)
workUnitPlanEntryField =
  O.nullableField $
    O.convertField
      (O.tryConvertSqlType entryKeyText (first T.unpack . entryKeyFromText))
      (O.boundedTextField "plan_entry" 64)

dependencyTable :: Entity.Table Dependency.Dependency
dependencyTable =
  let
    unitTable = O.tableIdentifier workUnitTable
    sameProject local =
      O.foreignKeyConstraint
        unitTable
        ( O.foreignReference (O.fieldName dependencyProjectField) (O.fieldName workUnitProjectField)
            :| [O.foreignReference (O.fieldName local) (O.fieldName Entity.entityIdField)]
        )
  in
    O.addTableConstraints
      [ sameProject dependencyUnitField
      , sameProject dependencyPrerequisiteField
      , O.uniqueConstraint (O.fieldName dependencyUnitField :| [O.fieldName dependencyPrerequisiteField])
      ]
      . O.addTableIndexes [O.nonUniqueIndex (O.fieldName dependencyProjectField :| [])]
      $ Entity.mkEntityTable "work_unit_dependency" (O.coerceField Entity.entityIdField)
      $ Dependency.Dependency
        <$> O.marshallField Dependency.dependencyProjectId dependencyProjectField
        <*> O.marshallField Dependency.dependencyUnitId dependencyUnitField
        <*> O.marshallField Dependency.dependencyPrerequisiteId dependencyPrerequisiteField
        <*> O.marshallField Dependency.dependencyKind Dependency.dependencyKindField

dependencyProjectField :: O.FieldDefinition O.NotNull ProjectId
dependencyProjectField =
  projectIdField

dependencyUnitField :: O.FieldDefinition O.NotNull WorkUnit.WorkUnitId
dependencyUnitField =
  identityField "unit_id"

dependencyPrerequisiteField :: O.FieldDefinition O.NotNull WorkUnit.WorkUnitId
dependencyPrerequisiteField =
  identityField "prerequisite_id"
