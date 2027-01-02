{- | The page bodies of prototype 07 that this release makes real: Home, a
project (Overview with the Engineer's run, Work queue, Review & delivery,
Catch me up, Settings), installation Settings, Inbox, Engineers, and the pages that open or
end a session.

Nothing here invents activity: what an Engineer does is read from its runs,
and capabilities that do not exist yet are shown as unavailable.
-}
module Lockstep.Components.Pages
  ( homePage
  , ProjectTab (..)
  , projectPage
  , projectPageFrom
  , repositoryPanel
  , settingsPage
  , engineersPage
  , sessionOpeningPage
  , sessionEndedPage
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.Types qualified as B
import Data.List qualified as L
import Data.Maybe (fromMaybe, isJust)
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Bard (BardView, Covered, eventLimit)
import Lockstep.Capacity (AccountUse (..), EngineerState (..), Installation (..), ScheduleView (..))
import Lockstep.Components.Attributes (ariaLabel, classes, elementId, hx, submitType, valueText)
import Lockstep.Components.Bard (bardTab, briefingPage)
import Lockstep.Components.Board (ReturnTo (..), board)
import Lockstep.Components.Capacity (Inherited (..), accountSettings, decisionText, engineerActions, engineerConfiguration, engineerRow, pauseAllControl, resourceSettings)
import Lockstep.Components.Common
  ( Option (..)
  , ProjectState (..)
  , feedback
  , hiddenField
  , pill
  , projectState
  , projectStateText
  , selectField
  , setupState
  , statusBadge
  , summaryRow
  , textField
  )
import Lockstep.Components.Engineering (modelSettings, providerSettingsWithMessage, questionPanels, reviewTab, runPanel)
import Lockstep.Components.Icon (Icon (..), icon)
import Lockstep.Components.Inventory (inventoryReview)
import Lockstep.Components.Planning (planningTab)
import Lockstep.Components.Review (ReviewContext, filePage, groupPage)
import Lockstep.Components.Skills (installationSkills, projectSkills)
import Lockstep.Data.Bard (Briefing)
import Lockstep.Data.BranchName (branchNameToText)
import Lockstep.Data.CloneSource (cloneSourceToText)
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as Eng
import Lockstep.Data.HostPath (hostPathToText)
import Lockstep.Data.Human qualified as Human
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.ProjectConfiguration
  ( ProjectConfiguration (..)
  , ProjectKind (..)
  , deliveryLabel
  , environmentChoiceLabel
  , workSourceKindLabel
  )
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.Skill (Skill)
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Data.Workspace qualified as Workspace
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Identity (ProjectId, ProviderAccountId)
import Lockstep.Kernel.Queue (Column (..))
import Lockstep.Kernel.Schedule (Allocation (..), Intent (..), Limits (..))
import Lockstep.Planning (Documents)
import Lockstep.Projects (ProjectSummary (..), ProjectView (..))
import Lockstep.ProviderAccount (Account)
import Lockstep.Review (FileView, Result)
import Lockstep.Routes.Common (DocSection (..), SettingsSection (..), settingsSectionLabel)
import Lockstep.Routes.Common qualified as Common
import Lockstep.Runs (RunEvidence (..), RunSummary (..))
import Lockstep.Session (Owner (..))
import Lockstep.Static qualified as Static
import Lockstep.WorkQueue (Queue (..), nextEligible, unitsIn)

type Content = [E.ChildHTML E.Division E.Main]

projectName :: ProjectView -> T.Text
projectName =
  Project.projectNameToText . Project.projectName . DB.entity . viewProject

projectDescription :: ProjectView -> T.Text
projectDescription =
  Project.projectDescription . DB.entity . viewProject

projectKey :: ProjectView -> ProjectId
projectKey =
  DB.entityKey . viewProject

count :: [a] -> T.Text
count =
  T.pack . show . L.length

-- | The title of the next eligible Work Unit, from the full queue.
nextTitle :: Queue -> Maybe T.Text
nextTitle queue = do
  key <- nextEligible queue
  unit <- L.find ((== key) . DB.entityKey) (queueUnits queue)
  pure (WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity unit)))

pauseActions :: Maybe Installation -> E.ChildHTML E.Division E.Division -> E.ChildHTML E.Division E.Division
pauseActions found action =
  E.div
    []
    [ E.div [classes "actions"] [maybe E.noElement (pauseAllControl . installationSchedule) found, action]
    , E.p [classes "small"] [E.text (T.pack "Chat and plan requests can still use provider allowance while engineering is paused.")]
    ]

