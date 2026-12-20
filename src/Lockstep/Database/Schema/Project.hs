module Lockstep.Database.Schema.Project
  ( projectTable
  , projectIdField
  , projectConfigurationField
  , engineerTable
  , engineerIdField
  , engineerProjectField
  , engineerIntentField
  , engineerIntentByField
  , engineerPriorityField
  , repositoryTable
  , repositoryEngineerField
  , repositoryPathField
  , repositorySeenGitDirectoryField
  , repositoryCandidateGitDirectoryField
  , mountRequestSequence
  ) where

import Control.Monad ((>=>))
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Fleece (fleeceField)
import Lockstep.Data.HostPath (HostPath, hostPathField)
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.ProjectConfiguration (ProjectConfiguration, configurationField)
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.Schedule (allocationField, allocationFieldNamed, intentField, roleOverridesField)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Database.Schema.Human (humanIdField, workspaceIdField)
import Lockstep.Kernel.Identity (HumanId)
import Lockstep.Kernel.Repository (RepositoryObservation (..))
import Lockstep.Kernel.Schedule (Intent)

projectTable :: Entity.Table Project.Project
projectTable =
  Entity.mkEntityTable "project" (O.coerceField Entity.entityIdField) $
    Project.Project
      <$> O.marshallField Project.projectWorkspaceId workspaceIdField
      <*> O.marshallField Project.projectName Project.projectNameField
      <*> O.marshallField Project.projectDescription Project.projectDescriptionField
      <*> O.marshallField Project.projectConfiguration projectConfigurationField
      <*> O.marshallField Project.projectQueueRevision Project.queueRevisionField

projectConfigurationField :: O.FieldDefinition O.NotNull ProjectConfiguration
projectConfigurationField =
  configurationField

projectIdField :: O.FieldDefinition O.NotNull Project.ProjectId
projectIdField =
  Entity.addForeignKeyConstraintTo projectTable

engineerTable :: Entity.Table Engineer.Engineer
engineerTable =
  Entity.mkEntityTable "engineer" (O.coerceField Entity.entityIdField) $
    Engineer.Engineer
      <$> O.marshallField Engineer.engineerProjectId engineerProjectField
      <*> O.marshallField Engineer.engineerIntent engineerIntentField
      <*> O.marshallField Engineer.engineerIntentBy engineerIntentByField
      <*> O.marshallField Engineer.engineerPriority engineerPriorityField
      <*> O.marshallField Engineer.engineerAllocation allocationField
      <*> O.marshallField Engineer.engineerDefaults (roleOverridesField "defaults")
      <*> O.marshallField Engineer.engineerOverrides (roleOverridesField "overrides")
      <*> O.marshallField Engineer.engineerRefusal engineerRefusalField
      <*> O.marshallField Engineer.engineerRefusedUntil (O.nullableField (O.utcTimestampField "refused_until"))
      <*> O.marshallField Engineer.engineerIntentRevision (O.setDefaultValue (O.integerDefault 0) (O.integerField "intent_revision"))
      <*> O.marshallField Engineer.engineerHeld (allocationFieldNamed "held_allocation")

engineerRefusalField :: O.FieldDefinition O.NotNull T.Text
engineerRefusalField =
  O.setDefaultValue (O.textDefault T.empty) (O.unboundedTextField "refusal")

engineerIntentField :: O.FieldDefinition O.NotNull Intent
engineerIntentField =
  intentField

engineerIntentByField :: O.FieldDefinition O.Nullable (Maybe HumanId)
engineerIntentByField =
  O.nullableField (O.prefixField "intent_by" humanIdField)

-- | Every Engineer that existed before R3 has the same priority: the one made first goes first.
engineerPriorityField :: O.FieldDefinition O.NotNull Int32
engineerPriorityField =
  O.setDefaultValue (O.integerDefault 0) (O.integerField "priority")

