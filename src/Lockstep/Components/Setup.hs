{- | Project setup, guided (five steps) and direct, and the project's
configuration editor: one form over one draft ('SetupDraft').

Guided setup shows one step and carries the other steps' fields as hidden
inputs, so going back, or switching to the direct editor, loses nothing. Every
button submits the whole draft with the action it names. Choices whose
capability does not exist yet are shown, marked unavailable, and cannot be
chosen.
-}
module Lockstep.Components.Setup
  ( SetupTarget (..)
  , setupPage
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Types qualified as HTML
import Brigid.Types qualified as B
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Components.Attributes (ariaLabel, classes, elementId, submitType, valueText)
import Lockstep.Components.Common
  ( Choice (..)
  , Option (..)
  , areaField
  , checkList
  , choiceList
  , hiddenField
  , selectField
  , summaryRow
  , textField
  )
import Lockstep.Components.Icon (Icon (..), icon)
import Lockstep.Data.ProjectConfiguration
  ( Delivery (..)
  , EnvironmentChoice (..)
  , ProjectKind (..)
  , ProviderChoice (..)
  , RepositoryChoice (..)
  , deliveryAvailable
  , deliveryLabel
  , deliveryToText
  , enumerate
  , environmentChoiceLabel
  , environmentChoiceToText
  , projectKindToText
  , providerChoiceAvailable
  , providerChoiceLabel
  , providerChoiceToText
  , repositoryChoiceToText
  , workSourceKindAvailable
  , workSourceKindHint
  , workSourceKindLabel
  , workSourceKindToText
  )
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Identity (ProjectId)
import Lockstep.Routes.Common qualified as Common
import Lockstep.Setup (SetupDraft (..), SetupMode (..), guidedSteps, setupModeText)

-- | Creating a project, or editing an existing project's configuration.
data SetupTarget
  = Creating
  | Editing ProjectId

{- | The setup page. The problem, if any, names the section it belongs to (0
Project, 1 Repository, 2 Work sources, 3 Engineer).
-}
setupPage :: SetupTarget -> SetupMode -> Int -> SetupDraft -> Maybe (Int, T.Text) -> [E.ChildHTML E.Division E.Main]
setupPage target requestedMode step draft problem =
  let
    mode =
      case target of
        Creating -> requestedMode
        Editing _ -> Direct
    guided = mode == Guided
    action =
      case target of
        Creating -> Common.setupLink
        Editing project -> Common.saveConfigurationLink project
  in
    [ E.div
        [classes "head setup-head"]
        [ E.div
            []
            [ E.div [classes "label"] [E.text (T.pack (if isEditing target then "Project settings" else "Project creation"))]
            , E.h1 [] [E.text (T.pack (if isEditing target then "Edit project configuration" else "Create a project"))]
            , E.p
                []
                [ E.text . T.pack $
                    if guided
                      then "We\8217ll guide you through the essentials. Change any choice before creating your project."
                      else "Configure the project directly. The same settings power guided setup."
                ]
            ]
        , E.div
            [classes "actions"]
            [ case target of
                Creating -> E.button [submitType, classes "outline", A.customAttribute (T.pack "form") (B.idToText formId), A.name F.actionField, valueText (T.pack "switch")] [E.text (T.pack (if guided then "Configure directly " else "Use guided setup ")), icon Arrow]
                Editing _ -> E.noElement
            , E.a [classes "outline", A.href (cancelLink target)] [E.text (T.pack "Cancel")]
            ]
        ]
    , E.form
        [A.id formId, A.customAttribute (T.pack "method") (T.pack "post"), A.action action]
        [ hiddenField F.modeField (setupModeText mode)
        , hiddenField F.stepField (T.pack (show step))
        , E.div
            [classes (if guided then "setup-layout guided" else "setup-layout direct")]
            ( if guided
                then
                  [ stepper step
                  , E.div [classes "setup-main"] [guidedPanel step draft problem]
                  , if step == 4 then E.noElement else aside draft
                  ]
                else
                  [ E.div [classes "setup-main"] [directPanel target draft problem]
                  , aside draft
                  ]
            )
        ]
    ]

formId :: B.Id
formId =
  elementId 's' "etup-form"

isEditing :: SetupTarget -> Bool
isEditing target =
  case target of
    Creating -> False
    Editing _ -> True

cancelLink :: SetupTarget -> B.RelativeURL B.Get
cancelLink target =
  case target of
    Creating -> Common.homeLink
    Editing project -> Common.projectSettingsLink project

-- | A submit button that tells the form what to do (@next@, @create@ …).
actionButton :: String -> String -> [E.ChildHTML E.Button E.Division] -> E.ChildHTML E.Division grandparent
actionButton kind value' =
  E.button [submitType, classes kind, A.name F.actionField, valueText (T.pack value')]

stepper :: Int -> E.ChildHTML E.Division E.Form
stepper current =
  E.nav
    [classes "panel setup-stepper", ariaLabel (T.pack "Setup steps")]
    ( L.zipWith
        ( \i (title, hint) ->
            E.button
              ( [ submitType
                , classes (if i == current then "setup-step active" else "setup-step")
                , A.name F.actionField
                , valueText (T.pack ("go-" <> show i))
                ]
                  <> [A.disabled | i > current]
              )
              [ E.span [classes "step-number"] [E.text (if i < current then T.pack "\10003" else T.pack (show (i + 1)))]
              , E.span [] [E.strong [] [E.text title], E.small [] [E.text hint]]
              ]
        )
        [0 :: Int ..]
        guidedSteps
    )

guidedPanel :: Int -> SetupDraft -> Maybe (Int, T.Text) -> E.ChildHTML E.Division E.Division
guidedPanel step draft problem =
  E.div
    [classes "panel setup-panel"]
    ( [E.div [classes "label setup-step-label"] [E.text (T.pack ("Step " <> show (step + 1) <> " of " <> show (L.length guidedSteps)))]]
        <> ( if step == 4
               then
                 [ E.h2 [] [E.text (T.pack "Ready to create your project?")]
                 , E.p [classes "setup-intro"] [E.text (T.pack "Check the configuration below. You can go back or use the direct editor to change anything.")]
                 , summary True draft
                 , remember (T.pack "Remember guided setup for next time") draft
                 ]
               else section False step draft
           )
        <> carried step draft
        <> [ problemText (fmap snd problem)
           , E.div
               [classes "setup-footer"]
               [ E.button ([submitType, classes "outline", A.name F.actionField, valueText (T.pack "back")] <> [A.disabled | step == 0]) [E.text (T.pack "Back")]
               , if step == 4
                   then actionButton "primary" "create" [E.text (T.pack "Create project "), icon Arrow]
                   else actionButton "primary" "next" [E.text (T.pack "Continue "), icon Arrow]
               ]
           ]
    )

directPanel :: SetupTarget -> SetupDraft -> Maybe (Int, T.Text) -> E.ChildHTML E.Division E.Division
directPanel target draft problem =
  E.div
    [classes "panel setup-panel"]
    ( fmap
        ( \i ->
            E.div
              [classes "setup-direct-section", A.id (elementId 'c' ("onfig-section-" <> show i))]
              ( [E.div [classes "label"] [E.text (maybe T.empty fst (L.lookup i (L.zip [0 ..] guidedSteps)))]]
                  <> section True i draft
                  <> [repositoryNote | isEditing target && i == 1]
                  <> [problemText (if fmap fst problem == Just i then fmap snd problem else Nothing)]
              )
        )
        [0 :: Int .. 3]
        <> [ case target of
               Creating -> remember (T.pack "Skip the wizard next time") draft
               Editing _ -> E.noElement
           , E.div
               [classes "setup-footer"]
               [ E.a [classes "outline", A.href (cancelLink target)] [E.text (T.pack "Cancel")]
               , actionButton "primary" "create" [E.text (T.pack (if isEditing target then "Save configuration " else "Create project ")), icon Arrow]
               ]
           ]
    )

-- | What changing the repository of an existing project does.
repositoryNote :: E.ChildHTML E.Division E.Division
repositoryNote =
  E.div
    [classes "setup-note"]
    [ E.text
        ( T.pack
            "Changing the folder, or whether Lockstep creates the repository or adopts an existing one, sets the repository up again there. Lockstep stops using the old folder; nothing in it is changed or removed."
        )
    ]

problemText :: Maybe T.Text -> E.ChildHTML E.Division grandparent
problemText problem =
  case problem of
    Nothing -> E.noElement
    Just p -> E.p [classes "setup-error", A.role HTML.RoleAlert] [E.text p]

remember :: T.Text -> SetupDraft -> E.ChildHTML E.Division grandparent
remember label draft =
  E.label
    [classes "setup-remember"]
    [ E.input ([A.type_ HTML.InputCheckbox, A.name F.rememberField, valueText (T.pack "on")] <> [A.checked | draftRemember draft])
    , E.text label
    ]

section :: Bool -> Int -> SetupDraft -> [E.ChildHTML E.Division E.Division]
section advanced step draft =
  case step of
    0 ->
      [ E.h2 [] [E.text (T.pack "What are you working on?")]
      , E.p [classes "setup-intro"] [E.text (T.pack "Start a new idea or bring in software that already exists.")]
      , choiceList
          F.kindField
          [ Choice (projectKindToText NewProject) (T.pack "Start something new") (T.pack "Create a new project and develop its requirements with your Engineer.") (draftKind draft == NewProject) True
          , Choice (projectKindToText ExistingProject) (T.pack "Continue an existing project") (T.pack "Bring in existing code and choose where your work comes from.") (draftKind draft == ExistingProject) True
          ]
      , E.div
          [classes "setup-fields"]
          [ textField F.nameField (T.pack "Project name") (draftName draft) (T.pack "You can rename it later.") (T.pack "e.g. My Garden") []
          , areaField F.descriptionField (T.pack "What should it do?") (draftDescription draft) (T.pack "Describe your idea, or what the existing project is for.") (T.pack "A short description of your project\8230") []
          ]
      ]
    1 ->
      [ E.h2 [] [E.text (T.pack "Where are your project files?")]
      , E.p [classes "setup-intro"] [E.text (T.pack "Lockstep keeps your project files in a Git repository. You don\8217t need to know Git to use it.")]
      , choiceList F.repositoryField (repositoryChoices draft)
      , E.div
          [classes "setup-fields"]
          [ textField F.cloneSourceField (T.pack "Remote repository address (for a remote repository)") (draftCloneSource draft) (T.pack "The repository's HTTPS address, public or private. It is cloned on this computer with your own Git sign-in (for example gh auth login) into a new folder; Lockstep keeps no credentials and never pushes.") (T.pack "https://github.com/owner/project.git") []
          , case draftRepository draft of
              LocalFolder -> textField F.locationField (T.pack "Existing folder") (draftLocation draft) (T.pack "The full path of a folder on this computer, on any drive. Lockstep is given access to this folder only.") (T.pack "/Users/me/projects/my-app") []
              _ -> textField F.locationField (T.pack "Project folder (optional)") (draftLocation draft) (T.pack "Leave blank to use the default projects directory, or enter a full path anywhere on this computer. It must be new or empty.") (T.pack "Default projects directory") []
          , if advanced
              then branchField draft
              else E.details [classes "setup-details"] [E.summary [] [E.text (T.pack "Advanced repository options")], E.div [] [branchField draft]]
          ]
      , E.div
          [classes "setup-note"]
          [ E.text . T.pack $
              case draftRepository draft of
                CreateFolder -> "Lockstep will establish version control for you, with a first commit. No remote publication is enabled."
                RemoteRepository -> "Lockstep clones the repository into a new, empty folder over HTTPS, with Git hooks and other transports switched off, and checks out its branch. Nothing is pushed."
                LocalFolder -> "Existing files, uncommitted changes and the current branch are kept as they are. Lockstep only inspects the folder. If it is not a Git repository yet, you review what it holds before Lockstep starts version control there."
          ]
      ]
    2 ->
      [ E.h2 [] [E.text (T.pack "Where should work come from?")]
      , E.p [classes "setup-intro"] [E.text (T.pack "Choose one or more sources. Their Work Units appear together on the project\8217s board.")]
      , checkList
          F.sourcesField
          (fmap (\k -> Choice (workSourceKindToText k) (workSourceKindLabel k) (workSourceKindHint k) (k `L.elem` draftSources draft) (workSourceKindAvailable k)) enumerate)
      , E.div [classes "setup-note"] [E.text (T.pack "Work sources do not authorize engineering or external writeback. They establish where work will be sourced.")]
      ]
    _ ->
      [ E.h2 [] [E.text (T.pack "Configure your Engineer")]
      , E.p [classes "setup-intro"] [E.text (T.pack "Use the recommended setup. Your Engineer will be responsible for this repository.")]
      , E.div
          [classes "setup-fields"]
          ( [ selectField F.providerField (T.pack "AI provider") (providerChoiceToText (draftProvider draft)) (fmap (\p -> Option (providerChoiceToText p) (providerChoiceLabel p) True) (L.filter providerChoiceAvailable (enumerate :: [ProviderChoice]))) (T.pack "Each activity uses the installation's account (Settings, Model configuration). Once the project exists, its Settings can choose another account, Claude Code or Codex, for any activity.") []
            , selectField F.environmentField (T.pack "Development environment") (environmentChoiceToText (draftEnvironment draft)) (fmap (\e -> Option (environmentChoiceToText e) (environmentChoiceLabel e) True) (enumerate :: [EnvironmentChoice])) (T.pack "Routine preparation happens within delegated authority.") []
            ]
              <> [ areaField F.constraintsField (T.pack "Technical requirements (optional)") (draftConstraints draft) (T.pack "Languages, libraries, tooling or other constraints the Engineer must respect.") (T.pack "e.g. Flutter, Android first; reuse existing scripts") []
                 | advanced || draftEnvironment draft == CustomRequirements
                 ]
              <> [ E.div
                     [classes "setup-two"]
                     [ textField F.buildField (T.pack "Build command (optional)") (draftBuild draft) T.empty (T.pack "./scripts/build") []
                     , textField F.testField (T.pack "Test command (optional)") (draftTest draft) T.empty (T.pack "./scripts/test") []
                     ]
                 | advanced
                 ]
              <> [ E.div
                     [classes "setup-access"]
                     [ E.div [] [icon EngineerIcon, E.strong [] [E.text (T.pack "One Engineer")], E.small [] [E.text (T.pack "Dedicated to this repository")]]
                     , E.div [] [icon SettingsIcon, E.strong [] [E.text (T.pack "Personal workspace")], E.small [] [E.text (T.pack "You are the owner")]]
                     ]
                 , selectField F.deliveryField (T.pack "Delivery preference") (deliveryToText (draftDelivery draft)) (fmap (\d -> Option (deliveryToText d) (deliveryLabel d) (deliveryAvailable d)) (enumerate :: [Delivery])) (T.pack "No paid usage, remote publication or deployment is authorized by creating a project.") []
                 ]
          )
      ]

branchField :: SetupDraft -> E.ChildHTML E.Division grandparent
branchField draft =
  textField F.branchField (T.pack "Base branch (optional)") (draftBranch draft) (T.pack "Leave blank to use the repository\8217s current branch, or main for a new repository.") (T.pack "Default branch") []

repositoryChoices :: SetupDraft -> [Choice]
repositoryChoices draft =
  let
    choice c title hint =
      Choice (repositoryChoiceToText c) (T.pack title) (T.pack hint) (draftRepository draft == c) True
  in
    case draftKind draft of
      NewProject ->
        [ choice CreateFolder "Create a new project folder" "Use your default projects location, or choose your own."
        , choice RemoteRepository "Use a remote repository" "Clone an existing remote repository with your permission."
        ]
      ExistingProject ->
        [ choice LocalFolder "Use a folder on my computer" "Use an existing Git repository, or files not yet in Git, in any folder you choose."
        , choice RemoteRepository "Use a remote repository" "Bring in an existing repository from GitHub or another Git host."
        ]

-- | The fields of the guided steps not shown, as hidden inputs.
carried :: Int -> SetupDraft -> [E.ChildHTML E.Division E.Division]
carried step draft =
  let
    text name value = [hiddenField name value]
    keep shownIn fields = if step == shownIn then [] else fields
  in
    keep 0 (text F.kindField (projectKindToText (draftKind draft)) <> text F.nameField (draftName draft) <> text F.descriptionField (draftDescription draft))
      <> keep 1 (text F.repositoryField (repositoryChoiceToText (draftRepository draft)) <> text F.cloneSourceField (draftCloneSource draft) <> text F.locationField (draftLocation draft) <> text F.branchField (draftBranch draft))
      <> keep 2 (L.concatMap (text F.sourcesField . workSourceKindToText) (draftSources draft))
      <> keep
        3
        ( text F.providerField (providerChoiceToText (draftProvider draft))
            <> text F.environmentField (environmentChoiceToText (draftEnvironment draft))
            <> (if draftEnvironment draft == CustomRequirements then [] else text F.constraintsField (draftConstraints draft))
            <> text F.buildField (draftBuild draft)
            <> text F.testField (draftTest draft)
            <> text F.deliveryField (deliveryToText (draftDelivery draft))
        )

aside :: SetupDraft -> E.ChildHTML E.Division E.Form
aside draft =
  E.div
    [classes "setup-aside"]
    [ summary False draft
    , E.p [classes "notice"] [E.text (T.pack "Creating a project changes nothing until you confirm: Lockstep then prepares the repository you chose. No engineering starts.")]
    ]

summary :: Bool -> SetupDraft -> E.ChildHTML E.Division grandparent
summary full draft =
  E.div
    [classes "panel setup-summary"]
    ( [ E.div [classes "run-top"] [E.h2 [] [E.text (T.pack (if full then "Review your project" else "Project configuration"))], E.span [classes "pill"] [E.text (T.pack "Draft")]]
      , summaryRow (T.pack "Project") (orElse "Untitled project" (draftName draft))
      , summaryRow (T.pack "Type") (T.pack (if draftKind draft == NewProject then "New project" else "Existing project"))
      , summaryRow (T.pack "Repository") repositorySummary
      , summaryRow (T.pack "Work sources") (orElse "No source selected" (T.intercalate (T.pack ", ") (fmap workSourceKindLabel (draftSources draft))))
      , summaryRow (T.pack "Engineer") (providerChoiceLabel (draftProvider draft))
      , summaryRow (T.pack "Environment") (environmentChoiceLabel (draftEnvironment draft))
      ]
        <> ( if full
               then
                 [ summaryRow (T.pack "Base branch") (orElse "Default" (draftBranch draft))
                 , summaryRow (T.pack "Delivery") (deliveryLabel (draftDelivery draft))
                 ]
                   <> optionalRow "Description" (draftDescription draft)
                   <> optionalRow "Technical requirements" (draftConstraints draft)
                   <> optionalRow "Build command" (draftBuild draft)
                   <> optionalRow "Test command" (draftTest draft)
               else []
           )
        <> [E.div [classes "setup-note"] [E.text (T.pack "Creating a project does not start development.")]]
    )
 where
  orElse fallback value = if T.null (T.strip value) then T.pack fallback else value
  optionalRow label value = [summaryRow (T.pack label) value | not (T.null (T.strip value))]
  repositorySummary =
    case draftRepository draft of
      CreateFolder -> orElse "New local repository \183 default projects directory" (draftLocation draft)
      LocalFolder -> orElse "Folder needed" (draftLocation draft)
      RemoteRepository -> orElse "Remote repository address needed" (draftCloneSource draft) <> T.pack " \183 cloned into " <> orElse "the default projects directory" (draftLocation draft)