{- | Home: the projects in priority order, what needs the person, and (R5,
Catch me up across projects) how many changes each project recorded since
the person's last check-in there, at most 'eventLimit' counted.
-}
homePage :: Maybe Installation -> [(ProjectSummary, Queue)] -> [(ProjectId, Int)] -> Content
homePage found unordered changes =
  [ E.div
      [classes "head"]
      [ E.div [] [E.h1 [] [E.text (T.pack "Your projects")], E.p [] [E.text (T.pack "See what is being built and what needs your attention.")]]
      , pauseActions found (E.a [classes "primary", A.href Common.newProjectLink] [icon Plus, E.text (T.pack " New project")])
      ]
  , E.div
      [classes "stats"]
      [ stat "Engineers working" (known (number . viewWorking)) (Just (T.pack " / " <> known (number . limitEngineers . viewLimits))) projectCount
      , stat "Needs your attention" (number (L.length attention + L.length failedSetups + L.length signedOut)) Nothing (T.pack "Questions, and projects whose setup needs you")
      , stat "Memory reserved" (known (number . allocationMemoryMib . viewReserved)) (Just (T.pack " / " <> known (number . allocationMemoryMib . limitBudget . viewLimits) <> T.pack " MiB")) (T.pack "By working Engineers and the verifiers")
      , stat "Model invocations" (maybe unknown (number . L.sum . fmap (useRunning . snd) . installationAccounts) found) (fmap (\i -> T.pack " / " <> number (L.sum [S.accountConcurrency (DB.entity a) | (a, _) <- installationAccounts i, S.accountConnected (DB.entity a)])) found) (T.pack "Running on your connected accounts")
      ]
  , catchUp
  , if L.null attention && L.null signedOut
      then E.noElement
      else
        E.div
          [classes "panel subpage"]
          ( E.h2 [] [E.text (T.pack "Needs your attention")]
              : fmap signInRow signedOut
                <> fmap
                  ( \(project, unit) ->
                      E.div
                        [classes "listrow"]
                        [ E.div [] [E.strong [] [E.text (WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity unit)))], E.div [classes "small"] [E.text (Project.projectNameToText (Project.projectName (DB.entity (summaryProject project))))]]
                        , E.a [classes "outline", A.href (Common.projectLink (DB.entityKey (summaryProject project)))] [E.text (T.pack "Open project")]
                        ]
                  )
                  attention
          )
  , E.div [classes "section"] [E.h2 [] [E.text (T.pack "Projects")], E.span [] [E.text (projectCount <> T.pack ", by priority")]]
  , if L.null projects
      then
        E.div
          [classes "panel setup-no-work"]
          [ E.p [] [E.text (T.pack "You have no projects yet. Create one to choose its folder and set up its repository.")]
          , E.a [classes "primary", A.href Common.newProjectLink] [icon Plus, E.text (T.pack " Create your first project")]
          ]
      else E.div [classes "project-grid"] (fmap (\p -> projectCard (stateOf p) p) projects)
  ]
 where
  unknown = T.pack "\8211"
  projectCount = count projects <> T.pack (if L.length projects == 1 then " project" else " projects")
  known f = maybe unknown (f . installationSchedule) found
  states = maybe [] (viewEngineers . installationSchedule) found
  stateOf (summary, _) = engineerStateOf found (DB.entityKey (summaryProject summary))
  place (summary, _) = fromMaybe (L.length states) (L.findIndex ((== DB.entityKey (summaryProject summary)) . DB.entityKey . stateProject) states)
  projects = L.sortOn place unordered
  attention = [(summary, unit) | (summary, queue) <- projects, unit <- unitsIn NeedsAttention queue]
  signedOut = [DB.entity a | (a, _) <- maybe [] installationAccounts found, isJust (S.accountSignInNeeded (DB.entity a))]
  signInRow account =
    E.div
      [classes "listrow"]
      [ E.div [] [E.strong [] [E.text (T.pack "Sign in again")], E.div [classes "small"] [E.text (S.accountLabel account <> T.pack ": its sign-in has expired, so every Engineer waits.")]]
      , E.a [classes "outline", A.href (Common.settingsSectionLink Providers)] [E.text (T.pack "Open AI providers")]
      ]
  failedSetups = L.filter ((== SetupNeedsAttention) . setupState . summarySetup . fst) projects
  catchUp =
    case [(summary, n) | (summary, _) <- projects, Just n <- [L.lookup (DB.entityKey (summaryProject summary)) changes], n > 0] of
      [] -> E.noElement
      waiting ->
        E.div
          [classes "panel subpage"]
          ( E.h2 [] [E.text (T.pack "Catch me up")]
              : E.p [classes "small"] [E.text (T.pack "Changes recorded since your last check-in, project by project: each project's catch-up covers only its own records. Nothing here starts a model call.")]
              : E.p [] [E.a [classes "outline", A.href Common.allBardLink] [E.text (T.pack "Catch me up on everything")], E.text (T.pack " One briefing across all your projects; each project's check-in stays its own.")]
              : fmap catchUpRow waiting
          )
  catchUpRow (summary, n) =
    E.div
      [classes "listrow"]
      [ E.div
          []
          [ E.strong [] [E.text (Project.projectNameToText (Project.projectName (DB.entity (summaryProject summary))))]
          , E.div [classes "small"] [E.text ((if n >= eventLimit then T.pack "At least " else T.empty) <> number n <> T.pack (if n == 1 then " change" else " changes") <> T.pack " since your last check-in")]
          ]
      , E.a [classes "outline", A.href (Common.bardLink (DB.entityKey (summaryProject summary)))] [E.text (T.pack "Catch me up")]
      ]

