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
  , skillsPath
  , skillActionPath
  , projectSkillsPath
  , projectSkillUsePath
  , runFilePath
  , runMarkPath
  , runCommentsPath
  , commentActionPath
  , groupReviewPath
  , runDeliveriesPath
  , deliveryPath
  , bardPath
  , allBardPath
  , allBriefingPath
  , allBriefingTextPath
  , allBriefingActionPath
  , briefingPath
  , briefingTextPath
  , BriefingAction (..)
  , briefingActionText
  , briefingActionPath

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
  , skillsLink
  , skillActionLink
  , projectSkillsLink
  , projectSkillUseLink
  , runFileLink
  , runMarkLink
  , runCommentsLink
  , commentActionLink
  , groupReviewLink
  , groupAcceptLink
  , runDeliveriesLink
  , deliveryLink
  , deliveryReceivedLink
  , bardLink
  , askBriefingLink
  , allBardLink
  , askAllBriefingLink
  , allBriefingLink
  , allBriefingTextLink
  , allBriefingActionLink
  , briefingLink
  , briefingTextLink
  , briefingActionLink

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
  , SkillAction (..)
  , skillActionText
  , SkillUse (..)
  , skillUseText
  , CommentAction (..)
  ) where

import Beeline.HTTP.Client qualified as H
import Beeline.Routing ((/+), (/-))
import Beeline.Routing qualified as R
import Brigid.Types qualified as B
import Data.Text qualified as T
import Data.Text.Read qualified as TR
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Data.Identity (identityParam)
import Lockstep.Kernel.Enum (parseEnumText)
import Lockstep.Kernel.Identity (BriefingId (..), DeliveryId (..), DependencyId (..), NoticeId (..), ProjectId (..), ProviderAccountId (..), ReviewCommentId (..), RunId (..), SkillId (..), WorkUnitId (..), identityText, parseIdentity)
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

-- | One provider account's actions in Settings.
data ProviderAction
  = CheckStatusAction
  | SignInAction
  | SendCodeAction
  | SignOutAction
  | -- | the person releases the account Lockstep holds after repeated limits
    ReleaseHoldAction
  | -- | its label and limits
    SaveAccountAction
  | DisconnectAction
  | ReconnectAction
  deriving (Bounded, Enum, Eq)

providerActionText :: ProviderAction -> T.Text
providerActionText action =
  case action of
    CheckStatusAction -> "status"
    SignInAction -> "sign-in"
    SendCodeAction -> "code"
    SignOutAction -> "sign-out"
    ReleaseHoldAction -> "release-hold"
    SaveAccountAction -> "save"
    DisconnectAction -> "disconnect"
    ReconnectAction -> "reconnect"

-- | What a person does to one Skill.
data SkillAction
  = SaveSkillAction
  | EnableSkillAction
  | DisableSkillAction
  deriving (Bounded, Enum, Eq)

skillActionText :: SkillAction -> T.Text
skillActionText action =
  case action of
    SaveSkillAction -> "save"
    EnableSkillAction -> "enable"
    DisableSkillAction -> "disable"

-- | A project uses an installation Skill, or does not.
data SkillUse
  = UseSkill
  | SkipSkill
  deriving (Bounded, Enum, Eq)

skillUseText :: SkillUse -> T.Text
skillUseText use =
  case use of
    UseSkill -> "use"
    SkipSkill -> "skip"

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
  | StartStagedAction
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
    StartStagedAction -> "start-staged"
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
  | -- | the Work Unit into Ready, and the Engineer started
    AddStartWorkAction
  | -- | every Work Unit the reply proposed into Ready, and the Engineer started
    AddAllStartWorkAction
  | AddAllWorkAction
  deriving (Bounded, Enum, Eq)

talkActionText :: TalkAction -> T.Text
talkActionText action =
  case action of
    AddStartWorkAction -> "add-and-start"
    AddAllWorkAction -> "add-all"
    AddAllStartWorkAction -> "add-all-and-start"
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

-- | A run's path; longer paths add their own parameters after it.
runPath :: R.Router r => (ProjectId -> RunId -> rest) -> (route -> ProjectId) -> (route -> RunId) -> R.Builder r route rest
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

providerActionPath :: R.Router r => (ProviderAccountId -> ProviderAction -> route) -> (route -> ProviderAccountId) -> (route -> ProviderAction) -> R.Builder r route route
providerActionPath constructor accountOf actionOf =
  R.make constructor
    /- "settings"
    /- "accounts"
    /+ R.Param (identityParam "account") accountOf
    /+ R.Param (enumParam "action" providerActionText) actionOf

