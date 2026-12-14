{- | A project's configuration: the one model behind guided setup, the direct
editor and project settings. Choices whose capability does not exist yet are
part of the vocabulary (so the interface can show them, unavailable) but are
refused by 'configurationProblem'.
-}
module Lockstep.Data.ProjectConfiguration
  ( ProjectConfiguration (..)
  , defaultConfiguration
  , configurationField
  , configurationSchema
  , configurationProblem
  , ProjectKind (..)
  , projectKindToText
  , RepositoryChoice (..)
  , repositoryChoiceToText
  , WorkSourceKind (..)
  , workSourceKindToText
  , workSourceKindLabel
  , workSourceKindHint
  , workSourceKindAvailable
  , ProviderChoice (..)
  , providerChoiceToText
  , providerChoiceLabel
  , providerChoiceAvailable
  , EnvironmentChoice (..)
  , environmentChoiceToText
  , environmentChoiceLabel
  , Delivery (..)
  , deliveryToText
  , deliveryLabel
  , deliveryAvailable
  , enumerate
  ) where

import Data.List qualified as L
import Data.Maybe (isNothing)
import Data.Text qualified as T
import Fleece.Core ((#+))
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.BranchName (BranchName, branchNameSchema)
import Lockstep.Data.CloneSource (CloneSource, cloneSourceSchema)
import Lockstep.Data.Fleece (fleeceField)

data ProjectConfiguration
  = ProjectConfiguration
  { configKind :: ProjectKind
  , configRepository :: RepositoryChoice
  , configBaseBranch :: Maybe BranchName
  , configSources :: [WorkSourceKind]
  , configProvider :: ProviderChoice
  , configEnvironment :: EnvironmentChoice
  , configConstraints :: T.Text
  , configBuildCommand :: T.Text
  , configTestCommand :: T.Text
  , configDelivery :: Delivery
  , configCloneSource :: Maybe CloneSource
  -- ^ a remote repository's: the address it is cloned from
  }
  deriving (Eq)

defaultConfiguration :: ProjectKind -> ProjectConfiguration
defaultConfiguration kind =
  ProjectConfiguration
    { configKind = kind
    , configRepository =
        case kind of
          NewProject -> CreateFolder
          ExistingProject -> LocalFolder
    , configBaseBranch = Nothing
    , configSources = [DirectRequests]
    , configProvider = InstallationDefault
    , configEnvironment = EngineerPrepares
    , configConstraints = T.empty
    , configBuildCommand = T.empty
    , configTestCommand = T.empty
    , configDelivery = KeepLocal
    , configCloneSource = Nothing
    }

configurationSchema :: FC.Fleece t => FC.Schema t ProjectConfiguration
configurationSchema =
  FC.object $
    FC.constructor ProjectConfiguration
      #+ FC.required "kind" configKind (FC.boundedEnum projectKindToText)
      #+ FC.required "repository" configRepository (FC.boundedEnum repositoryChoiceToText)
      #+ FC.optional "base_branch" configBaseBranch branchNameSchema
      #+ FC.required "sources" configSources (FC.list (FC.boundedEnum workSourceKindToText))
      #+ FC.required "provider" configProvider (FC.boundedEnum providerChoiceToText)
      #+ FC.required "environment" configEnvironment (FC.boundedEnum environmentChoiceToText)
      #+ FC.required "constraints" configConstraints FC.text
      #+ FC.required "build_command" configBuildCommand FC.text
      #+ FC.required "test_command" configTestCommand FC.text
      #+ FC.required "delivery" configDelivery (FC.boundedEnum deliveryToText)
      #+ FC.optional "clone_from" configCloneSource cloneSourceSchema

configurationField :: O.FieldDefinition O.NotNull ProjectConfiguration
configurationField =
  fleeceField configurationSchema "configuration"

{- | The first reason the configuration cannot be used now, with the section
(0 Project, 1 Repository, 2 Work sources, 3 Engineer) it belongs to.
-}
configurationProblem :: ProjectConfiguration -> Maybe (Int, T.Text)
configurationProblem config
  | configKind config == NewProject && configRepository config == LocalFolder =
      Just (1, T.pack "A new project starts in a new project folder, or a clone of a remote repository.")
  | configKind config == ExistingProject && configRepository config == CreateFolder =
      Just (1, T.pack "An existing project uses a folder that already exists, or a clone of a remote repository.")
  | configRepository config == RemoteRepository && isNothing (configCloneSource config) =
      Just (1, T.pack "Enter the remote repository's HTTPS address.")
  | L.null (configSources config) =
      Just (2, T.pack "Choose at least one work source.")
  | not (L.all workSourceKindAvailable (configSources config)) =
      Just (2, T.pack "Only an implementation plan and direct requests are available as work sources today.")
  | not (providerChoiceAvailable (configProvider config)) =
      Just (3, T.pack "Provider accounts are not connected yet; use the installation default.")
  | not (deliveryAvailable (configDelivery config)) =
      Just (3, T.pack "External review preparation is not available yet; keep work local.")
  | otherwise = Nothing

enumerate :: (Bounded a, Enum a) => [a]
enumerate =
  [minBound .. maxBound]

data ProjectKind
  = NewProject
  | ExistingProject
  deriving (Bounded, Enum, Eq)

projectKindToText :: ProjectKind -> T.Text
projectKindToText kind =
  T.pack $
    case kind of
      NewProject -> "new"
      ExistingProject -> "existing"

data RepositoryChoice
  = CreateFolder
  | LocalFolder
  | RemoteRepository
  deriving (Bounded, Enum, Eq)

repositoryChoiceToText :: RepositoryChoice -> T.Text
repositoryChoiceToText choice =
  T.pack $
    case choice of
      CreateFolder -> "create"
      LocalFolder -> "local"
      RemoteRepository -> "remote"

data WorkSourceKind
  = ImplementationPlan
  | DirectRequests
  | GitHubIssues
  | JiraProject
  | ShortcutWorkflow
  deriving (Bounded, Enum, Eq)

workSourceKindToText :: WorkSourceKind -> T.Text
workSourceKindToText kind =
  T.pack $
    case kind of
      ImplementationPlan -> "plan"
      DirectRequests -> "direct"
      GitHubIssues -> "github"
      JiraProject -> "jira"
      ShortcutWorkflow -> "shortcut"

workSourceKindLabel :: WorkSourceKind -> T.Text
workSourceKindLabel kind =
  T.pack $
    case kind of
      ImplementationPlan -> "Implementation plan"
      DirectRequests -> "Direct requests"
      GitHubIssues -> "GitHub Issues"
      JiraProject -> "Jira"
      ShortcutWorkflow -> "Shortcut"

workSourceKindHint :: WorkSourceKind -> T.Text
workSourceKindHint kind =
  T.pack $
    case kind of
      ImplementationPlan -> "Work derived from a phase-ordered plan."
      DirectRequests -> "Work you add to the board or discuss with your Engineer."
      GitHubIssues -> "Work from an existing repository's issues."
      JiraProject -> "Work from a Jira project or board."
      ShortcutWorkflow -> "Work from a Shortcut team or workflow."

workSourceKindAvailable :: WorkSourceKind -> Bool
workSourceKindAvailable =
  (`L.elem` [ImplementationPlan, DirectRequests])

data ProviderChoice
  = InstallationDefault
  | ClaudeCode
  | Codex
  deriving (Bounded, Enum, Eq)

providerChoiceToText :: ProviderChoice -> T.Text
providerChoiceToText choice =
  T.pack $
    case choice of
      InstallationDefault -> "default"
      ClaudeCode -> "claude"
      Codex -> "codex"

providerChoiceLabel :: ProviderChoice -> T.Text
providerChoiceLabel choice =
  T.pack $
    case choice of
      InstallationDefault -> "Use installation default"
      ClaudeCode -> "Claude Code"
      Codex -> "Codex"

providerChoiceAvailable :: ProviderChoice -> Bool
providerChoiceAvailable =
  (== InstallationDefault)

data EnvironmentChoice
  = EngineerPrepares
  | ExistingTooling
  | CustomRequirements
  deriving (Bounded, Enum, Eq)

environmentChoiceToText :: EnvironmentChoice -> T.Text
environmentChoiceToText choice =
  T.pack $
    case choice of
      EngineerPrepares -> "auto"
      ExistingTooling -> "existing"
      CustomRequirements -> "custom"

environmentChoiceLabel :: EnvironmentChoice -> T.Text
environmentChoiceLabel choice =
  T.pack $
    case choice of
      EngineerPrepares -> "Let my Engineer prepare it"
      ExistingTooling -> "Use existing project tooling"
      CustomRequirements -> "Specify setup requirements"

data Delivery
  = KeepLocal
  | ExternalReview
  deriving (Bounded, Enum, Eq)

deliveryToText :: Delivery -> T.Text
deliveryToText delivery =
  T.pack $
    case delivery of
      KeepLocal -> "local"
      ExternalReview -> "review"

deliveryLabel :: Delivery -> T.Text
deliveryLabel delivery =
  T.pack $
    case delivery of
      KeepLocal -> "Keep work local"
      ExternalReview -> "Prepare changes for external review"

deliveryAvailable :: Delivery -> Bool
deliveryAvailable =
  (== KeepLocal)
