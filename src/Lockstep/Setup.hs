{- | Project setup: the one draft behind guided setup and the direct editor.

The form always carries the whole draft (guided setup keeps the fields of the
other steps hidden), so switching between the two experiences, or going back,
loses nothing. Reading the form is lenient, so the page can always be shown
again with what was typed; 'stepProblem' and 'completeSetup' decide whether the
draft can be used.
-}
module Lockstep.Setup
  ( SetupMode (..)
  , setupModeText
  , SetupDraft (..)
  , emptyDraft
  , draftFromProject
  , SetupAction (..)
  , SetupSubmission (..)
  , setupSubmissionValidator
  , guidedSteps
  , stepProblem
  , firstProblem
  , ValidSetup (..)
  , completeSetup
  , draftConfiguration
  , folderName
  , branchProblem
  ) where

import Brigid.Types qualified as B
import Data.Bifunctor (bimap)
import Data.Char qualified as C
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified

import Lockstep.Data.BranchName (BranchName, branchNameFromText, branchNameToText)
import Lockstep.Data.CloneSource (cloneSourceFromText, cloneSourceToText)
import Lockstep.Data.HostPath (HostPath, authorizableDirectory, hostPathChild, hostPathFromText, hostPathToText)
import Lockstep.Data.Project (ProjectName, projectNameFromText)
import Lockstep.Data.ProjectConfiguration
  ( Delivery (..)
  , EnvironmentChoice (..)
  , ProjectConfiguration (..)
  , ProjectKind (..)
  , ProviderChoice (..)
  , RepositoryChoice (..)
  , WorkSourceKind (..)
  , configurationProblem
  , deliveryToText
  , environmentChoiceToText
  , projectKindToText
  , providerChoiceToText
  , repositoryChoiceToText
  , workSourceKindToText
  )
import Lockstep.Data.Repository (RepositoryOrigin (..))
import Lockstep.Fields qualified as F
import Lockstep.Validation qualified as V

data SetupMode
  = Guided
  | Direct
  deriving (Bounded, Enum, Eq)

setupModeText :: SetupMode -> T.Text
setupModeText mode =
  T.pack $
    case mode of
      Guided -> "guided"
      Direct -> "direct"

-- | Everything the person has entered, as entered.
data SetupDraft
  = SetupDraft
  { draftKind :: ProjectKind
  , draftName :: T.Text
  , draftDescription :: T.Text
  , draftRepository :: RepositoryChoice
  , draftLocation :: T.Text
  , draftBranch :: T.Text
  , draftCloneSource :: T.Text
  , draftSources :: [WorkSourceKind]
  , draftProvider :: ProviderChoice
  , draftEnvironment :: EnvironmentChoice
  , draftConstraints :: T.Text
  , draftBuild :: T.Text
  , draftTest :: T.Text
  , draftDelivery :: Delivery
  , draftRemember :: Bool
  }

emptyDraft :: SetupDraft
emptyDraft =
  SetupDraft
    { draftKind = NewProject
    , draftName = T.empty
    , draftDescription = T.empty
    , draftRepository = CreateFolder
    , draftLocation = T.empty
    , draftBranch = T.empty
    , draftCloneSource = T.empty
    , draftSources = [DirectRequests]
    , draftProvider = InstallationDefault
    , draftEnvironment = EngineerPrepares
    , draftConstraints = T.empty
    , draftBuild = T.empty
    , draftTest = T.empty
    , draftDelivery = KeepLocal
    , draftRemember = False
    }

-- | A project's saved configuration, for the configuration editor.
draftFromProject :: T.Text -> T.Text -> HostPath -> ProjectConfiguration -> SetupDraft
draftFromProject name description path config =
  SetupDraft
    { draftKind = configKind config
    , draftName = name
    , draftDescription = description
    , draftRepository = configRepository config
    , draftLocation = hostPathToText path
    , draftBranch = maybe T.empty branchNameToText (configBaseBranch config)
    , draftCloneSource = maybe T.empty cloneSourceToText (configCloneSource config)
    , draftSources = configSources config
    , draftProvider = configProvider config
    , draftEnvironment = configEnvironment config
    , draftConstraints = configConstraints config
    , draftBuild = configBuildCommand config
    , draftTest = configTestCommand config
    , draftDelivery = configDelivery config
    , draftRemember = False
    }

