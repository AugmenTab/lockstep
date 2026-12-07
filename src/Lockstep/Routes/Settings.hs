{-# LANGUAGE TypeFamilies #-}

{- | Installation settings. General (the default projects directory, how
project creation starts) and People (the workspace's and owner's names) can be
changed; the other sections say they are not available yet.
-}
module Lockstep.Routes.Settings
  ( SettingsGet (..)
  , settingsGet
  , SettingsSectionGet (..)
  , settingsSectionGet
  , SettingsSectionPost (..)
  , settingsSectionPost
  ) where

import Beeline.Routing qualified as R
import Brigid.HTML.Elements qualified as E
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified

import Lockstep.Components.Page (Active (..))
import Lockstep.Components.Pages (settingsPage)
import Lockstep.Data.HostPath (authorizableDirectory, hostPathFromText)
import Lockstep.Data.Human qualified as Human
import Lockstep.Data.Workspace qualified as Workspace
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession)
import Lockstep.Routes.Common (SettingsSection (..), settingsSectionLabel)
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Respond (PageResponses, Respond, formHandler, hostHome, notFound, ownerHandler, ownerPage, redirect)
import Lockstep.Session (Owner)
import Lockstep.Settings (saveGeneral, saveProfile)
import Lockstep.Types (Lockstep)
import Lockstep.Validation qualified as V

data SettingsGet = SettingsGet

settingsGet :: R.Router r => R.Builder r SettingsGet SettingsGet
settingsGet =
  Common.settingsPath SettingsGet

instance Orb.HasHandler SettingsGet where
  type HandlerResponses SettingsGet = PageResponses
  type HandlerPermissionAction SettingsGet = OwnerSession
  type HandlerMonad SettingsGet = Lockstep

  routeHandler =
    ownerHandler "Settings" $ \_ owner ->
      settingsResponse Orb.return200 owner General Nothing

newtype SettingsSectionGet
  = SettingsSectionGet {sectionGetSection :: SettingsSection}

settingsSectionGet :: R.Router r => R.Builder r SettingsSectionGet SettingsSectionGet
settingsSectionGet =
  Common.settingsSectionPath SettingsSectionGet sectionGetSection

instance Orb.HasHandler SettingsSectionGet where
  type HandlerResponses SettingsSectionGet = PageResponses
  type HandlerPermissionAction SettingsSectionGet = OwnerSession
  type HandlerMonad SettingsSectionGet = Lockstep

  routeHandler =
    ownerHandler "Settings.Section" $ \req owner ->
      settingsResponse Orb.return200 owner (sectionGetSection (Orb.reqRoute req)) Nothing

-- | The fields of the General and People forms, as typed.
data SettingsForm
  = SettingsForm
  { formDirectory :: T.Text
  , formPreference :: Maybe Workspace.SetupPreference
  , formWorkspaceName :: T.Text
  , formDisplayName :: T.Text
  }

newtype SettingsSectionPost
  = SettingsSectionPost {sectionPostSection :: SettingsSection}

settingsSectionPost :: R.Router r => R.Builder r SettingsSectionPost SettingsSectionPost
settingsSectionPost =
  Common.settingsSectionPath SettingsSectionPost sectionPostSection

instance Orb.HasHandler SettingsSectionPost where
  type HandlerRequestBody SettingsSectionPost = SettingsForm
  type HandlerResponses SettingsSectionPost = PageResponses
  type HandlerPermissionAction SettingsSectionPost = OwnerSession
  type HandlerMonad SettingsSectionPost = Lockstep

  routeHandler =
    formHandler
      "Settings.Section.Save"
      ( SettingsForm
          <$> V.optionalText F.projectsDirectoryField
          <*> V.optional F.setupPreferenceField Workspace.setupPreferenceValidator
          <*> V.optionalText F.workspaceNameField
          <*> V.optionalText F.displayNameField
      )
      $ \req owner -> do
        let
          section = sectionPostSection (Orb.reqRoute req)
          form = Orb.reqBody req
          refuse problem = settingsResponse Orb.return422 owner section (Just (True, T.pack problem))
        case section of
          General -> do
            home <- hostHome
            case (hostPathFromText home (formDirectory form) >>= authorizableDirectory home, formPreference form) of
              (Left problem, _) -> refuse problem
              (Right _, Nothing) -> refuse "Choose how project creation starts."
              (Right directory, Just preference) -> do
                saveGeneral owner directory preference
                redirect (Common.settingsSectionLink General)
          People ->
            case (Workspace.workspaceNameFromText (formWorkspaceName form), Human.displayNameFromText (formDisplayName form)) of
              (Left problem, _) -> refuse problem
              (_, Left problem) -> refuse problem
              (Right name, Right display) -> do
                saveProfile owner name display
                redirect (Common.settingsSectionLink People)
          _ -> notFound owner

settingsResponse :: (E.HTML -> Respond) -> Owner -> SettingsSection -> Maybe (Bool, T.Text) -> Respond
settingsResponse status owner section message =
  status
    =<< ownerPage
      owner
      ActiveSettings
      (T.pack "Settings")
      [T.pack "Settings", settingsSectionLabel section]
      Nothing
      (settingsPage owner section message)
