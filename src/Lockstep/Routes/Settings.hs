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
import Data.List qualified as L
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Orb qualified

import Lockstep.Capacity (Installation (..), ScheduleView (..), releaseProviderHold, saveAccount, saveInstallationLimit)
import Lockstep.Components.Page (Active (..))
import Lockstep.Components.Pages (settingsPage)
import Lockstep.Data.Engineering qualified as Eng
import Lockstep.Data.HostPath (authorizableDirectory, hostPathFromText)
import Lockstep.Data.Human qualified as Human
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.Workspace qualified as Workspace
import Lockstep.Database qualified as DB
import Lockstep.Effects.Vm qualified as Vm
import Lockstep.Engine (effectiveSetting, saveSetting)
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession)
import Lockstep.Kernel.Engineering (parseModel)
import Lockstep.Kernel.Schedule (HostSize (..), limitsProblem)
import Lockstep.ProviderAccount (checkStatus, readAccount, sendSignInCode, startSignIn)
import Lockstep.Routes.Common (ProviderAction (..), SettingsSection (..), settingsSectionLabel)
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Overrides (RoleFields, roleFieldsValidator, roleOverrides, typedEffort, wholeNumber)
import Lockstep.Routes.Respond (PageResponses, Respond, formHandler, hostHome, installation, notFound, ownerHandler, ownerPage, redirect, stateDirectory)
import Lockstep.Session (Owner (..))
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

-- | The fields of every section's form, as typed.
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
  , formRoles :: RoleFields
  , formEngineers :: T.Text
  , formVerifiers :: T.Text
  , formCpus :: T.Text
  , formMemory :: T.Text
  , formDisk :: T.Text
  , formConcurrency :: T.Text
  , formAllowance :: T.Text
  , formRenewAllowance :: Bool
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
          <*> roleFieldsValidator
          <*> V.optionalText F.engineersField
          <*> V.optionalText F.verifiersField
          <*> V.optionalText F.cpusField
          <*> V.optionalText F.memoryField
          <*> V.optionalText F.diskField
          <*> V.optionalText F.concurrencyField
          <*> V.optionalText F.allowanceField
          <*> V.checkbox F.renewAllowanceField
      )
      $ \req owner -> do
        let
          section = sectionPostSection (Orb.reqRoute req)
          form = Orb.reqBody req
          refused problem = settingsResponse Orb.return422 owner section (Just (True, problem))
          refuse = refused . T.pack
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
          Models -> do
            existing <- effectiveSetting (DB.entityKey (ownerWorkspace owner))
            case modelSetting owner (Eng.settingRoles existing) form of
              Left problem -> refused problem
              Right setting -> do
                saveSetting setting
                redirect (Common.settingsSectionLink Models)
          Resources -> do
            found <- installation
            case found of
              Nothing -> refuse "Lockstep is still starting; try again in a moment."
              Just current ->
                case resourceLimits form of
                  Left problem -> refused problem
                  Right change -> do
                    let
                      vm = installationVm current
                      limits = S.limitsOf vm (change (viewLimit (installationSchedule current)))
                      host = do
                        measured <- installationMeasured current
                        HostSize <$> Vm.measuredCpus measured <*> Vm.measuredMemoryMib measured <*> Vm.measuredFreeDiskGib measured
                    case limitsProblem host vm limits of
                      Just problem -> refused problem
                      Nothing -> do
                        saveInstallationLimit change
                        redirect (Common.settingsSectionLink Resources)
          Providers ->
            case accountLimits form of
              Left problem -> refused problem
              Right (concurrency, allowance) -> do
                now <- liftIO Time.getCurrentTime
                saveAccount $ \account ->
                  account
                    { S.accountConcurrency = concurrency
                    , S.accountAllowance = allowance
                    , S.accountAllowanceSince = if formRenewAllowance form then now else S.accountAllowanceSince account
                    }
                redirect (Common.settingsSectionLink Providers)
          _ -> notFound owner