-- | What the person asked the form to do.
data SetupAction
  = NextStep
  | PreviousStep
  | GoToStep Int
  | SwitchMode
  | CreateProject
  deriving (Eq)

data SetupSubmission
  = SetupSubmission
  { submissionMode :: SetupMode
  , submissionStep :: Int
  , submissionAction :: SetupAction
  , submissionDraft :: SetupDraft
  }

-- | The five guided steps: their titles and hints.
guidedSteps :: [(T.Text, T.Text)]
guidedSteps =
  fmap
    (bimap T.pack T.pack)
    [ ("Project", "What you want to build")
    , ("Repository", "Where the work will live")
    , ("Work sources", "Where work comes from")
    , ("Engineer", "Defaults and permissions")
    , ("Review", "Confirm your configuration")
    ]

{- | Reads the whole form leniently: a missing field takes its default, so
the page can always be shown again. A choice that is not one of the
vocabulary's spellings is refused (only a hand-made request sends one).
-}
setupSubmissionValidator :: V.Validator Orb.Form SetupSubmission
setupSubmissionValidator =
  let
    action t =
      case T.unpack t of
        "next" -> Just NextStep
        "back" -> Just PreviousStep
        "switch" -> Just SwitchMode
        "create" -> Just CreateProject
        'g' : 'o' : '-' : rest | [d] <- rest, C.isDigit d -> Just (GoToStep (C.digitToInt d))
        _ -> Nothing
    draft =
      SetupDraft
        <$> enumOr F.kindField projectKindToText NewProject
        <*> V.optionalText F.nameField
        <*> V.optionalText F.descriptionField
        <*> enumOr F.repositoryField repositoryChoiceToText CreateFolder
        <*> V.optionalText F.locationField
        <*> V.optionalText F.branchField
        <*> V.optionalText F.cloneSourceField
        <*> V.withDefault [] (V.optional F.sourcesField (V.list (V.boundedEnum workSourceKindToText)))
        <*> enumOr F.providerField providerChoiceToText InstallationDefault
        <*> enumOr F.environmentField environmentChoiceToText EngineerPrepares
        <*> V.optionalText F.constraintsField
        <*> V.optionalText F.buildField
        <*> V.optionalText F.testField
        <*> enumOr F.deliveryField deliveryToText KeepLocal
        <*> V.checkbox F.rememberField
  in
    SetupSubmission
      <$> enumOr F.modeField setupModeText Guided
      <*> V.withDefault 0 (V.optional F.stepField (V.integral `V.chain` V.maybeValidator (\n -> if n <= 4 then Just n else Nothing) (T.pack "No such step.")))
      <*> V.withDefault NextStep (V.optional F.actionField (V.text `V.chain` V.maybeValidator action (T.pack "Unknown action.")))
      <*> fmap normalize draft
 where
  -- A new project is created in a new folder; an existing one is found in a folder.
  normalize d =
    case (draftKind d, draftRepository d) of
      (NewProject, LocalFolder) -> d {draftRepository = CreateFolder}
      (ExistingProject, CreateFolder) -> d {draftRepository = LocalFolder}
      _ -> d

-- | An optional choice; absent reads as the default.
enumOr :: (Bounded a, Enum a) => B.Name -> (a -> T.Text) -> a -> V.Validator Orb.Form a
enumOr field toText def =
  V.withDefault def (V.optional field (V.boundedEnum toText))

-- | The first problem of a section (0 Project, 1 Repository, 2 Work sources, 3 Engineer).
stepProblem :: Maybe T.Text -> Int -> SetupDraft -> Maybe T.Text
stepProblem home step draft =
  case step of
    0 -> either (Just . T.pack) (const Nothing) (projectNameFromText (draftName draft))
    1 -> repositoryProblem home draft
    _ ->
      case configurationProblem (draftConfiguration draft) of
        Just (section, problem) | section == step -> Just problem
        _ -> Nothing

-- | The first section with a problem, in order.
firstProblem :: Maybe T.Text -> SetupDraft -> Maybe (Int, T.Text)
firstProblem home draft =
  L.foldr (\step rest -> maybe rest (\p -> Just (step, p)) (stepProblem home step draft)) Nothing [0 .. 3]