-- | One Engineer per project in this release.
engineerProjectField :: O.FieldDefinition O.NotNull Project.ProjectId
engineerProjectField =
  O.addUniqueConstraint projectIdField

engineerIdField :: O.FieldDefinition O.NotNull Engineer.EngineerId
engineerIdField =
  Entity.addForeignKeyConstraintTo engineerTable

{- | One repository per Engineer, and one Engineer per repository: the folder,
its physical Git directory, its common directory and its authoritative remote
are each unique.
-}
repositoryTable :: Entity.Table Repository.Repository
repositoryTable =
  Entity.mkEntityTable "repository" (O.coerceField Entity.entityIdField) $
    Repository.Repository
      <$> O.marshallField Repository.repositoryEngineerId repositoryEngineerField
      <*> O.marshallField Repository.repositoryPath repositoryPathField
      <*> O.marshallField Repository.repositoryOrigin Repository.repositoryOriginField
      <*> O.marshallField Repository.repositoryAuthorizedBy (O.prefixField "authorized_by" humanIdField)
      <*> O.marshallNested Repository.repositorySetup Repository.setupMarshaller
      <*> O.marshallField Repository.repositoryInspection inspectionField
      <*> O.marshallField Repository.repositoryAwaits Repository.mountGenerationField
      <*> O.marshallField Repository.repositoryGrant Repository.folderGrantField
      <*> O.marshallField Repository.repositoryGitIdentity Repository.gitIdentityField
      <*> O.marshallField Repository.repositoryStaged Repository.stagedDirectoryField
      <*> O.marshallField Repository.repositoryWriteGrant (O.nullableField (O.prefixField "write_granted_by" humanIdField))
      <*> O.marshallField Repository.repositoryDevelopmentHead Repository.developmentHeadField
      <*> O.marshallField Repository.repositorySeenGitDirectory repositorySeenGitDirectoryField
      <*> O.marshallField Repository.repositoryCandidateGitDirectory repositoryCandidateGitDirectoryField
      <* O.marshallField (keyOf (Repository.physicalKey . observedPhysical . Repository.inspectionObservation)) (uniqueKeyField "physical_key")
      <* O.marshallField (keyOf (observedCommonDir . Repository.inspectionObservation)) (uniqueKeyField "common_dir")
      <* O.marshallField (Repository.repositoryInspection >=> Repository.remoteKey) (uniqueKeyField "remote_key")

repositorySeenGitDirectoryField :: O.FieldDefinition O.Nullable (Maybe Repository.SeenGitDirectory)
repositorySeenGitDirectoryField =
  Repository.seenGitDirectoryField

repositoryCandidateGitDirectoryField :: O.FieldDefinition O.Nullable (Maybe Repository.SeenGitDirectory)
repositoryCandidateGitDirectoryField =
  Repository.candidateGitDirectoryField

-- | One repository per Engineer.
repositoryEngineerField :: O.FieldDefinition O.NotNull Engineer.EngineerId
repositoryEngineerField =
  O.addUniqueConstraint engineerIdField

keyOf :: (Repository.Inspection -> T.Text) -> Repository.Repository -> Maybe T.Text
keyOf key =
  fmap key . Repository.repositoryInspection

uniqueKeyField :: String -> O.FieldDefinition O.Nullable (Maybe T.Text)
uniqueKeyField name =
  O.nullableField (O.addUniqueConstraint (O.unboundedTextField name))

repositoryPathField :: O.FieldDefinition O.NotNull HostPath
repositoryPathField =
  O.addUniqueConstraint (hostPathField "path")

-- | Numbers the folder requests ('Repository.MountGeneration').
mountRequestSequence :: O.SequenceDefinition
mountRequestSequence =
  O.mkSequenceDefinition "mount_request"

inspectionField :: O.FieldDefinition O.Nullable (Maybe Repository.Inspection)
inspectionField =
  O.nullableField (fleeceField Repository.inspectionSchema "inspection")
