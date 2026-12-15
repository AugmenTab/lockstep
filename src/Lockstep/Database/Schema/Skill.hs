-- | The tables of R5's Skills, and the projects that turned one off.
module Lockstep.Database.Schema.Skill
  ( skillTable
  , skillProjectField
  , skillSeedField
  , skillOffTable
  , skillOffSkillField
  , skillOffProjectField
  ) where

import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Text qualified as T
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Fleece (fleeceField)
import Lockstep.Data.Identity (identityField)
import Lockstep.Data.Skill qualified as Skill
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Database.Schema.Human (humanIdField)
import Lockstep.Database.Schema.Project (projectIdField)
import Lockstep.Kernel.Engineering (roleText)
import Lockstep.Kernel.Identity (ProjectId, SkillId)

skillTable :: Entity.Table Skill.Skill
skillTable =
  O.addTableConstraints [O.uniqueConstraint (O.fieldName skillSeedField :| [])]
    . Entity.mkEntityTable "skill" (O.coerceField Entity.entityIdField)
    $ Skill.Skill
      <$> O.marshallField Skill.skillName (O.boundedTextField "name" (fromIntegral Skill.skillNameLimit))
      <*> O.marshallField Skill.skillDescription (O.unboundedTextField "description")
      <*> O.marshallField Skill.skillText (O.unboundedTextField "instructions")
      <*> O.marshallField Skill.skillEnabled (O.booleanField "enabled")
      <*> O.marshallField Skill.skillActivities (fleeceField (FC.list (FC.boundedEnum roleText)) "activities")
      <*> O.marshallField Skill.skillProject skillProjectField
      <*> O.marshallField Skill.skillRevision (O.integerField "revision")
      <*> O.marshallField Skill.skillUpdatedBy (O.nullableField (O.prefixField "updated_by" humanIdField))
      <*> O.marshallField Skill.skillSeed skillSeedField

skillProjectField :: O.FieldDefinition O.Nullable (Maybe ProjectId)
skillProjectField =
  O.nullableField (O.prefixField "for" projectIdField)

skillSeedField :: O.FieldDefinition O.Nullable (Maybe T.Text)
skillSeedField =
  O.nullableField (O.boundedTextField "seed" 64)

-- | One row per project and installation Skill it does not use.
skillOffTable :: Entity.Table Skill.SkillOff
skillOffTable =
  O.addTableConstraints [O.uniqueConstraint (O.fieldName skillOffSkillField :| [O.fieldName skillOffProjectField])]
    . Entity.mkEntityTable "skill_off" (O.coerceField Entity.entityIdField)
    $ Skill.SkillOff
      <$> O.marshallField Skill.offSkill skillOffSkillField
      <*> O.marshallField Skill.offProject skillOffProjectField

skillOffSkillField :: O.FieldDefinition O.NotNull SkillId
skillOffSkillField =
  identityField "skill_id"

skillOffProjectField :: O.FieldDefinition O.NotNull ProjectId
skillOffProjectField =
  projectIdField
