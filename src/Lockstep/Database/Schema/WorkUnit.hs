module Lockstep.Database.Schema.WorkUnit
  ( workUnitTable
  , workUnitProjectField
  , workUnitTitleField
  , workUnitDescriptionField
  , workUnitAcceptanceField
  , dependencyTable
  , dependencyProjectField
  , dependencyUnitField
  , dependencyPrerequisiteField
  ) where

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

{- | A unit's project and id are unique together so that dependencies can
refer to both: a dependency cannot join units of different projects.
-}
workUnitTable :: Entity.Table WorkUnit.WorkUnit
workUnitTable =
  O.addTableConstraints
    [ O.uniqueConstraint (O.fieldName workUnitProjectField :| [O.fieldName Entity.entityIdField])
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

-- | Which kind of source, and its reference: for a direct request, the person who made it.
data SourceKind
  = DirectRequestSource
  deriving (Bounded, Enum, Eq)

sourceKindText :: SourceKind -> T.Text
sourceKindText kind =
  case kind of
    DirectRequestSource -> T.pack "direct"

sourceMarshaller :: O.SqlMarshaller WorkUnit.WorkSource WorkUnit.WorkSource
sourceMarshaller =
  let
    requester (WorkUnit.DirectRequest human) =
      human
  in
    WorkUnit.DirectRequest
      <$> O.marshallField requester (O.prefixField "requested_by" humanIdField)
      <* O.marshallField (const DirectRequestSource) (enumField sourceKindText "source_kind")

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