number :: Integral a => a -> T.Text
number =
  T.pack . show . toInteger

-- | The project's Engineer as the scheduler sees it.
engineerStateOf :: Maybe Installation -> ProjectId -> Maybe EngineerState
engineerStateOf found project =
  found >>= L.find ((== project) . DB.entityKey . stateProject) . viewEngineers . installationSchedule

stat :: String -> T.Text -> Maybe T.Text -> T.Text -> E.ChildHTML E.Division E.Division
stat label value suffix sub =
  E.div
    [classes "stat"]
    [ E.div [classes "label"] [E.text (T.pack label)]
    , E.div [classes "value"] [E.text value, maybe E.noElement (\s -> E.span [classes "small"] [E.text s]) suffix]
    , E.div [classes "sub"] [E.text sub]
    ]

projectCard :: Maybe EngineerState -> (ProjectSummary, Queue) -> E.ChildHTML E.Division E.Division
projectCard state (summary, queue) =
  let
    project = DB.entity (summaryProject summary)
    units = queueUnits queue
    done = unitsIn Done queue
    -- What its Engineer is doing, once its repository is ready.
    engineer =
      case summarySetup summary of
        Repository.SetupReady -> state
        _ -> Nothing
    engineerLine = fmap decisionText engineer
    cardState =
      case engineer of
        Just s
          | not (L.null (unitsIn NeedsAttention queue)) -> EngineerWaiting
          | stateWriting s -> EngineerWorking
          | otherwise ->
              case Engineer.engineerIntent (DB.entity (stateEngineer s)) of
                Idle -> NotStarted
                Running -> EngineerIdle
                Paused -> EngineerPaused
        Nothing -> setupState (summarySetup summary)
  in
    E.a
      [classes "project-card", A.href (Common.projectLink (DB.entityKey (summaryProject summary)))]
      [ E.div
          [classes "cardhead"]
          [ E.span [classes "proj-symbol"] [E.text (Project.projectInitial (Project.projectName project))]
          , E.h2 [] [E.text (Project.projectNameToText (Project.projectName project))]
          , statusBadge cardState
          ]
      , E.div
          [classes "cardbody"]
          [ E.div [classes "small"] [E.text (Project.projectDescription project)]
          , E.strong [] [E.text (fromMaybe (T.pack "No eligible work") (nextTitle queue))]
          , E.span [classes "small"] [E.text (fromMaybe (repositoryLine (summarySetup summary)) engineerLine)]
          ]
      , E.div
          [classes "progress"]
          [ E.progress [A.customAttribute (T.pack "value") (count done), A.customAttribute (T.pack "max") (T.pack (show (max 1 (L.length units))))] []
          , E.span [classes "small"] [E.text (count done <> T.pack " of " <> count units <> T.pack " done")]
          ]
      ]

repositoryLine :: Repository.SetupState -> T.Text
repositoryLine setup =
  case setup of
    Repository.AwaitingAccess -> T.pack "Preparing the repository\8230"
    Repository.SetupFailed _ -> T.pack "Repository setup needs attention"
    Repository.NeedsVersionControl _ -> T.pack "Review the folder to start version control"
    Repository.StartingVersionControl _ -> T.pack "Starting version control\8230"
    Repository.SetupReady -> T.pack "Repository ready"

-- | The project's tabs; Review & delivery with its runs and the evidence shown.
data ProjectTab
  = OverviewTab (Maybe Installation)
  | QueueTab (Maybe Installation)
  | -- | the documents, the section shown, and a one-time key for asking the Engineer for a plan
    DocumentsTab Documents DocSection T.Text [T.Text]
  | ReviewTab [RunSummary] (Maybe RunEvidence) ReviewContext
  | -- | one changed file of a result
    FileTab Result FileView
  | -- | the results waiting for a person, together
    GroupTab [(DB.Entity WorkUnit.WorkUnit, DB.Entity Eng.Run)]
  | -- | the Bard, for the person: what was recorded since they caught up, and their briefings
    BardTab BardView
  | -- | one of their briefings
    BriefingTab BardView [Covered] (DB.Entity Briefing)
  | SettingsTab Inherited

