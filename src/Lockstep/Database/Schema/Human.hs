module Lockstep.Database.Schema.Human
  ( humanTable
  , humanIdField
  , workspaceTable
  , workspaceIdField
  , workspaceOwnerField
  , projectsDirectoryField
  ) where

import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.HostPath (HostPath, hostPathField)
import Lockstep.Data.Human qualified as Human
import Lockstep.Data.Workspace qualified as Workspace
import Lockstep.Database.Entity qualified as Entity

humanTable :: Entity.Table Human.Human
humanTable =
  Entity.mkEntityTable "human" (O.coerceField Entity.entityIdField) $
    Human.Human
      <$> O.marshallField Human.humanDisplayName Human.displayNameField
      <*> O.marshallField Human.humanProgressNotices Human.progressNoticesField
      <*> O.marshallField Human.humanQuietFrom (Human.clockTimeField "quiet_from")
      <*> O.marshallField Human.humanQuietUntil (Human.clockTimeField "quiet_until")
      <*> O.marshallField Human.humanBriefingTime (Human.clockTimeField "briefing_time")

humanIdField :: O.FieldDefinition O.NotNull Human.HumanId
humanIdField =
  Entity.addForeignKeyConstraintTo humanTable

workspaceTable :: Entity.Table Workspace.Workspace
workspaceTable =
  Entity.mkEntityTable "workspace" (O.coerceField Entity.entityIdField) $
    Workspace.Workspace
      <$> O.marshallField Workspace.workspaceName Workspace.workspaceNameField
      <*> O.marshallField Workspace.workspaceOwnerId workspaceOwnerField
      <*> O.marshallField Workspace.workspaceProjectsDirectory projectsDirectoryField
      <*> O.marshallField Workspace.workspaceSetupPreference Workspace.setupPreferenceField

-- | One workspace per person in this release.
workspaceOwnerField :: O.FieldDefinition O.NotNull Human.HumanId
workspaceOwnerField =
  O.addUniqueConstraint (Entity.addPrefixedForeignKeyConstraintTo humanTable "owner")

projectsDirectoryField :: O.FieldDefinition O.NotNull HostPath
projectsDirectoryField =
  hostPathField "projects_directory"

workspaceIdField :: O.FieldDefinition O.NotNull Workspace.WorkspaceId
workspaceIdField =
  Entity.addForeignKeyConstraintTo workspaceTable
