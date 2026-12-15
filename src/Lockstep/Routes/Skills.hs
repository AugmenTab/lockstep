{-# LANGUAGE TypeFamilies #-}

{- | Managing Skills: adding one for every project (Settings, Engineering &
Skills) or for one project (its Settings), changing it, turning it on or off,
and a project using an installation Skill or not.
-}
module Lockstep.Routes.Skills
  ( SkillsPost (..)
  , skillsPost
  , SkillActionPost (..)
  , skillActionPost
  , ProjectSkillsPost (..)
  , projectSkillsPost
  , ProjectSkillUsePost (..)
  , projectSkillUsePost
  ) where

import Beeline.Routing qualified as R
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O

import Lockstep.Components.Page (Active (..))
import Lockstep.Components.Pages (ProjectTab (..), projectPage)
import Lockstep.Data.Skill (Skill (..))
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession)
import Lockstep.Kernel.Engineering (roleText)
import Lockstep.Kernel.Identity (ProjectId, SkillId)
import Lockstep.Projects (ProjectView (..))
import Lockstep.Routes.Common (SettingsSection (..), SkillAction (..), SkillUse (..))
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Respond (PageResponses, Respond, engineerSettings, formHandler, notFound, ownerPage, redirect, viewName, withProject)
import Lockstep.Routes.Settings (settingsResponse)
import Lockstep.Session (Owner (..))
import Lockstep.Skills (SkillInput (..), addSkill, enableSkill, saveSkill, turnOffForProject)
import Lockstep.Types (Lockstep)
import Lockstep.Validation qualified as V

-- | A Skill's form as typed: its activities are the boxes left checked.
skillInput :: V.Validator Orb.Form SkillInput
skillInput =
  SkillInput
    <$> V.optionalText F.skillNameField
    <*> V.optionalText F.skillDescriptionField
    <*> V.optionalText F.skillTextField
    <*> V.withDefault [] (V.optional F.activitiesField (V.list (V.boundedEnum roleText)))

-- | The project's Settings, saying why what was asked was refused.
projectRefused :: Owner -> ProjectView -> T.Text -> Respond
projectRefused owner view reason =
  Orb.return409
    =<< ownerPage
      owner
      (ActiveProject (DB.entityKey (viewProject view)))
      (viewName view)
      [T.pack "Projects", viewName view]
      Nothing
      . (\setting -> projectPage view (SettingsTab setting) (Just (True, reason)))
    =<< engineerSettings owner

data SkillsPost = SkillsPost

skillsPost :: R.Router r => R.Builder r SkillsPost SkillsPost
skillsPost =
  Common.skillsPath SkillsPost

instance Orb.HasHandler SkillsPost where
  type HandlerRequestBody SkillsPost = SkillInput
  type HandlerResponses SkillsPost = PageResponses
  type HandlerPermissionAction SkillsPost = OwnerSession
  type HandlerMonad SkillsPost = Lockstep

  routeHandler =
    formHandler "Skills.Add" skillInput $ \req owner -> do
      added <- addSkill (DB.entityKey (ownerHuman owner)) Nothing (Orb.reqBody req)
      case added of
        Right _ -> redirect (Common.settingsSectionLink Engineering)
        Left problem -> settingsResponse Orb.return422 owner Engineering (Just (True, problem))

data SkillActionPost
  = SkillActionPost
  { skillActionSkill :: SkillId
  , skillActionAction :: SkillAction
  }

skillActionPost :: R.Router r => R.Builder r SkillActionPost SkillActionPost
skillActionPost =
  Common.skillActionPath SkillActionPost skillActionSkill skillActionAction

instance Orb.HasHandler SkillActionPost where
  type HandlerRequestBody SkillActionPost = SkillInput
  type HandlerResponses SkillActionPost = PageResponses
  type HandlerPermissionAction SkillActionPost = OwnerSession
  type HandlerMonad SkillActionPost = Lockstep

  routeHandler =
    formHandler "Skills.Action" skillInput $ \req owner -> do
      let
        key = skillActionSkill (Orb.reqRoute req)
        human = DB.entityKey (ownerHuman owner)
        act =
          case skillActionAction (Orb.reqRoute req) of
            SaveSkillAction -> saveSkill human key (Orb.reqBody req)
            EnableSkillAction -> Right () <$ enableSkill human key True
            DisableSkillAction -> Right () <$ enableSkill human key False
      found <- O.findEntity DB.skillTable key
      case fmap (skillProject . DB.entity) found of
        Nothing -> notFound owner
        -- An installation Skill: answered on Settings, Engineering & Skills.
        Just Nothing -> do
          done <- act
          case done of
            Right () -> redirect (Common.settingsSectionLink Engineering)
            Left problem -> settingsResponse Orb.return422 owner Engineering (Just (True, problem))
        -- A project's own: only within the owner's workspace, answered on its Settings.
        Just (Just project) ->
          withProject owner project $ \view -> do
            done <- act
            case done of
              Right () -> redirect (Common.projectSettingsLink project)
              Left problem -> projectRefused owner view problem

newtype ProjectSkillsPost
  = ProjectSkillsPost {projectSkillsProject :: ProjectId}

projectSkillsPost :: R.Router r => R.Builder r ProjectSkillsPost ProjectSkillsPost
projectSkillsPost =
  Common.projectSkillsPath ProjectSkillsPost projectSkillsProject

instance Orb.HasHandler ProjectSkillsPost where
  type HandlerRequestBody ProjectSkillsPost = SkillInput
  type HandlerResponses ProjectSkillsPost = PageResponses
  type HandlerPermissionAction ProjectSkillsPost = OwnerSession
  type HandlerMonad ProjectSkillsPost = Lockstep

  routeHandler =
    formHandler "Skills.Project.Add" skillInput $ \req owner ->
      withProject owner (projectSkillsProject (Orb.reqRoute req)) $ \view -> do
        let
          project = DB.entityKey (viewProject view)
        added <- addSkill (DB.entityKey (ownerHuman owner)) (Just project) (Orb.reqBody req)
        case added of
          Right _ -> redirect (Common.projectSettingsLink project)
          Left problem -> projectRefused owner view problem

data ProjectSkillUsePost
  = ProjectSkillUsePost
  { useProject :: ProjectId
  , useSkill :: SkillId
  , useUse :: SkillUse
  }

projectSkillUsePost :: R.Router r => R.Builder r ProjectSkillUsePost ProjectSkillUsePost
projectSkillUsePost =
  Common.projectSkillUsePath ProjectSkillUsePost useProject useSkill useUse

instance Orb.HasHandler ProjectSkillUsePost where
  type HandlerRequestBody ProjectSkillUsePost = ()
  type HandlerResponses ProjectSkillUsePost = PageResponses
  type HandlerPermissionAction ProjectSkillUsePost = OwnerSession
  type HandlerMonad ProjectSkillUsePost = Lockstep

  routeHandler =
    formHandler "Skills.Project.Use" (V.valid ()) $ \req owner ->
      withProject owner (useProject (Orb.reqRoute req)) $ \view -> do
        let
          route = Orb.reqRoute req
          project = DB.entityKey (viewProject view)
        changed <- turnOffForProject project (useSkill route) (useUse route == SkipSkill)
        case changed of
          Right () -> redirect (Common.projectSettingsLink project)
          Left problem -> projectRefused owner view problem