projectPage :: ProjectView -> ProjectTab -> Maybe (Bool, T.Text) -> Content
projectPage view tab =
  let
    project = projectKey view
    origin = case tab of
      QueueTab _ -> Common.projectQueueLink project
      DocumentsTab _ section _ _ -> Common.documentsLink project section
      ReviewTab _ chosen _ -> maybe (Common.projectReviewLink project) (Common.runLink project . DB.entityKey . summaryRun . evidenceSummary) chosen
      FileTab {} -> Common.projectReviewLink project
      GroupTab _ -> Common.projectReviewLink project
      BardTab _ -> Common.bardLink project
      BriefingTab {} -> Common.bardLink project
      SettingsTab _ -> Common.projectSettingsLink project
      OverviewTab _ -> Common.projectLink project
  in
    projectPageFrom origin Nothing view tab

projectPageFrom :: B.RelativeURL B.Get -> Maybe T.Text -> ProjectView -> ProjectTab -> Maybe (Bool, T.Text) -> Content
projectPageFrom origin problem view tab message =
  [ E.div
      [classes "head"]
      [ E.div
          []
          [ E.div [classes "label"] [E.text (T.pack "Project")]
          , E.h1 [] [E.text (projectName view)]
          , E.p [] [E.text (projectDescription view)]
          ]
      , E.div
          [classes "actions"]
          ( engineerActions (projectKey view) (DB.entity (viewEngineer view)) (viewInvocationOpen view) (maybe [] (pure . summaryRun) (viewRun view)) origin problem
              <> [ E.div [A.id (elementId 'p' "roject-status")] [statusBadge (projectState view)]
                 , E.a [classes "outline", A.href (Common.projectTalkLink (projectKey view))] [icon Chat, E.text (T.pack " Talk to Engineer")]
                 ]
          )
      ]
  , E.nav
      [classes "tabs", ariaLabel (T.pack "Project navigation")]
      [ tabLink isOverview (Common.projectLink (projectKey view)) "Overview"
      , tabLink isQueue (Common.projectQueueLink (projectKey view)) "Work queue"
      , tabLink isDocuments (Common.documentsLink (projectKey view) RequirementsSection) "Requirements & plan"
      , tabLink isReview (Common.projectReviewLink (projectKey view)) "Review & delivery"
      , tabLink isBard (Common.bardLink (projectKey view)) "Catch me up"
      , tabLink isSettings (Common.projectSettingsLink (projectKey view)) "Settings"
      ]
  ]
    <> case tab of
      OverviewTab found -> overview (engineerStateOf found (projectKey view)) view message
      QueueTab found ->
        [E.div [classes "section first-section"] [E.h2 [] [E.text (T.pack "All work")], E.span [A.id (elementId 'q' "ueue-total")] [E.text (count (queueUnits (viewQueue view)) <> T.pack " work units")]]]
          <> board ReturnQueue (engineerStateOf found (projectKey view)) (projectKey view) (viewQueue view) message
      DocumentsTab docs section submission implications -> planningTab view docs section submission implications message
      ReviewTab runs chosen context -> feedback "feedback" message : reviewTab view runs chosen context
      FileTab result file -> filePage (projectKey view) result file message
      GroupTab waiting -> groupPage (projectKey view) waiting message
      BardTab bard -> feedback "feedback" message : bardTab (projectKey view) bard
      BriefingTab bard covers briefing -> feedback "feedback" message : briefingPage (projectKey view) bard covers briefing
      SettingsTab inherited -> projectSettings inherited view message
 where
  isOverview = case tab of OverviewTab _ -> True; _ -> False
  isQueue = case tab of QueueTab _ -> True; _ -> False
  isDocuments = case tab of DocumentsTab {} -> True; _ -> False
  isReview = case tab of ReviewTab {} -> True; FileTab _ _ -> True; GroupTab _ -> True; _ -> False
  isBard = case tab of BardTab _ -> True; BriefingTab {} -> True; _ -> False
  isSettings = case tab of SettingsTab _ -> True; _ -> False

tabLink :: Bool -> B.RelativeURL B.Get -> String -> E.ChildHTML E.Nav E.Division
tabLink current link label =
  E.a
    ([A.href link] <> (if current then [classes "active", A.customAttribute (T.pack "aria-current") (T.pack "page")] else []))
    [E.text (T.pack label)]

overview :: Maybe EngineerState -> ProjectView -> Maybe (Bool, T.Text) -> Content
overview state view message =
  [ E.div [classes "questions", A.id (elementId 'q' "uestions")] (questionPanels state view)
  , E.div
      [classes "dash"]
      [ runPanel state view
      , repositoryPanel view
      ]
  , E.div
      [classes "section"]
      [ E.h2 [] [E.text (T.pack "Work queue")]
      , E.a [classes "small", A.href (Common.projectQueueLink (projectKey view))] [E.text (T.pack "Open full board "), icon Arrow]
      ]
  ]
    <> board ReturnOverview state (projectKey view) (viewQueue view) message

