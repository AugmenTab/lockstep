{-# LANGUAGE TypeFamilies #-}

{- | Installation settings. General (the default projects directory, how
project creation starts), AI providers (each account's sign-in and limits),
Model configuration (each activity's account, model and options), Resource
limits, Engineering & Skills, Notifications (where routine progress goes) and
People (the workspace's and owner's names) can be changed; Integrations says
truthfully that nothing outside this computer is connected.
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
  , settingsResponse
  ) where

import Beeline.Routing qualified as R
import Brigid.HTML.Elements qualified as E
import Data.Char (isDigit)
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Maybe (isJust)
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Orb qualified
import Text.Read (readMaybe)
import Text.Show (show)

import Lockstep.Capacity (Installation (..), accountOf, addAccount, beginAuthChange, closeAuthChange, closeExpectedAuthChange, configurationProblems, disconnectAccount, effectiveRoles, mainAccount, providerAccounts, publishAuthChange, reconnectAccount, recoverHold, saveAccountOf, saveLimits, settleSignIn)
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
import Lockstep.Kernel.Enum (parseEnumText)
import Lockstep.Kernel.Identity (ProviderAccountId)
import Lockstep.Kernel.Provider (AuthKind (..), authKindText, providerText)
import Lockstep.Kernel.Schedule (HostSize (..))
import Lockstep.ProviderAccount (AuthOperation (..), authName, authProgress, awaitAuth, checkBridge, checkSignIn, endAuth, launchAuth, readAccount, runtimeOf, sendSignInCode)
import Lockstep.Routes.Common (ProviderAction (..), SettingsSection (..), settingsSectionLabel)
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Overrides (RoleFields, roleFieldsValidator, roleOverrides, typedEffort, wholeNumber)
import Lockstep.Routes.Respond (PageResponses, Respond, formHandler, hostHome, installation, notFound, ownerHandler, ownerPage, redirect, stateDirectory)
import Lockstep.Session (Owner (..))
import Lockstep.Settings (saveGeneral, saveNotifications, saveProfile)
import Lockstep.Skills (allSkills)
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
  , formAccountName :: T.Text
  , formAccountLabel :: T.Text
  , formAccountProvider :: T.Text
  , formAuthKind :: T.Text
  , formProgress :: T.Text
  , formQuietFrom :: T.Text
  , formQuietUntil :: T.Text
  , formBriefing :: T.Text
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
          <*> V.optionalText F.accountNameField
          <*> V.optionalText F.accountLabelField
          <*> V.optionalText F.accountProviderField
          <*> V.optionalText F.authKindField
          <*> V.optionalText F.progressNoticesField
          <*> V.optionalText F.quietFromField
          <*> V.optionalText F.quietUntilField
          <*> V.optionalText F.briefingTimeField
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
          Notifications ->
            case notificationChoices form of
              Left problem -> refused problem
              Right (progress, quietFrom, quietUntil, briefing) -> do
                saveNotifications owner progress quietFrom quietUntil briefing
                redirect (Common.settingsSectionLink Notifications)
          Models -> do
            accounts <- providerAccounts
            main <- mainAccount
            case modelSetting owner (fmap DB.entityKey accounts) form of
              Left problem -> refused problem
              Right setting ->
                -- Each activity as every Engineer without its own configuration would get it: its provider must offer what it asks for.
                case L.concatMap (configurationProblems accounts) (maybe [] (effectiveRoles setting accounts Nothing . DB.entityKey) main) of
                  [] -> do
                    saveSetting setting
                    redirect (Common.settingsSectionLink Models)
                  problems -> refused (T.unwords problems)
          Resources -> do
            found <- installation
            case found of
              Nothing -> refuse "Lockstep is still starting; try again in a moment."
              Just current ->
                case resourceLimits form of
                  Left problem -> refused problem
                  Right change -> do
                    let
                      host = do
                        measured <- installationMeasured current
                        HostSize <$> Vm.measuredCpus measured <*> Vm.measuredMemoryMib measured <*> Vm.measuredFreeDiskGib measured
                    saved <- saveLimits (installationVm current) host change
                    case saved of
                      Left problem -> refused problem
                      Right () -> redirect (Common.settingsSectionLink Resources)
          Providers ->
            case (parseEnumText providerText (formAccountProvider form), parseEnumText authKindText (formAuthKind form)) of
              (Nothing, _) -> refuse "Choose Claude Code or Codex."
              (_, Nothing) -> refuse "Choose how the account pays."
              (Just provider, Just kind) -> do
                added <- addAccount (T.strip (formAccountName form)) (formAccountLabel form) provider kind
                case added of
                  Left problem -> refused problem
                  Right _ -> redirect (Common.settingsSectionLink Providers)
          _ -> notFound owner

{- | Where routine progress goes, and the quiet hours and briefing time as
typed (each HH:MM or empty; quiet hours both or neither).
-}
notificationChoices :: SettingsForm -> Either T.Text (Human.ProgressNotices, T.Text, T.Text, T.Text)
notificationChoices form = do
  progress <- maybe (Left (T.pack "Choose where routine progress goes.")) Right (parseEnumText Human.progressNoticesText (formProgress form))
  quietFrom <- Human.clockTimeFromText "When quiet hours begin" (formQuietFrom form)
  quietUntil <- Human.clockTimeFromText "When quiet hours end" (formQuietUntil form)
  briefing <- Human.clockTimeFromText "The briefing time" (formBriefing form)
  when (T.null quietFrom /= T.null quietUntil) (Left (T.pack "Give both when quiet hours begin and when they end, or neither."))
  pure (progress, quietFrom, quietUntil, briefing)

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

{- | An account's label, invocations at once, allowance (blank: none) and, when
metered, its daily spending limit (blank: none, so nothing is sent) and what
one invocation may spend; as a change to the stored account.
-}
accountLimits :: S.ProviderAccount -> ProviderForm -> Either T.Text (Time.UTCTime -> S.ProviderAccount -> S.ProviderAccount)
accountLimits stored form = do
  let
    label = T.strip (providerFormLabel form)
  when (T.null label || T.length label > 80) (Left (T.pack "Give the account a label of at most 80 characters."))
  concurrency <- wholeNumber "Invocations at once" 1 5 (providerFormConcurrency form)
  allowance <-
    if T.null (T.strip (providerFormAllowance form))
      then Right Nothing
      else Just <$> wholeNumber "The token allowance" 10000 1000000000 (providerFormAllowance form)
  (spend, cap) <-
    case S.accountAuth stored of
      Subscription -> Right (S.accountSpendLimitMicros stored, S.accountInvocationCapMicros stored)
      Metered -> do
        limit <-
          if T.null (T.strip (providerFormSpendLimit form))
            then Right Nothing
            else Just <$> dollarsTyped "The daily spending limit" 1 100000000 (providerFormSpendLimit form)
        perInvocation <- dollarsTyped "What one invocation may spend" 1 50000000 (providerFormInvocationCap form)
        case limit of
          Just l | perInvocation > l -> Left (T.pack "What one invocation may spend cannot be more than the daily spending limit.")
          _ -> Right (limit, Just perInvocation)
  pure $ \now account ->
    account
      { S.accountLabel = label
      , S.accountConcurrency = concurrency
      , S.accountAllowance = allowance
      , S.accountAllowanceSince = if providerFormRenew form then now else S.accountAllowanceSince account
      , S.accountSpendLimitMicros = spend
      , S.accountInvocationCapMicros = cap
      }

{- | Dollars as typed ("2", "2.5" or "2.50"), in millionths, from low to high
cents.
-}
dollarsTyped :: String -> Int64 -> Int64 -> T.Text -> Either T.Text Int64
dollarsTyped label low high typed =
  let
    (whole, rest) = T.breakOn (T.pack ".") (T.dropWhile (== '$') (T.strip typed))
    fraction = T.drop 1 rest
    cents = do
      w <- readMaybe (T.unpack whole) :: Maybe Int64
      f <-
        case T.length fraction of
          0 -> Just 0
          1 -> (* 10) <$> (readMaybe (T.unpack fraction) :: Maybe Int64)
          2 -> readMaybe (T.unpack fraction) :: Maybe Int64
          _ -> Nothing
      if T.all isDigit whole && T.all isDigit fraction then Just (w * 100 + f) else Nothing
  in
    case cents of
      Just c | c >= low && c <= high -> Right (c * 10000)
      _ -> Left (T.pack (label <> " must be an amount in dollars, such as 5 or 2.50, from $" <> centsText low <> " to $" <> centsText high <> "."))
 where
  centsText c = show (c `div` 100) <> "." <> (if c `mod` 100 < 10 then "0" else "") <> show (c `mod` 100)

settingsResponse :: (E.HTML -> Respond) -> Owner -> SettingsSection -> Maybe (Bool, T.Text) -> Respond
settingsResponse = accountResponse Nothing

accountResponse :: Maybe ProviderAccountId -> (E.HTML -> Respond) -> Owner -> SettingsSection -> Maybe (Bool, T.Text) -> Respond
accountResponse target status owner section message = do
  directory <- stateDirectory
  accounts <- providerAccounts
  signIns <- liftIO (traverse (\a -> (,) (DB.entityKey a) <$> readAccount directory (runtimeOf a)) accounts)
  setting <- effectiveSetting (DB.entityKey (ownerWorkspace owner))
  found <- installation
  skills <- allSkills
  status
    =<< ownerPage
      owner
      ActiveSettings
      (T.pack "Settings")
      [T.pack "Settings", settingsSectionLabel section]
      Nothing
      (settingsPage owner signIns skills setting found section target message)

-- | The model and limits as typed; every one is checked before anything is saved.
modelSetting :: Owner -> [ProviderAccountId] -> SettingsForm -> Either T.Text Eng.ProviderSetting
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

-- The provider accounts -------------------------------------------------------------

data ProviderActionPost
  = ProviderActionPost
  { providerAccountOf :: ProviderAccountId
  , providerActionOf :: ProviderAction
  }

providerActionPost :: R.Router r => R.Builder r ProviderActionPost ProviderActionPost
providerActionPost =
  Common.providerActionPath ProviderActionPost providerAccountOf providerActionOf

-- | What a provider account's forms send: a sign-in code, or its label and limits.
data ProviderForm
  = ProviderForm
  { providerFormCode :: T.Text
  , providerFormEpisode :: T.Text
  , providerFormSignIn :: T.Text
  -- ^ the sign-in the code is for, as the page showed it
  , providerFormLabel :: T.Text
  , providerFormConcurrency :: T.Text
  , providerFormAllowance :: T.Text
  , providerFormRenew :: Bool
  , providerFormSpendLimit :: T.Text
  , providerFormInvocationCap :: T.Text
  }

instance Orb.HasHandler ProviderActionPost where
  type HandlerRequestBody ProviderActionPost = ProviderForm
  type HandlerResponses ProviderActionPost = PageResponses
  type HandlerPermissionAction ProviderActionPost = OwnerSession
  type HandlerMonad ProviderActionPost = Lockstep

  routeHandler =
    formHandler
      "Settings.Provider"
      ( ProviderForm
          <$> V.optionalText F.codeField
          <*> V.optionalText F.episodeField
          <*> V.optionalText F.signInField
          <*> V.optionalText F.accountLabelField
          <*> V.optionalText F.concurrencyField
          <*> V.optionalText F.allowanceField
          <*> V.checkbox F.renewAllowanceField
          <*> V.optionalText F.spendLimitField
          <*> V.optionalText F.invocationCapField
      )
      $ \req owner -> do
        directory <- stateDirectory
        let
          key = providerAccountOf (Orb.reqRoute req)
          action = providerActionOf (Orb.reqRoute req)
          form = Orb.reqBody req
        found <- accountOf key
        case found of
          Nothing -> notFound owner
          Just entity -> do
            let
              stored = DB.entity entity
              runtime = runtimeOf entity
              kind = S.accountAuth stored
              -- The last sign-in or sign-out, closed if it may be ('closeAuthChange').
              closing = closeAuthChange key (authProgress runtime)
              {- A check is made only once the account's last sign-in or
              sign-out is closed (ended, confirmed, or abandoned before it was
              published), and what it said is applied with the account's row
              locked: only a confirmed sign-in of its method, with that one
              still the last, lifts its gate ('settleSignIn'). -}
              expected = if T.null (providerFormSignIn form) then Nothing else Just (providerFormSignIn form)
              checked wanted = do
                (after, closed) <- closeExpectedAuthChange key wanted (authProgress runtime)
                if isJust wanted && wanted /= after
                  then pure (Left (T.pack "This sign-in was replaced."))
                  else
                    if not closed
                      then pure (Left (T.pack "A sign-in or sign-out of this account is still running; finish it, or wait for it to end, then press Check again."))
                      else do
                        said <- liftIO (checkSignIn directory runtime kind)
                        for_ said (settleSignIn key after)
                        pure (void said)
              {- Its credentials change only while nothing runs on it, and once
              the last sign-in or sign-out is closed (one still running is
              cancelled first, and closed once its end is confirmed). The new
              one is named, and committed with its gate set
              ('beginAuthChange'), before its request is published
              ('publishAuthChange'). -}
              changing operation = do
                (prior, closed) <- closing
                if closed then pure () else for_ prior (liftIO . void . endAuth runtime) >> void closing
                name <- liftIO (authName operation)
                begun <- beginAuthChange key name
                case begun of
                  Left problem -> pure (Left problem)
                  Right () -> (name <$) <$> publishAuthChange key name (launchAuth directory runtime kind operation)
            done <-
              case action of
                CheckStatusAction -> checked expected
                SignInAction -> void <$> changing SigningIn
                {- The code goes only to the sign-in the page showed it from,
                while that is still the account's last, published and not
                closed (an abandoned one is closed here, never sent to). -}
                SendCodeAction -> do
                  (current, closed) <- closeExpectedAuthChange key expected (authProgress runtime)
                  if closed
                    then pure (Left (T.pack "That sign-in has ended. Start signing in again."))
                    else do
                      sent <- liftIO (sendSignInCode runtime current (providerFormSignIn form) (providerFormCode form))
                      either (pure . Left) (const (checked expected)) sent
                -- Then whether it is signed in is checked, once the sign-out has ended.
                SignOutAction -> do
                  begun <- changing SigningOut
                  case begun of
                    Left problem -> pure (Left problem)
                    Right name -> do
                      ended <- liftIO (awaitAuth runtime name)
                      if ended then checked (Just name) else pure (Right ())
                ReleaseHoldAction -> recoverHold key (providerFormEpisode form) (providerFormSignIn form) (checkSignIn directory runtime kind) (checkBridge runtime)
                DisconnectAction -> Right () <$ disconnectAccount key
                ReconnectAction -> Right () <$ reconnectAccount key
                SaveAccountAction ->
                  case accountLimits stored form of
                    Left problem -> pure (Left problem)
                    Right change -> do
                      now <- liftIO Time.getCurrentTime
                      Right () <$ saveAccountOf key (change now)
            case done of
              Right () -> redirect (Common.settingsSectionLink Providers)
              Left problem -> accountResponse (Just key) Orb.return409 owner Providers (Just (True, problem))
