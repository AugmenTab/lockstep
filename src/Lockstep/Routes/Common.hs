{-# LANGUAGE OverloadedStrings #-}

{- | Every path of the application, as Beeline builders, and the links built
from them, so a page and the router cannot disagree about an address.
-}
module Lockstep.Routes.Common
  ( -- * Paths
    homePath
  , sessionNewPath
  , sessionPath
  , sessionEndedPath
  , sessionRevokePath
  , healthPath
  , staticPath
  , newProjectPath
  , newProjectModePath
  , setupPath
  , projectPath
  , projectQueuePath
  , projectSettingsPath
  , projectConfigurationPath
  , repositoryRetryPath
  , repositoryWritePath
  , newWorkPath
  , workPath
  , workUnitPath
  , workMovePath
  , workDependenciesPath
  , workDependencyRemovePath
  , settingsPath
  , settingsSectionPath
  , inboxPath
  , engineersPath
  , engineeringPath
  , projectReviewPath
  , runPath
  , runArtifactPath
  , workDecisionPath
  , providerActionPath

    -- * Links
  , linkText
  , homeLink
  , sessionLink
  , sessionEndedLink
  , sessionRevokeLink
  , staticLink
  , newProjectLink
  , newProjectModeLink
  , setupLink
  , projectLink
  , projectQueueLink
  , projectSettingsLink
  , projectConfigurationLink
  , saveConfigurationLink
  , repositoryRetryLink
  , repositoryWriteLink
  , newWorkLink
  , createWorkLink
  , workUnitLink
  , saveWorkUnitLink
  , workMoveLink
  , workDependenciesLink
  , workDependencyRemoveLink
  , settingsLink
  , settingsSectionLink
  , saveSettingsSectionLink
  , inboxLink
  , engineersLink
  , engineeringLink
  , projectReviewLink
  , runLink
  , runArtifactLink
  , workDecisionLink
  , providerActionLink

    -- * Values in paths
  , setupModeParam
  , SettingsSection (..)
  , settingsSectionText
  , settingsSectionLabel
  , settingsSectionParam
  , allSettingsSections
  , EngineeringAction (..)
  , engineeringActionText
  , WorkDecision (..)
  , workDecisionText
  , ProviderAction (..)
  , providerActionText
  ) where

import Beeline.HTTP.Client qualified as H
import Beeline.Routing ((/+), (/-))
import Beeline.Routing qualified as R
import Brigid.Types qualified as B
import Data.Text qualified as T
import Flipstone.Prelude

import Lockstep.Data.Identity (identityParam)
import Lockstep.Kernel.Enum (parseEnumText)
import Lockstep.Kernel.Identity (DependencyId (..), ProjectId (..), RunId (..), WorkUnitId (..))
import Lockstep.Setup (SetupMode, setupModeText)

setupModeParam :: R.ParameterDefinition SetupMode
setupModeParam =
  enumParam "mode" setupModeText

data SettingsSection
  = General
  | Providers
  | Models
  | Resources
  | Engineering
  | Integrations
  | Notifications
  | People
  deriving (Bounded, Enum, Eq)

settingsSectionText :: SettingsSection -> T.Text
settingsSectionText section =
  case section of
    General -> "general"
    Providers -> "providers"
    Models -> "models"
    Resources -> "resources"
    Engineering -> "engineering"
    Integrations -> "integrations"
    Notifications -> "notifications"
    People -> "people"

-- | The section's name, as the settings menu shows it.
settingsSectionLabel :: SettingsSection -> T.Text
settingsSectionLabel section =
  case section of
    General -> "General"
    Providers -> "AI providers"
    Models -> "Model configuration"
    Resources -> "Resource limits"
    Engineering -> "Engineering & Skills"
    Integrations -> "Integrations"
    Notifications -> "Notifications"
    People -> "People & permissions"

settingsSectionParam :: R.ParameterDefinition SettingsSection
settingsSectionParam =
  enumParam "section" settingsSectionText

allSettingsSections :: [SettingsSection]
allSettingsSections =
  [minBound .. maxBound]

-- | What a person does to the project's engineering.
data EngineeringAction
  = StartAction
  | StopAction
  | PauseAction
  | ResumeAction
  | -- | approve the Contract revision the run waits on, and resume
    ApproveAction
  deriving (Bounded, Enum, Eq)

engineeringActionText :: EngineeringAction -> T.Text
engineeringActionText action =
  case action of
    StartAction -> "start"
    StopAction -> "stop"
    PauseAction -> "pause"
    ResumeAction -> "resume"
    ApproveAction -> "approve"

-- | What a person decides about technically accepted work.
data WorkDecision
  = AcceptDecision
  | CorrectDecision
  deriving (Bounded, Enum, Eq)

workDecisionText :: WorkDecision -> T.Text
workDecisionText decision =
  case decision of
    AcceptDecision -> "accept"
    CorrectDecision -> "correct"

-- | The provider account's actions in Settings.
data ProviderAction
  = CheckStatusAction
  | SignInAction
  | SendCodeAction
  deriving (Bounded, Enum, Eq)

providerActionText :: ProviderAction -> T.Text
providerActionText action =
  case action of
    CheckStatusAction -> "status"
    SignInAction -> "sign-in"
    SendCodeAction -> "code"

enumParam :: (Bounded a, Enum a) => T.Text -> (a -> T.Text) -> R.ParameterDefinition a
enumParam name toText =
  R.convertParam
    Nothing
    (maybe (Left "unknown value") Right . parseEnumText toText)
    toText
    (R.textParam name)

-- Paths ------------------------------------------------------------------------

homePath :: R.Router r => route -> R.Builder r route route
homePath =
  R.make

sessionNewPath :: R.Router r => route -> R.Builder r route route
sessionNewPath route =
  R.make route /- "session" /- "new"

sessionPath :: R.Router r => route -> R.Builder r route route
sessionPath route =
  R.make route /- "session"

sessionEndedPath :: R.Router r => route -> R.Builder r route route
sessionEndedPath route =
  R.make route /- "session" /- "ended"

sessionRevokePath :: R.Router r => route -> R.Builder r route route
sessionRevokePath route =
  R.make route /- "session" /- "revoke-all"

healthPath :: R.Router r => route -> R.Builder r route route
healthPath route =
  R.make route /- "health"

staticPath :: R.Router r => (T.Text -> route) -> (route -> T.Text) -> R.Builder r route route
staticPath constructor accessor =
  R.make constructor /- "static" /+ R.Param (R.textParam "name") accessor

newProjectPath :: R.Router r => route -> R.Builder r route route
newProjectPath route =
  R.make route /- "projects" /- "new"

newProjectModePath :: R.Router r => (SetupMode -> route) -> (route -> SetupMode) -> R.Builder r route route
newProjectModePath constructor accessor =
  R.make constructor /- "projects" /- "new" /+ R.Param setupModeParam accessor

setupPath :: R.Router r => route -> R.Builder r route route
setupPath route =
  R.make route /- "projects" /- "setup"

projectPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
projectPath constructor accessor =
  R.make constructor /- "projects" /+ R.Param (identityParam "project") accessor

projectSubPath :: R.Router r => T.Text -> (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
projectSubPath segment constructor accessor =
  projectPath constructor accessor /- segment

projectQueuePath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
projectQueuePath =
  projectSubPath "queue"

projectSettingsPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
projectSettingsPath =
  projectSubPath "settings"

projectConfigurationPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
projectConfigurationPath =
  projectSubPath "configuration"

repositoryRetryPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
repositoryRetryPath constructor accessor =
  projectSubPath "repository" constructor accessor /- "retry"

repositoryWritePath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
repositoryWritePath constructor accessor =
  projectSubPath "repository" constructor accessor /- "write"

newWorkPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
newWorkPath constructor accessor =
  projectSubPath "work" constructor accessor /- "new"

workPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
workPath =
  projectSubPath "work"

workUnitPath :: R.Router r => (WorkUnitId -> route) -> (route -> WorkUnitId) -> R.Builder r route route
workUnitPath constructor accessor =
  R.make constructor /- "work" /+ R.Param (identityParam "unit") accessor

workMovePath :: R.Router r => (WorkUnitId -> route) -> (route -> WorkUnitId) -> R.Builder r route route
workMovePath constructor accessor =
  workUnitPath constructor accessor /- "move"

workDependenciesPath :: R.Router r => (WorkUnitId -> route) -> (route -> WorkUnitId) -> R.Builder r route route
workDependenciesPath constructor accessor =
  workUnitPath constructor accessor /- "dependencies"

workDependencyRemovePath ::
  R.Router r =>
  (WorkUnitId -> DependencyId -> route) ->
  (route -> WorkUnitId) ->
  (route -> DependencyId) ->
  R.Builder r route route
workDependencyRemovePath constructor unitOf dependencyOf =
  R.make constructor
    /- "work"
    /+ R.Param (identityParam "unit") unitOf
    /- "dependencies"
    /+ R.Param (identityParam "dependency") dependencyOf
    /- "remove"

settingsPath :: R.Router r => route -> R.Builder r route route
settingsPath route =
  R.make route /- "settings"

settingsSectionPath :: R.Router r => (SettingsSection -> route) -> (route -> SettingsSection) -> R.Builder r route route
settingsSectionPath constructor accessor =
  R.make constructor /- "settings" /+ R.Param settingsSectionParam accessor

inboxPath :: R.Router r => route -> R.Builder r route route
inboxPath route =
  R.make route /- "inbox"

engineersPath :: R.Router r => route -> R.Builder r route route
engineersPath route =
  R.make route /- "engineers"

engineeringPath ::
  R.Router r =>
  (ProjectId -> EngineeringAction -> route) ->
  (route -> ProjectId) ->
  (route -> EngineeringAction) ->
  R.Builder r route route
engineeringPath constructor projectOf actionOf =
  R.make constructor
    /- "projects"
    /+ R.Param (identityParam "project") projectOf
    /- "engineering"
    /+ R.Param (enumParam "action" engineeringActionText) actionOf

projectReviewPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
projectReviewPath =
  projectSubPath "review"

runPath :: R.Router r => (ProjectId -> RunId -> route) -> (route -> ProjectId) -> (route -> RunId) -> R.Builder r route route
runPath constructor projectOf runOf =
  R.make constructor
    /- "projects"
    /+ R.Param (identityParam "project") projectOf
    /- "runs"
    /+ R.Param (identityParam "run") runOf

runArtifactPath :: R.Router r => (ProjectId -> RunId -> route) -> (route -> ProjectId) -> (route -> RunId) -> R.Builder r route route
runArtifactPath constructor projectOf runOf =
  runPath constructor projectOf runOf /- "artifact"

workDecisionPath :: R.Router r => (WorkUnitId -> WorkDecision -> route) -> (route -> WorkUnitId) -> (route -> WorkDecision) -> R.Builder r route route
workDecisionPath constructor unitOf decisionOf =
  R.make constructor
    /- "work"
    /+ R.Param (identityParam "unit") unitOf
    /- "decision"
    /+ R.Param (enumParam "decision" workDecisionText) decisionOf

providerActionPath :: R.Router r => (ProviderAction -> route) -> (route -> ProviderAction) -> R.Builder r route route
providerActionPath constructor accessor =
  R.make constructor /- "settings" /- "provider" /+ R.Param (enumParam "action" providerActionText) accessor

-- Links ------------------------------------------------------------------------

newtype ByProject
  = ByProject {byProject :: ProjectId}

newtype ByUnit
  = ByUnit {byUnit :: WorkUnitId}

data ByDependency
  = ByDependency WorkUnitId DependencyId

newtype ByName
  = ByName {byName :: T.Text}

newtype ByMode
  = ByMode {byMode :: SetupMode}

newtype BySection
  = BySection {bySection :: SettingsSection}

-- | The link's path, for a @Location@ header or a data attribute.
linkText :: B.RelativeURL method -> T.Text
linkText =
  B.relativeURLToText

homeLink :: B.RelativeURL B.Get
homeLink =
  B.get H.NoPathParams (homePath H.NoPathParams)

sessionLink :: B.RelativeURL B.Post
sessionLink =
  B.post H.NoPathParams (sessionPath H.NoPathParams)

sessionEndedLink :: B.RelativeURL B.Get
sessionEndedLink =
  B.get H.NoPathParams (sessionEndedPath H.NoPathParams)

sessionRevokeLink :: B.RelativeURL B.Post
sessionRevokeLink =
  B.post H.NoPathParams (sessionRevokePath H.NoPathParams)

staticLink :: T.Text -> B.RelativeURL B.Get
staticLink name =
  B.get (ByName name) (staticPath ByName byName)

newProjectLink :: B.RelativeURL B.Get
newProjectLink =
  B.get H.NoPathParams (newProjectPath H.NoPathParams)

newProjectModeLink :: SetupMode -> B.RelativeURL B.Get
newProjectModeLink mode =
  B.get (ByMode mode) (newProjectModePath ByMode byMode)

setupLink :: B.RelativeURL B.Post
setupLink =
  B.post H.NoPathParams (setupPath H.NoPathParams)

projectLink :: ProjectId -> B.RelativeURL B.Get
projectLink project =
  B.get (ByProject project) (projectPath ByProject byProject)

projectQueueLink :: ProjectId -> B.RelativeURL B.Get
projectQueueLink project =
  B.get (ByProject project) (projectQueuePath ByProject byProject)

projectSettingsLink :: ProjectId -> B.RelativeURL B.Get
projectSettingsLink project =
  B.get (ByProject project) (projectSettingsPath ByProject byProject)

projectConfigurationLink :: ProjectId -> B.RelativeURL B.Get
projectConfigurationLink project =
  B.get (ByProject project) (projectConfigurationPath ByProject byProject)

saveConfigurationLink :: ProjectId -> B.RelativeURL B.Post
saveConfigurationLink project =
  B.post (ByProject project) (projectConfigurationPath ByProject byProject)

repositoryRetryLink :: ProjectId -> B.RelativeURL B.Post
repositoryRetryLink project =
  B.post (ByProject project) (repositoryRetryPath ByProject byProject)

repositoryWriteLink :: ProjectId -> B.RelativeURL B.Post
repositoryWriteLink project =
  B.post (ByProject project) (repositoryWritePath ByProject byProject)

newWorkLink :: ProjectId -> B.RelativeURL B.Get
newWorkLink project =
  B.get (ByProject project) (newWorkPath ByProject byProject)

createWorkLink :: ProjectId -> B.RelativeURL B.Post
createWorkLink project =
  B.post (ByProject project) (workPath ByProject byProject)

workUnitLink :: WorkUnitId -> B.RelativeURL B.Get
workUnitLink unit =
  B.get (ByUnit unit) (workUnitPath ByUnit byUnit)

saveWorkUnitLink :: WorkUnitId -> B.RelativeURL B.Post
saveWorkUnitLink unit =
  B.post (ByUnit unit) (workUnitPath ByUnit byUnit)

workMoveLink :: WorkUnitId -> B.RelativeURL B.Post
workMoveLink unit =
  B.post (ByUnit unit) (workMovePath ByUnit byUnit)

workDependenciesLink :: WorkUnitId -> B.RelativeURL B.Post
workDependenciesLink unit =
  B.post (ByUnit unit) (workDependenciesPath ByUnit byUnit)

workDependencyRemoveLink :: WorkUnitId -> DependencyId -> B.RelativeURL B.Post
workDependencyRemoveLink unit dependency =
  B.post
    (ByDependency unit dependency)
    (workDependencyRemovePath ByDependency (\(ByDependency u _) -> u) (\(ByDependency _ d) -> d))

settingsLink :: B.RelativeURL B.Get
settingsLink =
  B.get H.NoPathParams (settingsPath H.NoPathParams)

settingsSectionLink :: SettingsSection -> B.RelativeURL B.Get
settingsSectionLink section =
  B.get (BySection section) (settingsSectionPath BySection bySection)

saveSettingsSectionLink :: SettingsSection -> B.RelativeURL B.Post
saveSettingsSectionLink section =
  B.post (BySection section) (settingsSectionPath BySection bySection)

inboxLink :: B.RelativeURL B.Get
inboxLink =
  B.get H.NoPathParams (inboxPath H.NoPathParams)

engineersLink :: B.RelativeURL B.Get
engineersLink =
  B.get H.NoPathParams (engineersPath H.NoPathParams)

data ByAction
  = ByAction ProjectId EngineeringAction

engineeringLink :: ProjectId -> EngineeringAction -> B.RelativeURL B.Post
engineeringLink project action =
  B.post
    (ByAction project action)
    (engineeringPath ByAction (\(ByAction p _) -> p) (\(ByAction _ a) -> a))

projectReviewLink :: ProjectId -> B.RelativeURL B.Get
projectReviewLink project =
  B.get (ByProject project) (projectReviewPath ByProject byProject)

data ByRun
  = ByRun ProjectId RunId

runLink :: ProjectId -> RunId -> B.RelativeURL B.Get
runLink project run =
  B.get (ByRun project run) (runPath ByRun (\(ByRun p _) -> p) (\(ByRun _ r) -> r))

runArtifactLink :: ProjectId -> RunId -> B.RelativeURL B.Get
runArtifactLink project run =
  B.get (ByRun project run) (runArtifactPath ByRun (\(ByRun p _) -> p) (\(ByRun _ r) -> r))

data ByDecision
  = ByDecision WorkUnitId WorkDecision

workDecisionLink :: WorkUnitId -> WorkDecision -> B.RelativeURL B.Post
workDecisionLink unit decision =
  B.post
    (ByDecision unit decision)
    (workDecisionPath ByDecision (\(ByDecision u _) -> u) (\(ByDecision _ d) -> d))

newtype ByProviderAction
  = ByProviderAction {byProviderAction :: ProviderAction}

providerActionLink :: ProviderAction -> B.RelativeURL B.Post
providerActionLink action =
  B.post (ByProviderAction action) (providerActionPath ByProviderAction byProviderAction)