{- | The repository's setup state. While Lockstep waits for access, the panel
asks the server again every two seconds and replaces itself.
-}
repositoryPanel :: ProjectView -> E.ChildHTML E.Division grandparent
repositoryPanel view =
  let
    repository = DB.entity (viewRepository view)
    path = hostPathToText (Repository.repositoryPath repository)
    -- The repository's own state; the Engineer's is at the top of the page.
    badge =
      case Repository.repositorySetup repository of
        Repository.SetupReady -> pill "done" (T.pack "Ready")
        setup -> statusBadge (setupState setup)
    origin =
      case Repository.repositoryOrigin repository of
        Repository.CreatedByLockstep ->
          case configCloneSource (Project.projectConfiguration (DB.entity (viewProject view))) of
            Just source -> T.pack "Cloned by Lockstep from " <> cloneSourceToText source
            Nothing -> T.pack "Created by Lockstep"
        Repository.AdoptedExisting -> T.pack "Existing folder, adopted as it was"
    common =
      [ E.div [classes "run-top"] [E.span [classes "label"] [E.text (T.pack "Repository")], badge]
      , summaryRow (T.pack "Folder") path
      , summaryRow (T.pack "Origin") origin
      ]
  in
    case Repository.repositorySetup repository of
      Repository.NeedsVersionControl inventory ->
        E.section
          [classes "panel repo-state", A.id (elementId 'r' "epository-status")]
          (common <> inventoryReview (projectKey view) (generation (Repository.repositoryAwaits repository)) inventory)
      Repository.StartingVersionControl _ ->
        E.section
          [ classes "panel repo-state"
          , A.id (elementId 'r' "epository-status")
          , hx "get" (Common.linkText (Common.projectLink (projectKey view)))
          , hx "trigger" (T.pack "every 2s")
          , hx "select" (T.pack "#repository-status")
          , hx "swap" (T.pack "outerHTML")
          ]
          ( common
              <> [ E.progress [ariaLabel (T.pack "Starting version control")] []
                 , E.p [classes "small"] [E.text (T.pack "Lockstep is being given write access to this folder and is starting version control with the files you reviewed. This page updates by itself.")]
                 ]
          )
      Repository.AwaitingAccess ->
        E.section
          [ classes "panel repo-state"
          , A.id (elementId 'r' "epository-status")
          , hx "get" (Common.linkText (Common.projectLink (projectKey view)))
          , hx "trigger" (T.pack "every 2s")
          , hx "select" (T.pack "#repository-status")
          , hx "swap" (T.pack "outerHTML")
          ]
          ( common
              <> [ E.progress [ariaLabel (T.pack "Preparing the repository")] []
                 , E.p [classes "small"] [E.text (T.pack "Lockstep is being given access to this folder and is preparing the repository. This page updates by itself.")]
                 ]
          )
      Repository.SetupFailed reason ->
        E.section
          [classes "panel repo-state", A.id (elementId 'r' "epository-status")]
          ( common
              <> [ E.p [classes "setup-error", A.customAttribute (T.pack "role") (T.pack "alert")] [E.text reason]
                 , E.div
                     [classes "actions"]
                     [ E.form
                         [classes "inline-form", A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.repositoryRetryLink (projectKey view))]
                         [E.button [submitType, classes "primary"] [E.text (T.pack "Try again")]]
                     , E.a [classes "outline", A.href (Common.projectConfigurationLink (projectKey view))] [E.text (T.pack "Edit configuration")]
                     ]
                 , E.p [classes "small"] [E.text (T.pack "Fix the problem described above, then try again. Run ./lockstep diagnose for details.")]
                 ]
          )
      Repository.SetupReady ->
        E.section
          [classes "panel repo-state", A.id (elementId 'r' "epository-status")]
          ( common
              <> case Repository.repositoryInspection repository of
                Nothing -> []
                Just inspection ->
                  [ summaryRow (T.pack "Branch") (fromMaybe (T.pack "No branch checked out") (Repository.inspectionBranch inspection))
                  , summaryRow (T.pack "Latest commit") (maybe (T.pack "No commits yet") (T.take 12) (Repository.inspectionHead inspection))
                  , summaryRow (T.pack "Uncommitted changes") (T.pack (if Repository.inspectionDirty inspection then "Yes, kept as they are" else "None"))
                  ]
          )

generation :: Repository.MountGeneration -> Int64
generation (Repository.MountGeneration n) =
  n

