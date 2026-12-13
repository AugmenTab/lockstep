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
  , repositoryVersionControlPath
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
  , everyonePath
  , priorityPath
  , engineerConfigurationPath
  , unitActionPath
  , projectReviewPath
  , runPath
  , runArtifactPath
  , workDecisionPath
  , providerActionPath
  , documentsPath
  , planningPath
  , projectTalkPath
  , unitTalkPath
  , reviewTalkPath
  , talkPath
  , inboxViewPath
  , inboxEntryPath
  , inboxActionPath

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
  , repositoryVersionControlLink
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
  , everyoneLink
  , priorityLink
  , engineerConfigurationLink
  , unitActionLink
  , projectReviewLink
  , runLink
  , runArtifactLink
  , workDecisionLink
  , providerActionLink
  , documentsLink
  , planningLink
  , projectTalkLink
  , unitTalkLink
  , reviewTalkLink
  , talkLink
  , inboxViewLink
  , inboxEntryLink
  , inboxActionLink

    -- * Values in paths
  , setupModeParam
  , SettingsSection (..)
  , settingsSectionText
  , settingsSectionLabel
  , settingsSectionParam
  , allSettingsSections
  , EngineeringAction (..)
  , engineeringActionText
  , EveryoneAction (..)
  , PriorityMove (..)
  , UnitAction (..)
  , WorkDecision (..)
  , workDecisionText
  , ProviderAction (..)
  , providerActionText
  , DocSection (..)
  , PlanningAction (..)
  , TalkAction (..)
  , InboxFilter (..)
  , inboxFilterText
  , InboxScope (..)
  , inboxScopeText
  , InboxAction (..)
  ) where

import Beeline.HTTP.Client qualified as H
import Beeline.Routing ((/+), (/-))
import Beeline.Routing qualified as R
import Brigid.Types qualified as B
import Data.Text qualified as T
import Flipstone.Prelude

import Lockstep.Data.Identity (identityParam)
import Lockstep.Kernel.Enum (parseEnumText)
import Lockstep.Kernel.Identity (DependencyId (..), NoticeId (..), ProjectId (..), RunId (..), WorkUnitId (..), identityText, parseIdentity)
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
  | -- | lift the Engineer's pause
    ContinueAction
  | -- | stop one run that waits for an answer; the Engineer goes on
    StopRunAction
  deriving (Bounded, Enum, Eq)

engineeringActionText :: EngineeringAction -> T.Text
engineeringActionText action =
  case action of
    StartAction -> "start"
    StopAction -> "stop"
    PauseAction -> "pause"
    ResumeAction -> "resume"
    ApproveAction -> "approve"
    ContinueAction -> "continue"
    StopRunAction -> "stop-run"

-- | What a person does to every Engineer at once.
data EveryoneAction
  = PauseAllAction
  | ResumeAllAction
  deriving (Bounded, Enum, Eq)

everyoneActionText :: EveryoneAction -> T.Text
everyoneActionText action =
  case action of
    PauseAllAction -> "pause"
    ResumeAllAction -> "resume"

-- | Which way an Engineer moves in the installation's priority order.
data PriorityMove
  = PriorityUp
  | PriorityDown
  deriving (Bounded, Enum, Eq)

priorityMoveText :: PriorityMove -> T.Text
priorityMoveText move =
  case move of
    PriorityUp -> "up"
    PriorityDown -> "down"

-- | What a person does to a Work Unit's engineering.
data UnitAction
  = CancelUnitAction
  | RetryUnitAction
  deriving (Bounded, Enum, Eq)

unitActionText :: UnitAction -> T.Text
unitActionText action =
  case action of
    CancelUnitAction -> "cancel"
    RetryUnitAction -> "retry"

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
  | -- | the person releases the account Lockstep holds after repeated limits
    ReleaseHoldAction
  deriving (Bounded, Enum, Eq)

providerActionText :: ProviderAction -> T.Text
providerActionText action =
  case action of
    CheckStatusAction -> "status"
    SignInAction -> "sign-in"
    SendCodeAction -> "code"
    ReleaseHoldAction -> "release-hold"