repositoryProblem :: Maybe T.Text -> SetupDraft -> Maybe T.Text
repositoryProblem home draft =
  case configurationProblem (draftConfiguration draft) of
    Just (1, problem) -> Just problem
    _ ->
      case (draftRepository draft, T.null (T.strip (draftLocation draft))) of
        (RemoteRepository, _) | Left problem <- cloneSourceFromText (draftCloneSource draft) -> Just (T.pack problem)
        (LocalFolder, True) -> Just (T.pack "Enter the existing folder's full path.")
        (_, True) -> branchProblem (draftBranch draft)
        _ ->
          case hostPathFromText home (draftLocation draft) >>= authorizableDirectory home of
            Left problem -> Just (T.pack problem)
            Right _ -> branchProblem (draftBranch draft)

-- | A base branch is optional; when given it must be a 'BranchName'.
branchProblem :: T.Text -> Maybe T.Text
branchProblem raw =
  case draftBranchName raw of
    Left problem -> Just (T.pack problem)
    Right _ -> Nothing

-- | The branch the draft names, if any.
draftBranchName :: T.Text -> Either String (Maybe BranchName)
draftBranchName raw =
  if T.null (T.strip raw)
    then Right Nothing
    else Just <$> branchNameFromText raw

-- | The configuration the draft describes.
draftConfiguration :: SetupDraft -> ProjectConfiguration
draftConfiguration draft =
  ProjectConfiguration
    { configKind = draftKind draft
    , configRepository = draftRepository draft
    , -- A branch with a problem is reported by 'repositoryProblem' before the configuration is used.
      configBaseBranch =
        case draftBranchName (draftBranch draft) of
          Right branch -> branch
          Left _ -> Nothing
    , configSources = L.nub (draftSources draft)
    , configProvider = draftProvider draft
    , configEnvironment = draftEnvironment draft
    , configConstraints = T.strip (draftConstraints draft)
    , configBuildCommand = T.strip (draftBuild draft)
    , configTestCommand = T.strip (draftTest draft)
    , configDelivery = draftDelivery draft
    , -- Only a remote repository has one; a problem with it is reported by 'repositoryProblem'.
      configCloneSource =
        if draftRepository draft == RemoteRepository
          then either (const Nothing) Just (cloneSourceFromText (draftCloneSource draft))
          else Nothing
    }

-- | A draft that can become a project.
data ValidSetup
  = ValidSetup
  { validName :: ProjectName
  , validDescription :: T.Text
  , validConfiguration :: ProjectConfiguration
  , validFolder :: HostPath
  , validOrigin :: RepositoryOrigin
  }

{- | The project the draft describes, or the first section with a problem. A
new project without a chosen folder gets one named after it in the
workspace's default projects directory.
-}
completeSetup :: Maybe T.Text -> HostPath -> SetupDraft -> Either (Int, T.Text) ValidSetup
completeSetup home projectsDirectory draft =
  case firstProblem home draft of
    Just problem -> Left problem
    Nothing -> do
      name <- either (\p -> Left (0, T.pack p)) Right (projectNameFromText (draftName draft))
      folder <-
        if T.null (T.strip (draftLocation draft))
          then maybe (Left (1, T.pack "Choose a folder for the project.")) Right (hostPathChild projectsDirectory (folderName (draftName draft)))
          else either (\p -> Left (1, T.pack p)) Right (hostPathFromText home (draftLocation draft) >>= authorizableDirectory home)
      _ <- either (\p -> Left (1, T.pack p)) Right (authorizableDirectory home folder)
      Right
        ValidSetup
          { validName = name
          , validDescription = T.strip (draftDescription draft)
          , validConfiguration = draftConfiguration draft
          , validFolder = folder
          , -- A clone is made by Lockstep in a new folder, whichever kind of project it is.
            validOrigin =
              case (draftKind draft, draftRepository draft) of
                (_, RemoteRepository) -> CreatedByLockstep
                (NewProject, _) -> CreatedByLockstep
                (ExistingProject, _) -> AdoptedExisting
          }

-- | A folder name for a project: lowercase letters, digits and dashes.
folderName :: T.Text -> T.Text
folderName projectName =
  let
    simple c = if C.isAscii c && C.isAlphaNum c then C.toLower c else '-'
    collapsed = T.intercalate (T.pack "-") (L.filter (not . T.null) (T.splitOn (T.pack "-") (T.map simple projectName)))
  in
    if T.null collapsed then T.pack "project" else collapsed