projectSettings :: Inherited -> ProjectView -> Maybe (Bool, T.Text) -> Content
projectSettings inherited view message =
  let
    config = Project.projectConfiguration (DB.entity (viewProject view))
  in
    [ E.div
        [classes "subpage"]
        ( [ E.div
              [classes "run-top"]
              [ E.h2 [] [E.text (T.pack "Project configuration")]
              , E.a [classes "outline", A.href (Common.projectConfigurationLink (projectKey view))] [E.text (T.pack "Edit configuration "), icon Arrow]
              ]
          , feedback "feedback" message
          , E.div
              [classes "panel"]
              [ summaryRow (T.pack "Name") (projectName view)
              , summaryRow (T.pack "Project type") (T.pack (if configKind config == NewProject then "New project" else "Existing project"))
              , summaryRow (T.pack "Repository") (hostPathToText (Repository.repositoryPath (DB.entity (viewRepository view))))
              , summaryRow (T.pack "Base branch") (maybe (T.pack "Default") branchNameToText (configBaseBranch config))
              , summaryRow (T.pack "Work sources") (T.intercalate (T.pack ", ") (fmap workSourceKindLabel (configSources config)))
              , summaryRow (T.pack "Environment") (environmentChoiceLabel (configEnvironment config))
              , summaryRow (T.pack "Delivery") (deliveryLabel (configDelivery config))
              ]
          ]
            <> repositoryAccess view
            <> [ E.div [classes "section"] [E.h2 [] [E.text (T.pack "Engineer")]]
               , E.div
                   [classes "panel"]
                   [ summaryRow (T.pack "Engineer") (projectName view <> T.pack " Engineer")
                   , summaryRow (T.pack "Responsible for") (T.pack "This project's repository only")
                   , summaryRow (T.pack "State") (projectStateText (projectState view))
                   ]
               , engineerConfiguration inherited (projectKey view) (DB.entity (viewEngineer view))
               ]
            <> projectSkills (projectKey view) (inheritedSkills inherited) (inheritedSkillsOff inherited)
        )
    ]

{- | For an adopted repository: whether Lockstep may write its own branch
there, and the control to allow it or stop allowing it. Lockstep only reads an
adopted repository until its owner allows this.
-}
repositoryAccess :: ProjectView -> [E.ChildHTML E.Division grandparent]
repositoryAccess view =
  let
    repository = DB.entity (viewRepository view)
    allowed = Repository.writable repository
    form allow label =
      E.form
        [classes "inline-form", A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.repositoryWriteLink (projectKey view))]
        ([hiddenField F.allowWriteField (T.pack "on") | allow] <> [E.button [submitType, classes (if allow then "primary" else "outline")] [E.text (T.pack label)]])
  in
    case Repository.repositoryOrigin repository of
      Repository.CreatedByLockstep -> []
      Repository.AdoptedExisting ->
        [ E.div [classes "section"] [E.h2 [] [E.text (T.pack "Repository access")]]
        , E.div
            [classes "panel", A.id (elementId 'r' "epository-access")]
            [ summaryRow (T.pack "Lockstep may") (T.pack (if allowed then "Read the repository and write its own branch, lockstep/development" else "Only read the repository"))
            , E.p
                [classes "small"]
                [ E.text
                    ( T.pack
                        "Allowing writes lets the Supervisor add commits to Lockstep's own branch (lockstep/development) and the objects they need. It never changes your checkout, index, uncommitted changes or other branches, and never pushes. The permission is bound to this folder and its Git directory; if either is replaced, Lockstep stops until you set the project up again."
                    )
                ]
            , E.div [classes "actions"] [if allowed then form False "Stop allowing writes" else form True "Allow Lockstep to write its own branch"]
            ]
        ]

settingsPage :: Owner -> [(ProviderAccountId, Account)] -> [DB.Entity Skill] -> Eng.ProviderSetting -> Maybe Installation -> SettingsSection -> Maybe ProviderAccountId -> Maybe (Bool, T.Text) -> Content
settingsPage owner signIns skills setting found section target message =
  [ E.div
      [classes "head"]
      [ E.div [] [E.h1 [] [E.text (T.pack "Settings")], E.p [] [E.text (T.pack "Manage your Lockstep installation and engineering defaults.")]]
      , E.span [classes "pill"] [E.text (Human.displayNameToText (Human.humanDisplayName (DB.entity (ownerHuman owner))) <> T.pack " \183 Owner")]
      ]
  , E.div
      [classes "settings-layout"]
      [ E.nav
          [classes "panel settings-menu", ariaLabel (T.pack "Settings navigation")]
          ( E.span [classes "label"] [E.text (T.pack "Installation")]
              : fmap (sectionLink section) Common.allSettingsSections
          )
      , E.div
          [classes "settings-main"]
          (feedback "setting-result" (maybe message (const Nothing) target) : settingsBody owner signIns skills setting found section target message)
      ]
  ]

sectionLink :: SettingsSection -> SettingsSection -> E.ChildHTML E.Nav E.Division
sectionLink current s =
  E.a
    ( [A.href (Common.settingsSectionLink s)]
        <> (if s == current then [classes "active", A.customAttribute (T.pack "aria-current") (T.pack "page")] else [])
    )
    [ icon (sectionIcon s)
    , E.text (settingsSectionLabel s)
    , if sectionAvailable s then E.noElement else E.span [classes "unavailable-note"] [E.text (T.pack "Not available yet")]
    ]

sectionIcon :: SettingsSection -> Icon
sectionIcon s =
  case s of
    General -> Home
    Providers -> EngineerIcon
    Models -> EngineerIcon
    Resources -> EngineerIcon
    Engineering -> SettingsIcon
    Integrations -> External
    Notifications -> Inbox
    People -> SettingsIcon

