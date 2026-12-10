{-# LANGUAGE TypeFamilies #-}

{- | Installation settings. General (the default projects directory, how
project creation starts), AI providers (Claude Code's sign-in), Model
configuration (the model, effort and limits of new runs) and People (the
workspace's and owner's names) can be
changed; the other sections say they are not available yet.
-}
module Lockstep.Routes.Settings
  ( SettingsGet (..)
  , settingsGet
  , SettingsSectionGet (..)
  , settingsSectionGet
  , SettingsSectionPost (..)
  , settingsSectionPost
  , ProviderActionPost (..)
  , providerActionPost
  ) where

import Beeline.Routing qualified as R
import Brigid.HTML.Elements qualified as E
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified

import Lockstep.Components.Page (Active (..))
import Lockstep.Components.Pages (settingsPage)
import Lockstep.Data.Engineering qualified as Eng
import Lockstep.Data.HostPath (authorizableDirectory, hostPathFromText)
import Lockstep.Data.Human qualified as Human
import Lockstep.Data.Workspace qualified as Workspace
import Lockstep.Database qualified as DB
import Lockstep.Engine (effectiveSetting, saveSetting)
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession)
import Lockstep.Kernel.Engineering (effortText, parseModel)
import Lockstep.Kernel.Enum (parseEnumText)
import Lockstep.ProviderAccount (checkStatus, readAccount, sendSignInCode, startSignIn)
import Lockstep.Routes.Common (ProviderAction (..), SettingsSection (..), settingsSectionLabel)
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Respond (PageResponses, Respond, formHandler, hostHome, notFound, ownerHandler, ownerPage, redirect, stateDirectory)
import Lockstep.Session (Owner (..))
import Lockstep.Settings (saveGeneral, saveProfile)
import Lockstep.Types (Lockstep)
import Lockstep.Validation qualified as V
import Text.Read (readMaybe)
import Text.Show (show)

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
  , formModel :: T.Text
  , formEffort :: T.Text
  , formAttempts :: T.Text
  , formSupersessions :: T.Text
  , formUnreadable :: T.Text
  , formTokens :: T.Text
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
          <*> V.optionalText F.modelField
          <*> V.optionalText F.effortField
          <*> V.optionalText F.attemptsField
          <*> V.optionalText F.supersessionsField
          <*> V.optionalText F.unreadableField
          <*> V.optionalText F.tokensField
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
          Models ->
            case modelSetting owner form of
              Left problem -> settingsResponse Orb.return422 owner section (Just (True, problem))
              Right setting -> do
                saveSetting setting
                redirect (Common.settingsSectionLink Models)
          _ -> notFound owner

settingsResponse :: (E.HTML -> Respond) -> Owner -> SettingsSection -> Maybe (Bool, T.Text) -> Respond
settingsResponse status owner section message = do
  directory <- stateDirectory
  account <- liftIO (readAccount directory)
  setting <- effectiveSetting (DB.entityKey (ownerWorkspace owner))
  status
    =<< ownerPage
      owner
      ActiveSettings
      (T.pack "Settings")
      [T.pack "Settings", settingsSectionLabel section]
      Nothing
      (settingsPage owner account setting section message)

-- | The model and limits as typed; every one is checked before anything is saved.
modelSetting :: Owner -> SettingsForm -> Either T.Text Eng.ProviderSetting
modelSetting owner form = do
  let
    typedEffort = T.strip (formEffort form)
  model <- maybe (Left (T.pack "Give a model name or alias Claude Code accepts, such as opus or claude-opus-5-5.")) Right (parseModel (T.strip (formModel form)))
  effort <-
    if T.null typedEffort
      then Right Nothing
      else maybe (Left (T.pack "Choose one of the effort levels.")) (Right . Just) (parseEnumText effortText typedEffort)
  attempts <- limit "Implementer attempts" 1 10 (formAttempts form)
  supersessions <- limit "Contract revisions" 0 5 (formSupersessions form)
  unreadable <- limit "Unreadable answers" 0 5 (formUnreadable form)
  tokens <- limit "Tokens per run" 10000 3000000 (formTokens form)
  pure
    Eng.ProviderSetting
      { Eng.settingWorkspaceId = DB.entityKey (ownerWorkspace owner)
      , Eng.settingModel = model
      , Eng.settingEffort = effort
      , Eng.settingAttempts = attempts
      , Eng.settingSupersessions = supersessions
      , Eng.settingUnreadable = unreadable
      , Eng.settingTokens = tokens
      }
 where
  limit :: String -> Int32 -> Int32 -> T.Text -> Either T.Text Int32
  limit label low high typed =
    case readMaybe (T.unpack (T.strip typed)) :: Maybe Integer of
      Just n | n >= toInteger low && n <= toInteger high -> Right (fromInteger n)
      _ -> Left (T.pack (label <> " must be a whole number from " <> show low <> " to " <> show high <> "."))

-- The provider account -------------------------------------------------------------

newtype ProviderActionPost
  = ProviderActionPost {providerActionOf :: ProviderAction}

providerActionPost :: R.Router r => R.Builder r ProviderActionPost ProviderActionPost
providerActionPost =
  Common.providerActionPath ProviderActionPost providerActionOf

instance Orb.HasHandler ProviderActionPost where
  type HandlerRequestBody ProviderActionPost = T.Text
  type HandlerResponses ProviderActionPost = PageResponses
  type HandlerPermissionAction ProviderActionPost = OwnerSession
  type HandlerMonad ProviderActionPost = Lockstep

  routeHandler =
    formHandler "Settings.Provider" (V.optionalText F.codeField) $ \req owner -> do
      directory <- stateDirectory
      done <-
        liftIO $ case providerActionOf (Orb.reqRoute req) of
          CheckStatusAction -> checkStatus directory
          SignInAction -> startSignIn directory
          SendCodeAction -> sendSignInCode directory (Orb.reqBody req)
      case done of
        Right () -> redirect (Common.settingsSectionLink Providers)
        Left problem -> settingsResponse Orb.return409 owner Providers (Just (True, problem))
