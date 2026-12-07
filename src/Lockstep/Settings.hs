{- | The installation settings this release can change: the workspace's
defaults (General) and the owner's names (People). The other sections are
shown, honestly, as not available yet.
-}
module Lockstep.Settings
  ( saveGeneral
  , saveProfile
  ) where

import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.HostPath (HostPath)
import Lockstep.Data.Human (DisplayName, Human (..))
import Lockstep.Data.Workspace (SetupPreference, Workspace (..), WorkspaceName)
import Lockstep.Database qualified as DB
import Lockstep.Session (Owner (..))

-- | The default projects directory and how project creation starts.
saveGeneral :: O.MonadOrville m => Owner -> HostPath -> SetupPreference -> m ()
saveGeneral owner directory preference =
  let
    workspace = ownerWorkspace owner
  in
    O.updateEntity DB.workspaceTable (DB.entityKey workspace) $
      (DB.entity workspace)
        { workspaceProjectsDirectory = directory
        , workspaceSetupPreference = preference
        }

-- | The workspace's name and the owner's display name.
saveProfile :: O.MonadOrville m => Owner -> WorkspaceName -> DisplayName -> m ()
saveProfile owner name display =
  O.withTransaction $ do
    let
      workspace = ownerWorkspace owner
      human = ownerHuman owner
    O.updateEntity DB.workspaceTable (DB.entityKey workspace) ((DB.entity workspace) {workspaceName = name})
    O.updateEntity DB.humanTable (DB.entityKey human) ((DB.entity human) {humanDisplayName = display})