sectionAvailable :: SettingsSection -> Bool
sectionAvailable s =
  s `L.elem` [General, Providers, Models, Resources, Engineering, Notifications, People]

settingsBody :: Owner -> [(ProviderAccountId, Account)] -> [DB.Entity Skill] -> Eng.ProviderSetting -> Maybe Installation -> SettingsSection -> Maybe ProviderAccountId -> Maybe (Bool, T.Text) -> [E.ChildHTML E.Division E.Division]
settingsBody owner signIns skills setting found section target message =
  let
    workspace = DB.entity (ownerWorkspace owner)
    human = DB.entity (ownerHuman owner)
  in
    case section of
      General ->
        [ E.section
            [classes "panel"]
            [ E.h2 [] [E.text (T.pack "General")]
            , E.p [classes "settings-intro"] [E.text (T.pack "Choose the defaults for projects and how you interact with Lockstep.")]
            , E.form
                [A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.saveSettingsSectionLink General)]
                [ E.div
                    [classes "setting-fields"]
                    [ textField F.projectsDirectoryField (T.pack "Default projects directory") (hostPathToText (Workspace.workspaceProjectsDirectory workspace)) (T.pack "New projects use this folder unless you choose another. Projects can live anywhere on this computer.") T.empty [A.required]
                    , selectField
                        F.setupPreferenceField
                        (T.pack "Project creation")
                        (Workspace.setupPreferenceToText (Workspace.workspaceSetupPreference workspace))
                        (fmap (\p -> Option (Workspace.setupPreferenceToText p) (Workspace.setupPreferenceLabel p) True) Workspace.allSetupPreferences)
                        T.empty
                        []
                    , E.label
                        [classes "setup-field"]
                        [ E.span [] [E.text (T.pack "Appearance")]
                        , E.select
                            [A.customData (T.pack "theme-select") T.empty, ariaLabel (T.pack "Appearance")]
                            [E.option [valueText (T.pack "dark")] [E.text (T.pack "Dark")], E.option [valueText (T.pack "light")] [E.text (T.pack "Light")]]
                        , E.small [] [E.text (T.pack "Saved in this browser.")]
                        ]
                    ]
                , E.div [classes "setting-footer"] [E.button [submitType, classes "primary"] [E.text (T.pack "Save preferences")]]
                ]
            ]
        , E.section
            [classes "panel"]
            [ E.h2 [] [E.text (T.pack "Installation")]
            , summaryRow (T.pack "Deployment") (T.pack "Local \183 Personal")
            , summaryRow (T.pack "Version") (T.pack "Product reset R5")
            , summaryRow (T.pack "Language") (T.pack "English (the only language this release offers)")
            ]
        ]
      Notifications ->
        [ E.section
            [classes "panel"]
            [ E.h2 [] [E.text (T.pack "Notifications")]
            , E.p [classes "settings-intro"] [E.text (T.pack "Where Lockstep tells you what happened. Questions, approvals, results to review, proposed plans and provider warnings always go to the Inbox at once: no preference hides a decision you must make, a provider or usage warning, or engineering evidence. Everything recorded is also in your next Catch me up briefing.")]
            , E.form
                [A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.saveSettingsSectionLink Notifications)]
                [ E.div
                    [classes "setting-fields"]
                    [ selectField
                        F.progressNoticesField
                        (T.pack "Routine progress (work started, Ready work finished)")
                        (Human.progressNoticesText (Human.humanProgressNotices human))
                        (fmap (\p -> Option (Human.progressNoticesText p) (Human.progressNoticesLabel p) True) [minBound .. maxBound])
                        (T.pack "In my next briefing keeps the Inbox for what needs you; the briefing explains what changed.")
                        []
                    , textField F.quietFromField (T.pack "Quiet hours begin") (Human.humanQuietFrom human) (T.pack "HH:MM, 24-hour, this computer's time; empty for none.") (T.pack "22:00") []
                    , textField F.quietUntilField (T.pack "Quiet hours end") (Human.humanQuietUntil human) T.empty (T.pack "07:00") []
                    , textField F.briefingTimeField (T.pack "Preferred briefing time") (Human.humanBriefingTime human) T.empty (T.pack "08:30") []
                    ]
                , E.p [classes "muted"] [E.text (T.pack "Quiet hours and the briefing time are recorded only. This release sends nothing outside this browser and prepares no briefing on a schedule: a briefing is written when you ask for one in a project's Catch me up.")]
                , E.div [classes "setting-footer"] [E.button [submitType, classes "primary"] [E.text (T.pack "Save notifications")]]
                ]
            ]
        , E.section
            [classes "panel"]
            [ E.h2 [] [E.text (T.pack "Channels")]
            , summaryRow (T.pack "Inbox") (T.pack "On: every entry, as it happens")
            , summaryRow (T.pack "Email, chat and mobile") (T.pack "Not available in this release")
            ]
        ]
      Integrations ->
        [ E.section
            [classes "panel"]
            [ E.h2 [] [E.text (T.pack "Integrations")]
            , E.p [classes "settings-intro"] [E.text (T.pack "What Lockstep connects to outside this computer. Nothing here is connected, and nothing is simulated.")]
            , summaryRow (T.pack "AI providers") (T.pack "Connected per account in AI providers: only each provider's own hosts are reached")
            , summaryRow (T.pack "Local delivery") (T.pack "Available in each project's Builds & delivery: downloads of a verified artifact or the accepted source")
            , summaryRow (T.pack "Issue trackers (Jira, Linear, GitHub Issues)") (T.pack "Not available in this release")
            , summaryRow (T.pack "Pull requests, releases and deployment") (T.pack "Not available in this release: Lockstep never pushes, merges or publishes")
            , summaryRow (T.pack "Email, chat and other messaging") (T.pack "Not available in this release")
            ]
        ]
      People ->
        [ E.section
            [classes "panel"]
            [ E.h2 [] [E.text (T.pack "Your workspace")]
            , E.p [classes "settings-intro"] [E.text (T.pack "Identity and authority are distinct from the computer where engineering runs.")]
            , E.form
                [A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.saveSettingsSectionLink People)]
                [ E.div
                    [classes "setting-fields"]
                    [ textField F.workspaceNameField (T.pack "Workspace name") (Workspace.workspaceNameToText (Workspace.workspaceName workspace)) T.empty T.empty [A.required]
                    , textField F.displayNameField (T.pack "Display name") (Human.displayNameToText (Human.humanDisplayName human)) T.empty T.empty [A.required]
                    ]
                , summaryRow (T.pack "Role") (T.pack "Owner")
                , E.div [classes "setting-footer"] [E.button [submitType, classes "primary"] [E.text (T.pack "Save profile")]]
                ]
            ]
        , E.section
            [classes "panel"]
            [ E.h2 [] [E.text (T.pack "Sessions")]
            , E.p [classes "settings-intro"] [E.text (T.pack "Signing out everywhere ends every browser session, including this one. Run ./lockstep open to open Lockstep again.")]
            , E.form
                [A.customAttribute (T.pack "method") (T.pack "post"), A.action Common.sessionRevokeLink]
                [E.button [submitType, classes "outline"] [E.text (T.pack "Sign out everywhere")]]
            ]
        ]
      Providers -> accountSettings found (\entity -> maybe [] (providerSettingsWithMessage (if target == Just (DB.entityKey entity) then message else Nothing) entity) (L.lookup (DB.entityKey entity) signIns))
      Models -> modelSettings (maybe [] (fmap fst . installationAccounts) found) setting
      Resources -> resourceSettings found
      Engineering -> installationSkills skills