-- | A place in a result's list of changed files (from 0).
indexParam :: T.Text -> R.ParameterDefinition Int
indexParam name =
  R.convertParam
    Nothing
    ( \t -> case TR.decimal t of
        Right (n, rest) | T.null rest && T.length t <= 6 -> Right n
        _ -> Left "not a file number"
    )
    (T.pack . show)
    (R.textParam name)

-- | One changed file of a run's result.
runFilePath :: R.Router r => (ProjectId -> RunId -> Int -> rest) -> (route -> ProjectId) -> (route -> RunId) -> (route -> Int) -> R.Builder r route rest
runFilePath constructor projectOf runOf indexOf =
  runPath constructor projectOf runOf /- "changes" /+ R.Param (indexParam "file") indexOf

-- | The person's review mark on one changed file of a run's result.
runMarkPath :: R.Router r => (ProjectId -> RunId -> Int -> route) -> (route -> ProjectId) -> (route -> RunId) -> (route -> Int) -> R.Builder r route route
runMarkPath constructor projectOf runOf indexOf =
  runFilePath constructor projectOf runOf indexOf /- "mark"

-- | New feedback on a run's result.
runCommentsPath :: R.Router r => (ProjectId -> RunId -> route) -> (route -> ProjectId) -> (route -> RunId) -> R.Builder r route route
runCommentsPath constructor projectOf runOf =
  runPath constructor projectOf runOf /- "comments"

-- | Feedback resolved, or open again.
data CommentAction
  = ResolveComment
  | ReopenComment
  deriving (Bounded, Enum, Eq)

commentActionText :: CommentAction -> T.Text
commentActionText action =
  case action of
    ResolveComment -> "resolve"
    ReopenComment -> "reopen"

commentActionPath :: R.Router r => (ProjectId -> RunId -> ReviewCommentId -> CommentAction -> route) -> (route -> ProjectId) -> (route -> RunId) -> (route -> ReviewCommentId) -> (route -> CommentAction) -> R.Builder r route route
commentActionPath constructor projectOf runOf commentOf actionOf =
  runPath constructor projectOf runOf
    /- "comments"
    /+ R.Param (identityParam "comment") commentOf
    /+ R.Param (enumParam "action" commentActionText) actionOf

-- | The project's results waiting for a person, to review and accept together.
groupReviewPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
groupReviewPath constructor accessor =
  projectReviewPath constructor accessor /- "group"

-- | A delivery prepared of a run's result.
runDeliveriesPath :: R.Router r => (ProjectId -> RunId -> route) -> (route -> ProjectId) -> (route -> RunId) -> R.Builder r route route
runDeliveriesPath constructor projectOf runOf =
  runPath constructor projectOf runOf /- "deliveries"

-- | A prepared delivery, sent once.
deliveryPath :: R.Router r => (ProjectId -> DeliveryId -> route) -> (route -> ProjectId) -> (route -> DeliveryId) -> R.Builder r route route
deliveryPath constructor projectOf deliveryOf =
  R.make constructor
    /- "projects"
    /+ R.Param (identityParam "project") projectOf
    /- "deliveries"
    /+ R.Param (identityParam "delivery") deliveryOf

-- | The project's Bard: its briefings for the person, and asking for one.
bardPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
bardPath =
  projectSubPath "bard"

-- | One briefing, as written.
briefingPath :: R.Router r => (ProjectId -> BriefingId -> rest) -> (route -> ProjectId) -> (route -> BriefingId) -> R.Builder r route rest
briefingPath constructor projectOf briefingOf =
  R.make constructor
    /- "projects"
    /+ R.Param (identityParam "project") projectOf
    /- "bard"
    /+ R.Param (identityParam "briefing") briefingOf

-- | One briefing as a plain text file.
briefingTextPath :: R.Router r => (ProjectId -> BriefingId -> route) -> (route -> ProjectId) -> (route -> BriefingId) -> R.Builder r route route
briefingTextPath constructor projectOf briefingOf =
  briefingPath constructor projectOf briefingOf /- "briefing.txt"

-- | The Bard of all the person's projects: their briefings of all of them, and asking for one.
allBardPath :: R.Router r => route -> R.Builder r route route
allBardPath route =
  R.make route /- "bard"

-- | One briefing of all projects, as written.
allBriefingPath :: R.Router r => (BriefingId -> rest) -> (route -> BriefingId) -> R.Builder r route rest
allBriefingPath constructor briefingOf =
  R.make constructor
    /- "bard"
    /+ R.Param (identityParam "briefing") briefingOf

allBriefingTextPath :: R.Router r => (BriefingId -> route) -> (route -> BriefingId) -> R.Builder r route route
allBriefingTextPath constructor briefingOf =
  allBriefingPath constructor briefingOf /- "briefing.txt"