-- | A part of the Requirements & plan tab.
data DocSection
  = RequirementsSection
  | PlanSection
  | DecisionsSection
  deriving (Bounded, Enum, Eq)

docSectionText :: DocSection -> T.Text
docSectionText section =
  case section of
    RequirementsSection -> "requirements"
    PlanSection -> "plan"
    DecisionsSection -> "decisions"

-- | What a person changes in a project's requirements, decisions or plan.
data PlanningAction
  = SaveRequirementsAction
  | ApproveRequirementsAction
  | DiscardRequirementsAction
  | RecordDecisionAction
  | WithdrawDecisionAction
  | StartPlanAction
  | SavePlanUnitAction
  | RemovePlanUnitAction
  | ImportPlanAction
  | RebasePlanAction
  | ApprovePlanAction
  | ApproveStartAction
  | DiscardPlanAction
  deriving (Bounded, Enum, Eq)

planningActionText :: PlanningAction -> T.Text
planningActionText action =
  case action of
    SaveRequirementsAction -> "save-requirements"
    ApproveRequirementsAction -> "approve-requirements"
    DiscardRequirementsAction -> "discard-requirements"
    RecordDecisionAction -> "record-decision"
    WithdrawDecisionAction -> "withdraw-decision"
    StartPlanAction -> "start-plan"
    SavePlanUnitAction -> "save-plan-unit"
    RemovePlanUnitAction -> "remove-plan-unit"
    ImportPlanAction -> "import-plan"
    RebasePlanAction -> "use-current-requirements"
    ApprovePlanAction -> "approve-plan"
    ApproveStartAction -> "approve-and-start"
    DiscardPlanAction -> "discard-plan"

-- | What a person does in a conversation with the Engineer.
data TalkAction
  = SendAction
  | AskPlanAction
  | CancelReplyAction
  | SendAgainAction
  | CaptureRequirementAction
  | CaptureDecisionAction
  | AddWorkAction
  deriving (Bounded, Enum, Eq)

talkActionText :: TalkAction -> T.Text
talkActionText action =
  case action of
    SendAction -> "send"
    AskPlanAction -> "ask-plan"
    CancelReplyAction -> "cancel"
    SendAgainAction -> "send-again"
    CaptureRequirementAction -> "capture-requirement"
    CaptureDecisionAction -> "capture-decision"
    AddWorkAction -> "add-work"

-- | Which Inbox entries are shown.
data InboxFilter
  = NeedsResponseFilter
  | UnreadFilter
  | AllFilter
  | AnsweredFilter
  deriving (Bounded, Enum, Eq)

inboxFilterText :: InboxFilter -> T.Text
inboxFilterText filter' =
  case filter' of
    NeedsResponseFilter -> "needs-response"
    UnreadFilter -> "unread"
    AllFilter -> "all"
    AnsweredFilter -> "answered"

-- | Every project's entries, or one project's.
data InboxScope
  = AllProjects
  | OneProject ProjectId
  deriving (Eq)

inboxScopeText :: InboxScope -> T.Text
inboxScopeText scope =
  case scope of
    AllProjects -> "all"
    OneProject p -> identityText p

inboxScopeFromText :: T.Text -> Maybe InboxScope
inboxScopeFromText t
  | t == "all" = Just AllProjects
  | otherwise = OneProject <$> parseIdentity t

inboxScopeParam :: R.ParameterDefinition InboxScope
inboxScopeParam =
  R.convertParam Nothing (maybe (Left "unknown scope") Right . inboxScopeFromText) inboxScopeText (R.textParam "scope")

-- | What a person does in the Inbox.
data InboxAction
  = ShowAction
  | MarkReadAction
  | MarkUnreadAction
  deriving (Bounded, Enum, Eq)

inboxActionText :: InboxAction -> T.Text
inboxActionText action =
  case action of
    ShowAction -> "show"
    MarkReadAction -> "read"
    MarkUnreadAction -> "unread"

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

repositoryVersionControlPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
repositoryVersionControlPath constructor accessor =
  projectSubPath "repository" constructor accessor /- "version-control"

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