engineersPage :: Eng.ProviderSetting -> Maybe Installation -> Content
engineersPage setting found =
  [ E.div
      [classes "head"]
      [ E.div [] [E.h1 [] [E.text (T.pack "Engineers")], E.p [] [E.text (T.pack "One Engineer per project, in priority order: the first to wait gets capacity first. A working Engineer is never interrupted for another.")]]
      , pauseActions found (E.a [classes "outline", A.href (Common.settingsSectionLink Resources)] [E.text (T.pack "Resource limits "), icon Arrow])
      ]
  , E.div
      [classes "settings-main"]
      ( case found of
          Just installation
            | states <- viewEngineers (installationSchedule installation)
            , not (L.null states) ->
                L.zipWith (engineerRow setting installation) [1 ..] states
          _ -> [E.p [] [E.text (T.pack "Each project you create gets its own Engineer.")]]
      )
  ]

-- | The page the launcher opens: it trades the one-time link for a session.
sessionOpeningPage :: [E.ChildHTML E.Body E.Html]
sessionOpeningPage =
  [ E.main
      [classes "panel session-page"]
      [ E.h1 [] [E.text (T.pack "Opening Lockstep\8230")]
      , E.p [A.id (elementId 's' "ession-status"), A.customAttribute (T.pack "role") (T.pack "status")] [E.text (T.pack "Starting your session.")]
      , E.script [A.src (Common.staticLink (Static.assetName Static.sessionJs))] Nothing
      ]
  ]

sessionEndedPage :: [E.ChildHTML E.Body E.Html]
sessionEndedPage =
  [ E.main
      [classes "panel session-page"]
      [ E.h1 [] [E.text (T.pack "Your session has ended")]
      , E.p [] [E.text (T.pack "Lockstep needs a session started from this computer. In a terminal, in the Lockstep folder, run:")]
      , E.pre [] [E.text (T.pack "./lockstep open")]
      , E.p [classes "small"] [E.text (T.pack "If Lockstep is not running, ./lockstep start starts it and opens this page for you.")]
      ]
  ]