allBriefingActionPath :: R.Router r => (BriefingId -> BriefingAction -> route) -> (route -> BriefingId) -> (route -> BriefingAction) -> R.Builder r route route
allBriefingActionPath constructor briefingOf actionOf =
  allBriefingPath constructor briefingOf
    /+ R.Param (enumParam "action" briefingActionText) actionOf

-- | What a person does with a briefing of theirs.
data BriefingAction
  = CancelBriefing
  | CheckInBriefing
  deriving (Bounded, Enum, Eq)

briefingActionText :: BriefingAction -> T.Text
briefingActionText action =
  case action of
    CancelBriefing -> "cancel"
    CheckInBriefing -> "check-in"

briefingActionPath :: R.Router r => (ProjectId -> BriefingId -> BriefingAction -> route) -> (route -> ProjectId) -> (route -> BriefingId) -> (route -> BriefingAction) -> R.Builder r route route
briefingActionPath constructor projectOf briefingOf actionOf =
  briefingPath constructor projectOf briefingOf
    /+ R.Param (enumParam "action" briefingActionText) actionOf

-- | A new installation Skill.
skillsPath :: R.Router r => route -> R.Builder r route route
skillsPath route =
  R.make route /- "skills"

skillActionPath :: R.Router r => (SkillId -> SkillAction -> route) -> (route -> SkillId) -> (route -> SkillAction) -> R.Builder r route route
skillActionPath constructor skillOf actionOf =
  R.make constructor
    /- "skills"
    /+ R.Param (identityParam "skill") skillOf
    /+ R.Param (enumParam "action" skillActionText) actionOf

-- | A new Skill of one project.
projectSkillsPath :: R.Router r => (ProjectId -> route) -> (route -> ProjectId) -> R.Builder r route route
projectSkillsPath =
  projectSubPath "skills"

projectSkillUsePath :: R.Router r => (ProjectId -> SkillId -> SkillUse -> route) -> (route -> ProjectId) -> (route -> SkillId) -> (route -> SkillUse) -> R.Builder r route route
projectSkillUsePath constructor projectOf skillOf useOf =
  R.make constructor
    /- "projects"
    /+ R.Param (identityParam "project") projectOf
    /- "skills"
    /+ R.Param (identityParam "skill") skillOf
    /+ R.Param (enumParam "use" skillUseText) useOf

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

data ByProviderAction
  = ByProviderAction ProviderAccountId ProviderAction

providerActionLink :: ProviderAccountId -> ProviderAction -> B.RelativeURL B.Post
providerActionLink account action =
  B.post
    (ByProviderAction account action)
    (providerActionPath ByProviderAction (\(ByProviderAction a _) -> a) (\(ByProviderAction _ x) -> x))

data ByRunFile
  = ByRunFile ProjectId RunId Int

runFileLink :: ProjectId -> RunId -> Int -> B.RelativeURL B.Get
runFileLink project run index =
  B.get (ByRunFile project run index) (runFilePath ByRunFile (\(ByRunFile p _ _) -> p) (\(ByRunFile _ r _) -> r) (\(ByRunFile _ _ i) -> i))

runMarkLink :: ProjectId -> RunId -> Int -> B.RelativeURL B.Post
runMarkLink project run index =
  B.post (ByRunFile project run index) (runMarkPath ByRunFile (\(ByRunFile p _ _) -> p) (\(ByRunFile _ r _) -> r) (\(ByRunFile _ _ i) -> i))

runCommentsLink :: ProjectId -> RunId -> B.RelativeURL B.Post
runCommentsLink project run =
  B.post (ByRun project run) (runCommentsPath ByRun (\(ByRun p _) -> p) (\(ByRun _ r) -> r))

data ByComment
  = ByComment ProjectId RunId ReviewCommentId CommentAction

commentActionLink :: ProjectId -> RunId -> ReviewCommentId -> CommentAction -> B.RelativeURL B.Post
commentActionLink project run comment action =
  B.post
    (ByComment project run comment action)
    (commentActionPath ByComment (\(ByComment p _ _ _) -> p) (\(ByComment _ r _ _) -> r) (\(ByComment _ _ c _) -> c) (\(ByComment _ _ _ a) -> a))

groupReviewLink :: ProjectId -> B.RelativeURL B.Get
groupReviewLink project =
  B.get (ByProject project) (groupReviewPath ByProject byProject)

groupAcceptLink :: ProjectId -> B.RelativeURL B.Post
groupAcceptLink project =
  B.post (ByProject project) (groupReviewPath ByProject byProject)