everyonePath :: R.Router r => (EveryoneAction -> route) -> (route -> EveryoneAction) -> R.Builder r route route
everyonePath constructor accessor =
  R.make constructor /- "engineers" /- "all" /+ R.Param (enumParam "action" everyoneActionText) accessor

priorityPath :: R.Router r => (ProjectId -> PriorityMove -> route) -> (route -> ProjectId) -> (route -> PriorityMove) -> R.Builder r route route
priorityPath constructor projectOf moveOf =
  R.make constructor
    /- "projects"
    /+ R.Param (identityParam "project") projectOf
    /- "priority"
    /+ R.Param (enumParam "move" priorityMoveText) moveOf

engineerConfigurationPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
engineerConfigurationPath =
  projectSubPath "engineer"

unitActionPath :: R.Router r => (WorkUnitId -> UnitAction -> route) -> (route -> WorkUnitId) -> (route -> UnitAction) -> R.Builder r route route
unitActionPath constructor unitOf actionOf =
  R.make constructor
    /- "work"
    /+ R.Param (identityParam "unit") unitOf
    /- "engineering"
    /+ R.Param (enumParam "action" unitActionText) actionOf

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

documentsPath :: R.Router r => (ProjectId -> DocSection -> route) -> (route -> ProjectId) -> (route -> DocSection) -> R.Builder r route route
documentsPath constructor projectOf sectionOf =
  R.make constructor
    /- "projects"
    /+ R.Param (identityParam "project") projectOf
    /- "documents"
    /+ R.Param (enumParam "section" docSectionText) sectionOf

planningPath :: R.Router r => (ProjectId -> PlanningAction -> route) -> (route -> ProjectId) -> (route -> PlanningAction) -> R.Builder r route route
planningPath constructor projectOf actionOf =
  R.make constructor
    /- "projects"
    /+ R.Param (identityParam "project") projectOf
    /- "planning"
    /+ R.Param (enumParam "action" planningActionText) actionOf

projectTalkPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
projectTalkPath =
  projectSubPath "talk"

unitTalkPath :: R.Router r => (WorkUnitId -> route) -> (route -> WorkUnitId) -> R.Builder r route route
unitTalkPath constructor accessor =
  workUnitPath constructor accessor /- "talk"

reviewTalkPath :: R.Router r => (ProjectId -> RunId -> route) -> (route -> ProjectId) -> (route -> RunId) -> R.Builder r route route
reviewTalkPath constructor projectOf runOf =
  runPath constructor projectOf runOf /- "talk"

talkPath :: R.Router r => (ProjectId -> TalkAction -> route) -> (route -> ProjectId) -> (route -> TalkAction) -> R.Builder r route route
talkPath constructor projectOf actionOf =
  R.make constructor
    /- "projects"
    /+ R.Param (identityParam "project") projectOf
    /- "talk"
    /+ R.Param (enumParam "action" talkActionText) actionOf

inboxViewPath :: R.Router r => (InboxFilter -> InboxScope -> route) -> (route -> InboxFilter) -> (route -> InboxScope) -> R.Builder r route route
inboxViewPath constructor filterOf scopeOf =
  R.make constructor
    /- "inbox"
    /+ R.Param (enumParam "filter" inboxFilterText) filterOf
    /+ R.Param inboxScopeParam scopeOf

inboxEntryPath ::
  R.Router r =>
  (InboxFilter -> InboxScope -> NoticeId -> route) ->
  (route -> InboxFilter) ->
  (route -> InboxScope) ->
  (route -> NoticeId) ->
  R.Builder r route route
inboxEntryPath constructor filterOf scopeOf noticeOf =
  R.make constructor
    /- "inbox"
    /+ R.Param (enumParam "filter" inboxFilterText) filterOf
    /+ R.Param inboxScopeParam scopeOf
    /+ R.Param (identityParam "notice") noticeOf

inboxActionPath :: R.Router r => (InboxAction -> route) -> (route -> InboxAction) -> R.Builder r route route
inboxActionPath constructor accessor =
  R.make constructor /- "inbox" /- "do" /+ R.Param (enumParam "action" inboxActionText) accessor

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

