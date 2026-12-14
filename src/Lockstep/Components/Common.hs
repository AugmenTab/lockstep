-- | Pieces shared by the pages: the shell for the owner, statuses and form fields.
module Lockstep.Components.Common
  ( shellFor
  , ProjectState (..)
  , projectState
  , setupState
  , projectStateClass
  , projectStateText
  , statusBadge
  , pill
  , textField
  , hiddenField
  , areaField
  , Option (..)
  , selectField
  , Choice (..)
  , choiceList
  , checkList
  , postForm
  , summaryRow
  , panel
  , feedback
  , unavailablePanel
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Types qualified as HTML
import Brigid.Types qualified as B
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude

import Lockstep.Components.Attributes (classes, placeholderText, valueText)
import Lockstep.Components.Page (Active, NavProject (..), Shell (..))
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.Human qualified as Human
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.Workspace qualified as Workspace
import Lockstep.Database qualified as DB
import Lockstep.Kernel.Engineering (Stage (..), stageActive)
import Lockstep.Kernel.Schedule qualified as Schedule
import Lockstep.Projects (ProjectSummary (..), ProjectView (..))
import Lockstep.Runs (RunSummary (..))
import Lockstep.Session (Owner (..))

-- | The shell, with how many Inbox entries still need a response.
shellFor :: Owner -> [ProjectSummary] -> Int -> Active -> T.Text -> [T.Text] -> Shell
shellFor owner projects outstanding active title crumbs =
  Shell
    { shellTitle = title
    , shellActive = active
    , shellProjects = fmap navProject projects
    , shellWorkspaceName = Workspace.workspaceNameToText (Workspace.workspaceName (DB.entity (ownerWorkspace owner)))
    , shellInitial = Human.displayInitial (Human.humanDisplayName (DB.entity (ownerHuman owner)))
    , shellCrumbs = crumbs
    , shellInbox = outstanding
    , shellDock = Nothing
    }

navProject :: ProjectSummary -> NavProject
navProject summary =
  let
    project = DB.entity (summaryProject summary)
    state = summaryState summary
  in
    NavProject
      { navProjectId = DB.entityKey (summaryProject summary)
      , navProjectName = Project.projectNameToText (Project.projectName project)
      , navProjectInitial = Project.projectInitial (Project.projectName project)
      , navProjectState = projectStateClass state
      , navProjectStateText = projectStateText state
      }

{- | What a project is doing: being set up, its setup failed, or, once its
repository is ready, what its Engineer is doing.
-}
data ProjectState
  = SettingUp
  | SetupNeedsAttention
  | NotStarted
  | EngineerWorking
  | EngineerWaiting
  | EngineerPaused
  | EngineerIdle
  deriving (Eq)

projectState :: ProjectView -> ProjectState
projectState view =
  engineerOr
    (Repository.repositorySetup (DB.entity (viewRepository view)))
    (Engineer.engineerIntent (DB.entity (viewEngineer view)))
    (maybe [] (pure . E.runStage . DB.entity . summaryRun) (viewRun view))

-- | The project's state in navigation, as 'projectState' is on its pages.
summaryState :: ProjectSummary -> ProjectState
summaryState summary =
  engineerOr (summarySetup summary) (summaryIntent summary) (summaryStages summary)

-- | What the Engineer does (its person's intent, and where its runs are), once the repository is ready.
engineerOr :: Repository.SetupState -> Schedule.Intent -> [Stage] -> ProjectState
engineerOr setup intent stages =
  case setupState setup of
    NotStarted
      | L.any stageActive stages -> EngineerWorking
      | Attention `L.elem` stages -> EngineerWaiting
      | otherwise ->
          case intent of
            Schedule.Idle -> NotStarted
            Schedule.Running -> EngineerIdle
            Schedule.Paused -> EngineerPaused
    state -> state

setupState :: Repository.SetupState -> ProjectState
setupState setup =
  case setup of
    Repository.AwaitingAccess -> SettingUp
    Repository.SetupFailed _ -> SetupNeedsAttention
    Repository.NeedsVersionControl _ -> SetupNeedsAttention
    Repository.StartingVersionControl _ -> SettingUp
    Repository.SetupReady -> NotStarted

projectStateClass :: ProjectState -> T.Text
projectStateClass state =
  T.pack $
    case state of
      SettingUp -> "working"
      SetupNeedsAttention -> "attention"
      NotStarted -> "paused"
      EngineerWorking -> "working"
      EngineerWaiting -> "attention"
      EngineerPaused -> "paused"
      EngineerIdle -> "paused"

projectStateText :: ProjectState -> T.Text
projectStateText state =
  T.pack $
    case state of
      SettingUp -> "Setting up"
      SetupNeedsAttention -> "Setup needs attention"
      NotStarted -> "Not started"
      EngineerWorking -> "Engineer working"
      EngineerWaiting -> "Needs your attention"
      EngineerPaused -> "Paused"
      EngineerIdle -> "Waiting for work"

statusBadge :: ProjectState -> E.ChildHTML parent grandparent
statusBadge state =
  E.rawHTML $
    T.pack "<span class=\"status "
      <> projectStateClass state
      <> T.pack "\"><i class=\"dot "
      <> projectStateClass state
      <> T.pack "\"></i>"
      <> projectStateText state
      <> T.pack "</span>"

pill :: String -> T.Text -> E.ChildHTML parent grandparent
pill kind label =
  E.rawHTML $
    T.pack ("<span class=\"pill " <> kind <> "\">") <> escape label <> T.pack "</span>"

escape :: T.Text -> T.Text
escape =
  T.concatMap $ \c ->
    case c of
      '&' -> T.pack "&amp;"
      '<' -> T.pack "&lt;"
      '>' -> T.pack "&gt;"
      '"' -> T.pack "&quot;"
      '\'' -> T.pack "&#39;"
      _ -> T.singleton c

-- | A labelled one-line input with an optional hint.
textField :: B.Name -> T.Text -> T.Text -> T.Text -> T.Text -> [A.Attribute E.Input] -> E.ChildHTML E.Division grandparent
textField name label value hint placeholder extra =
  E.label
    [classes "setup-field"]
    [ E.span [] [E.text label]
    , E.input ([A.type_ HTML.InputText, A.name name, valueText value, placeholderText placeholder] <> extra)
    , hintText hint
    ]

hiddenField :: B.Name -> T.Text -> E.ChildHTML parent grandparent
hiddenField name value =
  E.rawHTML $
    T.pack "<input type=\"hidden\" name=\""
      <> escape (B.nameToText name)
      <> T.pack "\" value=\""
      <> escape value
      <> T.pack "\">"

areaField :: B.Name -> T.Text -> T.Text -> T.Text -> T.Text -> [A.Attribute E.TextArea] -> E.ChildHTML E.Division grandparent
areaField name label value hint placeholder extra =
  E.label
    [classes "setup-field"]
    [ E.span [] [E.text label]
    , E.textarea ([A.name name, A.rows 3, placeholderText placeholder] <> extra) value
    , hintText hint
    ]

-- | One choice of a select: value, label, whether it can be chosen now.
data Option
  = Option
  { optionValue :: T.Text
  , optionLabel :: T.Text
  , optionAvailable :: Bool
  }

selectField :: B.Name -> T.Text -> T.Text -> [Option] -> T.Text -> [A.Attribute E.Select] -> E.ChildHTML E.Division grandparent
selectField name label selected options hint extra =
  E.label
    [classes "setup-field"]
    [ E.span [] [E.text label]
    , E.select (A.name name : extra) (fmap (option selected) options)
    , hintText hint
    ]

option :: T.Text -> Option -> E.ChildHTML E.Select E.Label
option selected o =
  E.option
    ( [valueText (optionValue o), A.select (optionValue o == selected)]
        <> [A.disabled | not (optionAvailable o)]
    )
    [E.text (optionLabel o <> (if optionAvailable o then T.empty else T.pack " (not available yet)"))]

hintText :: T.Text -> E.ChildHTML E.Label grandparent
hintText hint =
  if T.null hint then E.noElement else E.small [] [E.text hint]

-- | A card-like radio or checkbox choice.
data Choice
  = Choice
  { choiceValue :: T.Text
  , choiceTitle :: T.Text
  , choiceHint :: T.Text
  , choiceSelected :: Bool
  , choiceAvailable :: Bool
  }

choiceList :: B.Name -> [Choice] -> E.ChildHTML E.Division grandparent
choiceList name choices =
  E.div [classes "setup-choices", A.role HTML.RoleRadioGroup] (fmap (choiceItem HTML.InputRadio name) choices)

checkList :: B.Name -> [Choice] -> E.ChildHTML E.Division grandparent
checkList name choices =
  E.div [classes "setup-sources"] (fmap (choiceItem HTML.InputCheckbox name) choices)

choiceItem :: HTML.InputType -> B.Name -> Choice -> E.ChildHTML E.Division E.Division
choiceItem kind name c =
  E.label
    [ classes
        ( "setup-choice"
            <> (if choiceSelected c then " selected" else "")
            <> (if choiceAvailable c then "" else " unavailable")
        )
    ]
    [ E.input
        ( [A.type_ kind, A.name name, valueText (choiceValue c)]
            <> [A.checked | choiceSelected c]
            <> [A.disabled | not (choiceAvailable c)]
        )
    , E.span
        []
        [ E.strong [] [E.text (choiceTitle c <> (if choiceAvailable c then T.empty else T.pack " · Not available yet"))]
        , E.small [] [E.text (choiceHint c)]
        ]
    ]

-- | A form of its own for one action, inline among others.
postForm :: B.RelativeURL B.Post -> [E.ChildHTML E.Form E.Division] -> E.ChildHTML E.Division grandparent
postForm link =
  E.form [classes "inline-form", A.customAttribute (T.pack "method") (T.pack "post"), A.action link]

summaryRow :: E.ValidChild E.Division parent grandparent => T.Text -> T.Text -> E.ChildHTML parent grandparent
summaryRow label value =
  E.div [classes "setup-summary-row"] [E.span [] [E.text label], E.strong [] [E.text value]]

panel :: E.ValidChild E.Section parent grandparent => [E.ChildHTML E.Section parent] -> E.ChildHTML parent grandparent
panel =
  E.section [classes "panel"]

-- | A status line; an error is shown in the warning colour.
feedback :: String -> Maybe (Bool, T.Text) -> E.ChildHTML parent grandparent
feedback kind message =
  case message of
    Nothing -> E.rawHTML (T.pack ("<div class=\"" <> kind <> "\" role=\"status\"></div>"))
    Just (isError, text) ->
      E.rawHTML $
        T.pack ("<div class=\"" <> kind <> (if isError then " error" else "") <> "\" role=\"" <> (if isError then "alert" else "status") <> "\">")
          <> escape text
          <> T.pack "</div>"

-- | A section that names a capability honestly as not available yet.
unavailablePanel :: T.Text -> T.Text -> E.ChildHTML parent grandparent
unavailablePanel title body =
  E.rawHTML $
    T.pack "<section class=\"panel\"><div class=\"run-top\"><h2>"
      <> escape title
      <> T.pack "</h2><span class=\"pill\">Not available yet</span></div><p class=\"settings-intro\">"
      <> escape body
      <> T.pack "</p></section>"