runDeliveriesLink :: ProjectId -> RunId -> B.RelativeURL B.Post
runDeliveriesLink project run =
  B.post (ByRun project run) (runDeliveriesPath ByRun (\(ByRun p _) -> p) (\(ByRun _ r) -> r))

bardLink :: ProjectId -> B.RelativeURL B.Get
bardLink project =
  B.get (ByProject project) (bardPath ByProject byProject)

askBriefingLink :: ProjectId -> B.RelativeURL B.Post
askBriefingLink project =
  B.post (ByProject project) (bardPath ByProject byProject)

data ByBriefing
  = ByBriefing ProjectId BriefingId

briefingLink :: ProjectId -> BriefingId -> B.RelativeURL B.Get
briefingLink project briefing =
  B.get (ByBriefing project briefing) (briefingPath ByBriefing (\(ByBriefing p _) -> p) (\(ByBriefing _ b) -> b))

briefingTextLink :: ProjectId -> BriefingId -> B.RelativeURL B.Get
briefingTextLink project briefing =
  B.get (ByBriefing project briefing) (briefingTextPath ByBriefing (\(ByBriefing p _) -> p) (\(ByBriefing _ b) -> b))

data ByBriefingAction
  = ByBriefingAction ProjectId BriefingId BriefingAction

briefingActionLink :: ProjectId -> BriefingId -> BriefingAction -> B.RelativeURL B.Post
briefingActionLink project briefing action =
  B.post
    (ByBriefingAction project briefing action)
    (briefingActionPath ByBriefingAction (\(ByBriefingAction p _ _) -> p) (\(ByBriefingAction _ b _) -> b) (\(ByBriefingAction _ _ a) -> a))

allBardLink :: B.RelativeURL B.Get
allBardLink =
  B.get H.NoPathParams (allBardPath H.NoPathParams)

askAllBriefingLink :: B.RelativeURL B.Post
askAllBriefingLink =
  B.post H.NoPathParams (allBardPath H.NoPathParams)

newtype ByAllBriefing
  = ByAllBriefing {byAllBriefing :: BriefingId}

allBriefingLink :: BriefingId -> B.RelativeURL B.Get
allBriefingLink briefing =
  B.get (ByAllBriefing briefing) (allBriefingPath ByAllBriefing byAllBriefing)

allBriefingTextLink :: BriefingId -> B.RelativeURL B.Get
allBriefingTextLink briefing =
  B.get (ByAllBriefing briefing) (allBriefingTextPath ByAllBriefing byAllBriefing)

data ByAllBriefingAction
  = ByAllBriefingAction BriefingId BriefingAction

allBriefingActionLink :: BriefingId -> BriefingAction -> B.RelativeURL B.Post
allBriefingActionLink briefing action =
  B.post
    (ByAllBriefingAction briefing action)
    (allBriefingActionPath ByAllBriefingAction (\(ByAllBriefingAction b _) -> b) (\(ByAllBriefingAction _ a) -> a))

data ByDelivery
  = ByDelivery ProjectId DeliveryId

deliveryLink :: ProjectId -> DeliveryId -> B.RelativeURL B.Get
deliveryLink project delivery =
  B.get (ByDelivery project delivery) (deliveryPath ByDelivery (\(ByDelivery p _) -> p) (\(ByDelivery _ d) -> d))

-- | The person says they received the delivery in full.
deliveryReceivedLink :: ProjectId -> DeliveryId -> B.RelativeURL B.Post
deliveryReceivedLink project delivery =
  B.post (ByDelivery project delivery) (deliveryPath ByDelivery (\(ByDelivery p _) -> p) (\(ByDelivery _ d) -> d))

data BySkills
  = BySkills

skillsLink :: B.RelativeURL B.Post
skillsLink =
  B.post BySkills (skillsPath BySkills)

data BySkillAction
  = BySkillAction SkillId SkillAction

skillActionLink :: SkillId -> SkillAction -> B.RelativeURL B.Post
skillActionLink skill action =
  B.post
    (BySkillAction skill action)
    (skillActionPath BySkillAction (\(BySkillAction s _) -> s) (\(BySkillAction _ a) -> a))

projectSkillsLink :: ProjectId -> B.RelativeURL B.Post
projectSkillsLink project =
  B.post (ByProject project) (projectSkillsPath ByProject byProject)

data BySkillUse
  = BySkillUse ProjectId SkillId SkillUse

projectSkillUseLink :: ProjectId -> SkillId -> SkillUse -> B.RelativeURL B.Post
projectSkillUseLink project skill use =
  B.post
    (BySkillUse project skill use)
    (projectSkillUsePath BySkillUse (\(BySkillUse p _ _) -> p) (\(BySkillUse _ s _) -> s) (\(BySkillUse _ _ u) -> u))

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
