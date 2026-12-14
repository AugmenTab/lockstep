{- | The installation settings saved here: the workspace's defaults
(General), the owner's names (People) and the owner's notification
preferences (Notifications). Each save sets only its own columns, so it never
writes back other values from the page it was made on.
-}
module Lockstep.Settings
  ( saveGeneral
  , saveProfile
  , saveNotifications
  ) where

import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.HostPath (HostPath)
import Lockstep.Data.Human (DisplayName, HumanId (..), ProgressNotices, clockTimeField, displayNameField, progressNoticesField)
import Lockstep.Data.Workspace (SetupPreference, WorkspaceId (..), WorkspaceName, setupPreferenceField, workspaceNameField)
import Lockstep.Database qualified as DB
import Lockstep.Session (Owner (..))

-- | The default projects directory and how project creation starts.
saveGeneral :: O.MonadOrville m => Owner -> HostPath -> SetupPreference -> m ()
saveGeneral owner directory preference =
  O.updateFields
    DB.workspaceTable
    (O.setField DB.projectsDirectoryField directory :| [O.setField setupPreferenceField preference])
    (Just (O.fieldEquals workspaceKeyField (DB.entityKey (ownerWorkspace owner))))

-- | The workspace's name and the owner's display name.
saveProfile :: O.MonadOrville m => Owner -> WorkspaceName -> DisplayName -> m ()
saveProfile owner name display =
  O.withTransaction $ do
    O.updateFields
      DB.workspaceTable
      (O.setField workspaceNameField name :| [])
      (Just (O.fieldEquals workspaceKeyField (DB.entityKey (ownerWorkspace owner))))
    O.updateFields
      DB.humanTable
      (O.setField displayNameField display :| [])
      (Just (O.fieldEquals humanKeyField (DB.entityKey (ownerHuman owner))))

{- | Where the owner's routine progress goes, and their quiet hours and
briefing time (each HH:MM or empty, already checked).
-}
saveNotifications :: O.MonadOrville m => Owner -> ProgressNotices -> T.Text -> T.Text -> T.Text -> m ()
saveNotifications owner progress quietFrom quietUntil briefing =
  O.updateFields
    DB.humanTable
    ( O.setField progressNoticesField progress
        :| [ O.setField (clockTimeField "quiet_from") quietFrom
           , O.setField (clockTimeField "quiet_until") quietUntil
           , O.setField (clockTimeField "briefing_time") briefing
           ]
    )
    (Just (O.fieldEquals humanKeyField (DB.entityKey (ownerHuman owner))))

workspaceKeyField :: O.FieldDefinition O.NotNull WorkspaceId
workspaceKeyField =
  O.coerceField DB.entityIdField

humanKeyField :: O.FieldDefinition O.NotNull HumanId
humanKeyField =
  O.coerceField DB.entityIdField
