{-# LANGUAGE DataKinds #-}

{- | Every route of the application. Static assets and the health check are
answered by the server before routing (see "Lockstep.Server"); everything here
is a page or a change, and every one except opening a session needs the
owner's session.
-}
module Lockstep.Routes
  ( Routes
  , routes
  , dispatch
  ) where

import Beeline.Routing ((/:))
import Beeline.Routing qualified as R
import Flipstone.Prelude
import Network.Wai qualified as Wai
import Orb qualified
import Shrubbery qualified

import Lockstep.Routes.Bard qualified as Bard
import Lockstep.Routes.Conversation qualified as Conversation
import Lockstep.Routes.Engineering qualified as Engineering
import Lockstep.Routes.Home qualified as Home
import Lockstep.Routes.Inbox qualified as Inbox
import Lockstep.Routes.Planning qualified as Planning
import Lockstep.Routes.Projects qualified as Projects
import Lockstep.Routes.Review qualified as Review
import Lockstep.Routes.Session qualified as Session
import Lockstep.Routes.Settings qualified as Settings
import Lockstep.Routes.Skills qualified as Skills
import Lockstep.Routes.Work qualified as Work
import Lockstep.Types (Lockstep)

type Routes =
  Shrubbery.Union
    [ Home.Home
    , Home.Inbox
    , Home.Engineers
    , Session.SessionNew
    , Session.SessionCreate
    , Session.SessionEnded
    , Session.SessionRevoke
    , Projects.NewProject
    , Projects.NewProjectMode
    , Projects.SetupGet
    , Projects.SetupPost
    , Projects.ProjectOverview
    , Projects.ProjectQueue
    , Projects.ProjectSettings
    , Projects.ConfigurationGet
    , Projects.ConfigurationPost
    , Projects.RepositoryRetry
    , Projects.RepositoryWrite
    , Projects.RepositoryVersionControl
    , Work.NewWork
    , Work.CreateWork
    , Work.WorkUnitGet
    , Work.WorkUnitSave
    , Work.WorkUnitMove
    , Work.DependencyAdd
    , Work.DependencyRemove
    , Settings.SettingsGet
    , Settings.SettingsSectionGet
    , Settings.SettingsSectionPost
    , Settings.ProviderActionPost
    , Review.RunFileGet
    , Review.RunMarkPost
    , Review.RunCommentsPost
    , Review.CommentActionPost
    , Review.GroupReviewGet
    , Review.GroupAcceptPost
    , Review.RunDeliveriesPost
    , Review.DeliveryGet
    , Review.DeliveryReceivedPost
    , Bard.BardGet
    , Bard.BriefingsPost
    , Bard.BriefingGet
    , Bard.BriefingActionPost
    , Bard.BriefingTextGet
    , Bard.AllBardGet
    , Bard.AllBriefingsPost
    , Bard.AllBriefingGet
    , Bard.AllBriefingActionPost
    , Bard.AllBriefingTextGet
    , Skills.SkillsPost
    , Skills.SkillActionPost
    , Skills.ProjectSkillsPost
    , Skills.ProjectSkillUsePost
    , Engineering.EngineeringPost
    , Engineering.EveryonePost
    , Engineering.PriorityPost
    , Engineering.EngineerConfigurationPost
    , Engineering.UnitActionPost
    , Engineering.ProjectReview
    , Engineering.RunGet
    , Engineering.RunArtifact
    , Engineering.WorkDecisionPost
    , Planning.DocumentsGet
    , Planning.PlanningPost
    , Conversation.ProjectTalk
    , Conversation.UnitTalk
    , Conversation.ReviewTalk
    , Conversation.TalkPost
    , Inbox.InboxActionPost
    , Inbox.InboxView
    , Inbox.InboxEntryGet
    ]

routes :: Orb.ServerRouter r => r Routes
routes =
  R.routeList $
    Orb.get Home.home
      /: Orb.get Home.inbox
      /: Orb.get Home.engineers
      /: Orb.get Session.sessionNew
      /: Orb.post Session.sessionCreate
      /: Orb.get Session.sessionEnded
      /: Orb.post Session.sessionRevoke
      /: Orb.get Projects.newProject
      /: Orb.get Projects.newProjectMode
      /: Orb.get Projects.setupGet
      /: Orb.post Projects.setupPost
      /: Orb.get Projects.projectOverview
      /: Orb.get Projects.projectQueue
      /: Orb.get Projects.projectSettings
      /: Orb.get Projects.configurationGet
      /: Orb.post Projects.configurationPost
      /: Orb.post Projects.repositoryRetry
      /: Orb.post Projects.repositoryWrite
      /: Orb.post Projects.repositoryVersionControl
      /: Orb.get Work.newWork
      /: Orb.post Work.createWork
      /: Orb.get Work.workUnitGet
      /: Orb.post Work.workUnitSave
      /: Orb.post Work.workUnitMove
      /: Orb.post Work.dependencyAdd
      /: Orb.post Work.dependencyRemove
      /: Orb.get Settings.settingsGet
      /: Orb.get Settings.settingsSectionGet
      /: Orb.post Settings.settingsSectionPost
      /: Orb.post Settings.providerActionPost
      /: Orb.get Review.runFileGet
      /: Orb.post Review.runMarkPost
      /: Orb.post Review.runCommentsPost
      /: Orb.post Review.commentActionPost
      /: Orb.get Review.groupReviewGet
      /: Orb.post Review.groupAcceptPost
      /: Orb.post Review.runDeliveriesPost
      /: Orb.get Review.deliveryGet
      /: Orb.post Review.deliveryReceivedPost
      /: Orb.get Bard.bardGet
      /: Orb.post Bard.briefingsPost
      /: Orb.get Bard.briefingGet
      /: Orb.post Bard.briefingActionPost
      /: Orb.get Bard.briefingTextGet
      /: Orb.get Bard.allBardGet
      /: Orb.post Bard.allBriefingsPost
      /: Orb.get Bard.allBriefingGet
      /: Orb.post Bard.allBriefingActionPost
      /: Orb.get Bard.allBriefingTextGet
      /: Orb.post Skills.skillsPost
      /: Orb.post Skills.skillActionPost
      /: Orb.post Skills.projectSkillsPost
      /: Orb.post Skills.projectSkillUsePost
      /: Orb.post Engineering.engineeringPost
      /: Orb.post Engineering.everyonePost
      /: Orb.post Engineering.priorityPost
      /: Orb.post Engineering.engineerConfigurationPost
      /: Orb.post Engineering.unitActionPost
      /: Orb.get Engineering.projectReview
      /: Orb.get Engineering.runGet
      /: Orb.get Engineering.runArtifact
      /: Orb.post Engineering.workDecisionPost
      /: Orb.get Planning.documentsGet
      /: Orb.post Planning.planningPost
      /: Orb.get Conversation.projectTalk
      /: Orb.get Conversation.unitTalk
      /: Orb.get Conversation.reviewTalk
      /: Orb.post Conversation.talkPost
      /: Orb.post Inbox.inboxActionPost
      /: Orb.get Inbox.inboxView
      /: Orb.get Inbox.inboxEntryGet
      /: R.emptyRoutes

dispatch :: Routes -> Lockstep Wai.ResponseReceived
dispatch =
  Orb.dispatch