-- | The shared limits as typed, as a change to the stored ones (Pause all is kept).
resourceLimits :: SettingsForm -> Either T.Text (S.InstallationLimit -> S.InstallationLimit)
resourceLimits form = do
  engineers <- wholeNumber "Engineers at once" 1 8 (formEngineers form)
  verifiers <- wholeNumber "Verifier VMs" 1 2 (formVerifiers form)
  cpus <- wholeNumber "The CPU budget" 1 256 (formCpus form)
  memory <- wholeNumber "The memory budget" 1024 1048576 (formMemory form)
  disk <- wholeNumber "The disk budget" 8 65536 (formDisk form)
  pure $ \limit ->
    limit
      { S.limitEngineers = engineers
      , S.limitVerifierSlots = verifiers
      , S.limitCpus = cpus
      , S.limitMemoryMib = memory
      , S.limitDiskGib = disk
      }

-- | The account's invocations at once and its allowance (blank: none).
accountLimits :: SettingsForm -> Either T.Text (Int32, Maybe Int64)
accountLimits form = do
  concurrency <- wholeNumber "Invocations at once" 1 5 (formConcurrency form)
  allowance <-
    if T.null (T.strip (formAllowance form))
      then Right Nothing
      else Just <$> wholeNumber "The token allowance" 10000 1000000000 (formAllowance form)
  pure (concurrency, allowance)

settingsResponse :: (E.HTML -> Respond) -> Owner -> SettingsSection -> Maybe (Bool, T.Text) -> Respond
settingsResponse status owner section message = do
  directory <- stateDirectory
  account <- liftIO (readAccount directory)
  setting <- effectiveSetting (DB.entityKey (ownerWorkspace owner))
  found <- installation
  status
    =<< ownerPage
      owner
      ActiveSettings
      (T.pack "Settings")
      [T.pack "Settings", settingsSectionLabel section]
      Nothing
      (settingsPage owner account setting found section message)

-- | The model and limits as typed; every one is checked before anything is saved.
modelSetting :: Owner -> Maybe [S.RoleOverride] -> SettingsForm -> Either T.Text Eng.ProviderSetting
modelSetting owner existing form = do
  model <- maybe (Left (T.pack "Give a model name or alias Claude Code accepts, such as opus or claude-opus-5-5.")) Right (parseModel (T.strip (formModel form)))
  effort <- typedEffort (formEffort form)
  attempts <- wholeNumber "Implementer attempts" 1 10 (formAttempts form)
  supersessions <- wholeNumber "Contract revisions" 0 5 (formSupersessions form)
  unreadable <- wholeNumber "Unreadable answers" 0 5 (formUnreadable form)
  tokens <- wholeNumber "Tokens per run" 10000 3000000 (formTokens form)
  roles <- roleOverrides existing (formRoles form)
  pure
    Eng.ProviderSetting
      { Eng.settingWorkspaceId = DB.entityKey (ownerWorkspace owner)
      , Eng.settingModel = model
      , Eng.settingEffort = effort
      , Eng.settingAttempts = attempts
      , Eng.settingSupersessions = supersessions
      , Eng.settingUnreadable = unreadable
      , Eng.settingTokens = tokens
      , Eng.settingRoles = roles
      }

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
      let
        action = providerActionOf (Orb.reqRoute req)
      done <-
        case action of
          CheckStatusAction -> liftIO (checkStatus directory)
          SignInAction -> liftIO (startSignIn directory)
          SendCodeAction -> liftIO (sendSignInCode directory (Orb.reqBody req))
          ReleaseHoldAction -> Right () <$ releaseProviderHold
      case done of
        Right () -> do
          -- A person checks the sign-in: what was held for it may be tried again (and is held again if it is still refused).
          when (action `L.elem` [CheckStatusAction, SendCodeAction]) $
            saveAccount (\account -> account {S.accountSignInNeeded = Nothing})
          redirect (Common.settingsSectionLink Providers)
        Left problem -> settingsResponse Orb.return409 owner Providers (Just (True, problem))