repositoryVersionControlLink :: ProjectId -> B.RelativeURL B.Post
repositoryVersionControlLink project =
  B.post (ByProject project) (repositoryVersionControlPath ByProject byProject)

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

newtype ByEveryone
  = ByEveryone {byEveryone :: EveryoneAction}

everyoneLink :: EveryoneAction -> B.RelativeURL B.Post
everyoneLink action =
  B.post (ByEveryone action) (everyonePath ByEveryone byEveryone)

data ByPriority
  = ByPriority ProjectId PriorityMove

priorityLink :: ProjectId -> PriorityMove -> B.RelativeURL B.Post
priorityLink project move =
  B.post
    (ByPriority project move)
    (priorityPath ByPriority (\(ByPriority p _) -> p) (\(ByPriority _ m) -> m))

engineerConfigurationLink :: ProjectId -> B.RelativeURL B.Post
engineerConfigurationLink project =
  B.post (ByProject project) (engineerConfigurationPath ByProject byProject)

data ByUnitAction
  = ByUnitAction WorkUnitId UnitAction

unitActionLink :: WorkUnitId -> UnitAction -> B.RelativeURL B.Post
unitActionLink unit action =
  B.post
    (ByUnitAction unit action)
    (unitActionPath ByUnitAction (\(ByUnitAction u _) -> u) (\(ByUnitAction _ a) -> a))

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

data BySection'
  = BySection' ProjectId DocSection

documentsLink :: ProjectId -> DocSection -> B.RelativeURL B.Get
documentsLink project section =
  B.get (BySection' project section) (documentsPath BySection' (\(BySection' p _) -> p) (\(BySection' _ s) -> s))

data ByPlanning
  = ByPlanning ProjectId PlanningAction

planningLink :: ProjectId -> PlanningAction -> B.RelativeURL B.Post
planningLink project action =
  B.post (ByPlanning project action) (planningPath ByPlanning (\(ByPlanning p _) -> p) (\(ByPlanning _ a) -> a))

projectTalkLink :: ProjectId -> B.RelativeURL B.Get
projectTalkLink project =
  B.get (ByProject project) (projectTalkPath ByProject byProject)

unitTalkLink :: WorkUnitId -> B.RelativeURL B.Get
unitTalkLink unit =
  B.get (ByUnit unit) (unitTalkPath ByUnit byUnit)

reviewTalkLink :: ProjectId -> RunId -> B.RelativeURL B.Get
reviewTalkLink project run =
  B.get (ByRun project run) (reviewTalkPath ByRun (\(ByRun p _) -> p) (\(ByRun _ r) -> r))

data ByTalk
  = ByTalk ProjectId TalkAction

talkLink :: ProjectId -> TalkAction -> B.RelativeURL B.Post
talkLink project action =
  B.post (ByTalk project action) (talkPath ByTalk (\(ByTalk p _) -> p) (\(ByTalk _ a) -> a))

data ByInbox
  = ByInbox InboxFilter InboxScope

inboxViewLink :: InboxFilter -> InboxScope -> B.RelativeURL B.Get
inboxViewLink filter' scope =
  B.get (ByInbox filter' scope) (inboxViewPath ByInbox (\(ByInbox f _) -> f) (\(ByInbox _ s) -> s))

data ByEntry
  = ByEntry InboxFilter InboxScope NoticeId

inboxEntryLink :: InboxFilter -> InboxScope -> NoticeId -> B.RelativeURL B.Get
inboxEntryLink filter' scope notice =
  B.get (ByEntry filter' scope notice) (inboxEntryPath ByEntry (\(ByEntry f _ _) -> f) (\(ByEntry _ s _) -> s) (\(ByEntry _ _ n) -> n))

newtype ByInboxAction
  = ByInboxAction {byInboxAction :: InboxAction}

inboxActionLink :: InboxAction -> B.RelativeURL B.Post
inboxActionLink action =
  B.post (ByInboxAction action) (inboxActionPath ByInboxAction byInboxAction)
