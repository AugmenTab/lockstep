{- | The Requirements & plan tab (R4, prototype 07 design pass 04): the
product requirements (a draft to write, import, preview and approve, and every
approved revision), the agreed decisions, and the implementation plan (a draft
to edit unit by unit, import or ask the Engineer for, checked as it is shown,
and approved into the queue).

Every form names the draft and its edit count as shown, so a change from an
outdated page is refused by the server rather than saved over newer work.
-}
module Lockstep.Components.Planning
  ( planningTab
  , docPreview
  , planCheck
  , PlanCheck (..)
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Types qualified as HTML
import Brigid.Types qualified as B
import Control.Applicative ((<|>))
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust, isNothing, listToMaybe)
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Components.Attributes (ariaLabel, classes, hx, placeholderText, submitType, valueText)
import Lockstep.Components.Common (feedback, hiddenField, pill)
import Lockstep.Components.Icon (Icon (..), icon)
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Planning
  ( Decision (..)
  , DecisionState (..)
  , DependencyDoc (..)
  , DependencyKindDoc (..)
  , Plan (..)
  , PlanDocument (..)
  , PlanUnitDoc (..)
  , Requirements (..)
  , decisionStateLabel
  )
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.ProjectConfiguration (ProjectConfiguration (..))
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Identity (DecisionId (..), PlanId (..), ProjectId, RequirementsId (..), WorkUnitId (..), identityText)
import Lockstep.Kernel.Plan (Change (..), EntryKey, Reconciled (..), UnitFacts (..), changeEntry, entryKeyFromText, maxEntries, sortedEntries)
import Lockstep.Kernel.Queue (Edge (..), columnLabel, dependencyKindText)
import Lockstep.Kernel.Schedule qualified as Schedule
import Lockstep.Planning (Documents (..), PlanBasis (..), assessPlan, basisChanges, stagedUnits)
import Lockstep.Projects (ProjectView (..))
import Lockstep.Routes.Common (DocSection (..), PlanningAction (..), TalkAction (..))
import Lockstep.Routes.Common qualified as Common
import Lockstep.WorkQueue (Queue (..), queueEdges)

type Content = [E.ChildHTML E.Division E.Main]

projectKey :: ProjectView -> ProjectId
projectKey =
  DB.entityKey . viewProject

number :: Int32 -> T.Text
number =
  T.pack . show

dateText :: Time.UTCTime -> T.Text
dateText =
  T.pack . Time.formatTime Time.defaultTimeLocale "%Y-%m-%d %H:%M UTC"

-- | The tab's body: the section's navigation, the result of the last change, and the section.
planningTab :: ProjectView -> Documents -> DocSection -> T.Text -> [T.Text] -> Maybe (Bool, T.Text) -> Content
planningTab view docs section submission implications message =
  [ E.div
      [classes "planning-area"]
      ( [ E.nav
            [classes "doc-nav", ariaLabel (T.pack "Planning navigation")]
            [ sectionLink RequirementsSection "Product requirements"
            , sectionLink PlanSection "Implementation plan"
            , sectionLink DecisionsSection "Decisions"
            ]
        , feedback "planning-status" message
        ]
          <> case section of
            RequirementsSection -> requirementsView view docs
            PlanSection -> fmap (\t -> E.p [classes "small"] [E.text t]) (T.pack "Starting authorizes all eligible Ready work, including earlier work and paused continuations. Current scheduler decision" : implications) <> planView view docs submission
            DecisionsSection -> decisionsView view docs
      )
  ]
 where
  sectionLink s label =
    E.a
      ( [classes (if s == section then "outline active" else "outline"), A.href (Common.documentsLink (projectKey view) s)]
          <> [A.customAttribute (T.pack "aria-current") (T.pack "page") | s == section]
      )
      [E.text (T.pack label)]

discussLink :: ProjectView -> String -> E.ChildHTML E.Division grandparent
discussLink view label =
  E.a [classes "outline", A.href (Common.projectTalkLink (projectKey view))] [icon Chat, E.text (T.pack (" " <> label))]

header :: String -> String -> [E.ChildHTML E.Division E.Division] -> E.ChildHTML E.Division grandparent
header title intro actions =
  E.div
    [classes "planning-header"]
    [ E.div [] [E.h2 [] [E.text (T.pack title)], E.p [] [E.text (T.pack intro)]]
    , E.div [classes "actions"] actions
    ]

postTo :: B.RelativeURL B.Post -> [A.Attribute E.Form]
postTo link =
  [hx "sync" (T.pack "this:drop"), A.customAttribute (T.pack "method") (T.pack "post"), A.action link]

-- | A button that sends its form to another action.
actionButton :: String -> B.RelativeURL B.Post -> String -> [A.Attribute E.Button] -> E.ChildHTML E.Division grandparent
actionButton kind link label extra =
  E.button ([submitType, classes kind, A.customAttribute (T.pack "formaction") (Common.linkText link)] <> extra) [E.text (T.pack label)]

-- Requirements ----------------------------------------------------------------------------

requirementsView :: ProjectView -> Documents -> [E.ChildHTML E.Division E.Division]
requirementsView view docs =
  [ header
      "Product requirements"
      "What we are building, and the constraints the Engineer must respect."
      [discussLink view "Discuss requirements"]
  , E.div
      [classes "planning-columns"]
      [ E.section
          [classes "panel planning-main"]
          ( E.div
              [classes "doc-toolbar"]
              [ E.div
                  []
                  [ case (draft, approved) of
                      (Just _, _) -> pill "" (T.pack "Draft")
                      (Nothing, Just a) -> pill "done" (T.pack "Approved · revision " <> number (fromMaybe 0 (requirementsNumber (DB.entity a))))
                      (Nothing, Nothing) -> pill "" (T.pack "Not established")
                  , case (draft, approved) of
                      (Just d, Just a) -> E.span [classes "small"] [E.text (T.pack " Revises revision " <> number (fromMaybe 0 (requirementsNumber (DB.entity a))) <> T.pack " · " <> requirementsSource (DB.entity d))]
                      (Just d, Nothing) -> E.span [classes "small"] [E.text (T.pack " " <> requirementsSource (DB.entity d))]
                      _ -> E.noElement
                  ]
              ]
              : body
          )
      , E.aside
          [classes "planning-aside"]
          [ E.section
              [classes "panel"]
              ( [ E.h3 [] [E.text (T.pack "Requirements history")]
                , E.p [classes "small"] [E.text (T.pack "Approved revisions are kept. A new draft never changes them.")]
                ]
                  <> (if L.null (documentsRequirements docs) then [E.p [classes "small"] [E.text (T.pack "None approved yet.")]] else fmap revision (documentsRequirements docs))
              )
          , E.section
              [classes "panel"]
              [ E.h3 [] [E.text (T.pack "Project context")]
              , contextRow "Plan" (maybe (T.pack "Not established") (\p -> T.pack "Revision " <> number (fromMaybe 0 (planNumber (DB.entity p)))) (listToMaybe (documentsPlans docs)))
              , contextRow "Work Units" (T.pack (show (L.length (queueUnits (viewQueue view)))))
              , let
                  constraints = configConstraints (Project.projectConfiguration (DB.entity (viewProject view)))
                in
                  if T.null (T.strip constraints) then E.noElement else E.p [classes "small"] [E.text (T.pack "Constraints: " <> constraints)]
              ]
          ]
      ]
  ]
 where
  draft = documentsRequirementsDraft docs
  approved = listToMaybe (documentsRequirements docs)
  project = projectKey view
  body =
    case (draft, approved) of
      (Just d, _) ->
        [ E.form
            (postTo (Common.planningLink project SaveRequirementsAction))
            [ hiddenField F.draftField (identityText (DB.entityKey d))
            , hiddenField F.editsField (number (requirementsEdits (DB.entity d)))
            , hiddenField F.fileNameField T.empty
            , E.label
                [classes "setup-field"]
                [ E.span [] [E.text (T.pack "Requirements draft (Markdown or plain text)")]
                , E.textarea [classes "prd-text", A.name F.bodyField, ariaLabel (T.pack "Requirements draft")] (requirementsBody (DB.entity d))
                ]
            , importControl "Import document" ".md,.markdown,.txt,text/plain,text/markdown"
            , E.p [classes "notice"] [E.text (T.pack "Editing or importing a draft does not change the approved requirements or authorize engineering.")]
            , E.div
                [classes "plan-approval"]
                [ E.div
                    [classes "actions"]
                    [ E.button [submitType, classes "outline"] [E.text (T.pack "Save draft")]
                    , actionButton "primary" (Common.planningLink project ApproveRequirementsAction) "Save and approve" []
                    , actionButton "" (Common.planningLink project DiscardRequirementsAction) (if isJust approved then "Discard draft" else "Clear draft") []
                    ]
                , E.p [classes "small"] [E.text (T.pack "Approving makes this the requirements the Engineer and the plan follow. It starts no work.")]
                ]
            ]
        , E.details
            [classes "doc-preview-toggle"]
            [ E.summary [] [E.text (T.pack "Preview the saved draft")]
            , E.div [classes "doc-preview"] (docPreview (requirementsBody (DB.entity d)))
            ]
        ]
      (Nothing, Just a) ->
        [ E.div [classes "doc-preview"] (docPreview (requirementsBody (DB.entity a)))
        , E.div
            [classes "plan-approval"]
            [ E.form
                (postTo (Common.planningLink project SaveRequirementsAction))
                [ hiddenField F.bodyField (requirementsBody (DB.entity a))
                , hiddenField F.fileNameField T.empty
                , E.div
                    [classes "actions"]
                    [ E.button [submitType, classes "outline"] [E.text (T.pack "Revise requirements")]
                    , E.a [classes "primary", A.href (Common.documentsLink project PlanSection)] [E.text (T.pack "Open implementation plan "), icon Arrow]
                    ]
                ]
            ]
        ]
      (Nothing, Nothing) ->
        [ E.p [classes "small"] [E.text (T.pack "Start by discussing the idea with your Engineer, writing the requirements here, or importing a PRD.")]
        , E.form
            (postTo (Common.planningLink project SaveRequirementsAction))
            [ hiddenField F.fileNameField T.empty
            , E.label
                [classes "setup-field"]
                [ E.span [] [E.text (T.pack "Requirements (Markdown or plain text)")]
                , E.textarea [classes "prd-text", A.name F.bodyField, ariaLabel (T.pack "Requirements")] startingText
                ]
            , importControl "Import document" ".md,.markdown,.txt,text/plain,text/markdown"
            , E.div [classes "actions"] [E.button [submitType, classes "primary"] [E.text (T.pack "Save draft")]]
            ]
        ]
  startingText =
    T.pack "# " <> Project.projectNameToText (Project.projectName (DB.entity (viewProject view))) <> T.pack "\n\n" <> Project.projectDescription (DB.entity (viewProject view)) <> T.pack "\n"
  revision r =
    E.details
      [classes "revision"]
      [ E.summary
          []
          [ E.text (T.pack "Revision " <> number (fromMaybe 0 (requirementsNumber (DB.entity r))))
          , E.span [classes "small"] [E.text (T.pack " · " <> maybe T.empty dateText (requirementsApprovedAt (DB.entity r)) <> T.pack " · " <> requirementsSource (DB.entity r))]
          ]
      , E.div [classes "doc-preview"] (docPreview (requirementsBody (DB.entity r)))
      ]

contextRow :: String -> T.Text -> E.ChildHTML E.Section grandparent
contextRow label value =
  E.div [classes "listrow"] [E.span [classes "small"] [E.text (T.pack label)], E.strong [classes "small"] [E.text value]]

-- | A file chooser that reads the file into the form's text box (with lockstep.js); without it, paste instead.
importControl :: String -> String -> E.ChildHTML E.Form grandparent
importControl label accept =
  E.div
    [classes "actions"]
    [ E.label
        [classes "file-import"]
        [ E.text (T.pack label)
        , E.input [A.type_ HTML.InputFile, A.customAttribute (T.pack "accept") (T.pack accept), A.customAttribute (T.pack "data-import-into") (B.nameToText F.bodyField), ariaLabel (T.pack label)]
        ]
    , E.span [classes "small", A.customAttribute (T.pack "data-import-status") T.empty, A.customAttribute (T.pack "role") (T.pack "status")] [E.text (T.pack "Or paste the text above.")]
    ]

{- | A small, safe Markdown preview: headings, bullets, fenced code and
paragraphs, all as text (nothing in the document becomes markup).
-}
docPreview :: T.Text -> [E.ChildHTML E.Division grandparent]
docPreview source =
  case blocks (T.lines source) of
    [] -> [E.p [classes "small"] [E.text (T.pack "The document is empty.")]]
    found -> found
 where
  blocks ls =
    case ls of
      [] -> []
      l : rest
        | T.isPrefixOf (T.pack "```") (T.strip l) ->
            let
              (code, after) = L.break (T.isPrefixOf (T.pack "```") . T.strip) rest
            in
              E.pre [] [E.text (T.unlines code)] : blocks (L.drop 1 after)
        | T.null (T.strip l) -> blocks rest
        | Just h <- T.stripPrefix (T.pack "# ") l -> E.h2 [] [E.text h] : blocks rest
        | Just h <- T.stripPrefix (T.pack "## ") l -> E.h3 [] [E.text h] : blocks rest
        | Just h <- T.stripPrefix (T.pack "### ") l -> E.h3 [] [E.text h] : blocks rest
        | Just b <- bullet l -> E.p [classes "doc-bullet"] [E.text (T.pack "• " <> b)] : blocks rest
        | otherwise ->
            let
              (paragraph, after) = L.break (\x -> T.null (T.strip x) || T.isPrefixOf (T.pack "#") x || isJust (bullet x) || T.isPrefixOf (T.pack "```") (T.strip x)) rest
            in
              E.p [] [E.text (T.unwords (fmap T.strip (l : paragraph)))] : blocks after
  bullet l =
    let
      s = T.stripStart l
    in
      case T.stripPrefix (T.pack "- ") s of
        Just b -> Just b
        Nothing -> T.stripPrefix (T.pack "* ") s

-- Decisions -------------------------------------------------------------------------------

decisionsView :: ProjectView -> Documents -> [E.ChildHTML E.Division E.Division]
decisionsView view docs =
  [ header
      "Project decisions"
      "Agreed product and technical choices, kept apart from exploratory conversation. The Engineer is told the agreed ones."
      [discussLink view "Discuss"]
  , E.div
      [classes "planning-columns"]
      [ E.section
          [classes "panel planning-main"]
          ( (if L.null (documentsDecisions docs) then [E.p [classes "small"] [E.text (T.pack "No recorded decisions.")]] else fmap record (documentsDecisions docs))
              <> [ E.form
                     (classes "plan-approval" : postTo (Common.planningLink project RecordDecisionAction))
                     [ E.h3 [] [E.text (T.pack "Record an agreed decision")]
                     , E.label [classes "setup-field"] [E.span [] [E.text (T.pack "Title")], E.input [A.type_ HTML.InputText, A.name F.titleField, A.required, A.maxlength 200]]
                     , E.label [classes "setup-field"] [E.span [] [E.text (T.pack "Decision and rationale")], E.textarea [A.name F.bodyField, A.rows 4, A.required] T.empty]
                     , if L.null agreed
                         then E.noElement
                         else
                           E.label
                             [classes "setup-field"]
                             [ E.span [] [E.text (T.pack "It replaces (optional)")]
                             , E.select
                                 [A.name F.supersedesField]
                                 ( E.option [valueText T.empty] [E.text (T.pack "Nothing: a new decision")]
                                     : [E.option [valueText (identityText (DB.entityKey d))] [E.text (decisionTitle (DB.entity d))] | d <- agreed]
                                 )
                             ]
                     , E.div [classes "actions"] [E.button [submitType, classes "primary"] [E.text (T.pack "Record decision")]]
                     ]
                 ]
          )
      , E.aside
          [classes "planning-aside"]
          [ E.section
              [classes "panel"]
              [ E.h3 [] [E.text (T.pack "Project knowledge")]
              , E.p [classes "small"] [E.text (T.pack "Decisions are explicit records, not inferred permissions. Binding constraints belong in the approved requirements or the project's configuration.")]
              ]
          ]
      ]
  ]
 where
  project = projectKey view
  agreed = [d | d <- documentsDecisions docs, decisionState (DB.entity d) == DecisionAccepted]
  record d =
    E.article
      [classes "decision-record"]
      [ E.div
          [classes "run-top"]
          [ E.h3 [] [E.text (decisionTitle (DB.entity d))]
          , pill (if decisionState (DB.entity d) == DecisionAccepted then "done" else "") (decisionStateLabel (decisionState (DB.entity d)))
          ]
      , E.p [] [E.text (decisionBody (DB.entity d))]
      , E.p [classes "small"] [E.text (if isJust (decisionMessage (DB.entity d)) then T.pack "From the conversation." else T.pack "Recorded here.")]
      , if decisionState (DB.entity d) == DecisionAccepted
          then
            E.form
              (classes "inline-form" : postTo (Common.planningLink project WithdrawDecisionAction))
              [ hiddenField F.decisionField (identityText (DB.entityKey d))
              , E.button [submitType, classes "outline"] [E.text (T.pack "Withdraw")]
              ]
          else E.noElement
      ]

-- The plan --------------------------------------------------------------------------------

-- | What approving the draft would do, or why it cannot be approved.
data PlanCheck
  = PlanCheck
  { checkProblems :: [T.Text]
  , checkStartBlocker :: Maybe T.Text
  , checkRevised :: Bool
  , checkNew :: Int
  -- ^ units that would be added to the queue
  , checkChanged :: Int
  -- ^ queued units the draft amends
  }

planCheck :: Queue -> Maybe (DB.Entity Plan) -> Map.Map EntryKey UnitFacts -> PlanDocument -> PlanCheck
planCheck queue prior linked document =
  case assessPlan queue prior linked document of
    Left problems -> PlanCheck problems Nothing False 0 0
    Right (previous, result, blocker) -> PlanCheck [] blocker (sortedEntries previous /= fmap changeEntry (reconciledChanges result)) (L.length [() | Added _ <- reconciledChanges result]) (L.length [() | Amended _ _ <- reconciledChanges result])

planView :: ProjectView -> Documents -> T.Text -> [E.ChildHTML E.Division E.Division]
planView view docs submission =
  [ header
      "Implementation plan"
      "Phase-ordered work with explicit dependencies, for the project's one queue."
      ( [discussLink view "Discuss plan"]
          <> [ E.form
                 (classes "inline-form" : postTo (Common.talkLink project AskPlanAction))
                 [ hiddenField F.submissionField submission
                 , E.button [submitType, classes "outline"] [E.text (T.pack "Ask the Engineer for a plan")]
                 ]
             | isJust currentRequirements
             ]
          <> [ E.form
                 (classes "inline-form" : postTo (Common.planningLink project StartPlanAction))
                 [E.button [submitType, classes "outline"] [E.text (T.pack (if isJust approved then "Draft a revision" else "New draft"))]]
             | isNothing draft
             ]
      )
  , case approved of
      Just a
        | planRequirements (DB.entity a) /= currentRequirements ->
            E.div [classes "planning-notice"] [E.text (T.pack "The approved requirements changed after this plan was approved. Its queued work is unchanged and still works to the requirements it was approved under, until a plan revision approved on the new ones takes a unit over (one never started). Review the plan before approving new work.")]
      _ -> E.noElement
  , E.div
      [classes "planning-columns"]
      [ E.section
          [classes "panel planning-main"]
          ( [ E.div
                [classes "doc-toolbar"]
                [ E.div
                    []
                    [ case (draft, approved) of
                        (Just _, _) -> pill "" (T.pack "Draft · not queued")
                        (Nothing, Just a) -> pill "done" (T.pack "Approved · revision " <> number (fromMaybe 0 (planNumber (DB.entity a))))
                        (Nothing, Nothing) -> pill "" (T.pack "No plan")
                    , case shown of
                        Just p -> E.span [classes "small"] [E.text (T.pack " " <> planBasis (DB.entity p) <> T.pack " · " <> planSource (DB.entity p))]
                        Nothing -> E.noElement
                    ]
                ]
            ]
              <> [ E.p [] [E.strong [] [E.text (T.pack "Coverage and unresolved omissions · ")], E.text (fromMaybe (T.pack "No summary supplied. Check every requirement against the outcomes.") (documentSummary (planDocument (DB.entity p))))]
                 | p <- maybe [] pure shown
                 ]
              <> [E.details [] [E.summary [] [E.text (T.pack "Compare against approved requirements")], E.p [] [E.text (requirementsBody (DB.entity req))]] | req <- L.take 1 (documentsRequirements docs)]
              <> counts
              <> phases
              <> approval
          )
      , E.aside
          [classes "planning-aside"]
          [ E.section
              [classes "panel"]
              ( E.h3 [] [E.text (T.pack "Plan revisions")]
                  : (if L.null (documentsPlans docs) then [E.p [classes "small"] [E.text (T.pack "None approved yet.")]] else fmap revisionRow (documentsPlans docs))
              )
          , E.section
              [classes "panel"]
              [ E.h3 [] [E.text (T.pack "Dependency rules")]
              , E.p [classes "small"] [E.text (T.pack "Technical: its result is technically accepted (In review or Done). Human approval: a person accepted it (Done). The Engineer takes the first unblocked Ready unit.")]
              ]
          , importPanel
          ]
      ]
  ]
 where
  project = projectKey view
  draft = documentsPlanDraft docs
  approved = listToMaybe (documentsPlans docs)
  shown = draft <|> approved
  currentRequirements = requirementsNumber . DB.entity =<< listToMaybe (documentsRequirements docs)
  agreedNow = L.sort [DB.entityKey d | d <- documentsDecisions docs, decisionState (DB.entity d) == DecisionAccepted]
  nowBasis = PlanBasis currentRequirements (planNumber . DB.entity =<< approved) agreedNow
  linked = documentsLinked docs
  units = maybe [] (documentUnits . planDocument . DB.entity) shown
  indexed = L.zip [0 :: Int ..] units
  check = fmap (planCheck (viewQueue view) approved linked . planDocument . DB.entity) draft
  planBasis p =
    maybe (T.pack "No requirements revision") (\n -> T.pack "Requirements revision " <> number n) (planRequirements p)
  revisionRow p =
    E.div
      [classes "listrow"]
      [ E.span [classes "small"] [E.text (T.pack "Revision " <> number (fromMaybe 0 (planNumber (DB.entity p))))]
      , E.span [classes "small"] [E.text (maybe T.empty dateText (planApprovedAt (DB.entity p)) <> T.pack " · " <> T.pack (show (L.length (documentUnits (planDocument (DB.entity p))))) <> T.pack " units")]
      ]
  counts =
    [ E.div
        [classes "plan-counts"]
        ( [ countBox (L.length (L.nub (fmap (T.strip . unitDocPhase) units))) "Phases"
          , countBox (L.length units) "Work Units"
          , countBox (L.sum (fmap (L.length . unitDocDependencies) units)) "Dependencies"
          ]
            <> [box | Just c <- [check], L.null (checkProblems c), box <- [countBox (checkNew c) "New to queue", countBox (checkChanged c) "Change", countBox (L.length units - checkChanged c - checkNew c) "Keep"]]
        )
    | not (L.null units)
    ]
  countBox n label =
    E.div [] [E.rawHTML (T.pack "<b>" <> T.pack (show n) <> T.pack "</b>"), E.span [classes "small"] [E.text (T.pack label)]]
  phases =
    if L.null units
      then
        [ E.p
            [classes "small"]
            [ E.text $
                T.pack $
                  if isJust draft
                    then "No Work Units in this draft yet. Add one below, import a plan, or ask the Engineer for one."
                    else
                      if isJust currentRequirements
                        then "No plan yet. Ask the Engineer for one from the approved requirements, start a draft, or import a plan."
                        else "Approve the requirements first, or start a draft or import an existing plan."
            ]
        ]
      else
        [ E.section
            [classes "phase-group"]
            ( E.h3 [] [E.text (T.pack "Phase " <> phase), E.span [classes "small"] [E.text (T.pack " · " <> T.pack (show (L.length members)) <> T.pack " Work Units")]]
                : fmap (planRow view linked draft units) members
            )
        | phase <- L.nub (fmap (T.strip . unitDocPhase . snd) (L.sortOn (phaseOrder . snd) indexed))
        , let
            members = L.sortOn (phaseOrder . snd) [(i, u) | (i, u) <- indexed, T.strip (unitDocPhase u) == phase]
        ]
  approval =
    case (draft, check) of
      (Just d, Just c) ->
        [ E.div
            [classes "plan-approval"]
            ( [ addUnit d
              , if L.null (checkProblems c)
                  then E.p [classes "small"] [E.text (T.pack "The plan's structure is valid. That does not show the plan is right or buildable: review it.")]
                  else E.div [classes "planning-notice", A.customAttribute (T.pack "role") (T.pack "status")] [E.text (T.intercalate (T.pack "\n") (checkProblems c))]
              ]
                <> [ E.form
                       (classes "inline-form" : postTo (Common.planningLink project RebasePlanAction))
                       ( [draftFields d]
                           -- Exactly what this page shows is acknowledged: a revision approved meanwhile is not.
                           <> [hiddenField F.shownRequirementsField (number n) | Just n <- [currentRequirements]]
                           <> [hiddenField F.shownDecisionField (identityText k) | k <- agreedNow]
                           <> [ E.button [submitType, classes "outline"] [E.text (T.pack "Confirm against the current requirements and decisions")]
                              , E.span [classes "small"] [E.text (T.pack " Since this draft was planned, " <> T.intercalate (T.pack "; ") revised <> T.pack ". Review the units against them first.")]
                              ]
                       )
                   | let
                       revised = basisChanges (DB.entity d) nowBasis {basisPlanRevision = planExtends (DB.entity d)}
                   , not (L.null revised)
                   ]
                <> [E.p [classes "planning-notice"] [E.text reason] | Just reason <- [checkStartBlocker c]]
                <> [ E.p [classes "small"] [E.text (T.pack ("Approve plan to Backlog adds " <> show (checkNew c) <> " new Work Units to Backlog" <> amendedText c <> ". Approve & start appends only new units to Ready. Existing Backlog stays in place. Eligible earlier Ready work and continuations shown above can run first."))]
                   , E.form
                       (postTo (Common.planningLink project ApprovePlanAction))
                       [ draftFields d
                       , hiddenField F.revisionField (number (Engineer.engineerIntentRevision (DB.entity (viewEngineer view))))
                       , hiddenField F.confirmField resumeValue
                       , hiddenField F.queueRevisionField (number queueVersion)
                       , E.div
                           [classes "actions"]
                           [ E.button ([submitType, classes "outline"] <> [A.disabled | blocked c]) [E.text (T.pack "Approve plan to Backlog")]
                           , actionButton "primary" (Common.planningLink project ApproveStartAction) (if paused then "Approve, Resume & start" else "Approve & start") [A.disabled | blocked c || isJust (checkStartBlocker c)]
                           , actionButton "" (Common.planningLink project DiscardPlanAction) "Discard draft" []
                           ]
                       ]
                   ]
            )
        ]
      _ ->
        [ E.form
            (postTo (Common.planningLink project StartStagedAction))
            ( [hiddenField F.draftField (identityText (DB.entityKey a)) | Just a <- [approved]]
                <> [ hiddenField F.revisionField (number (Engineer.engineerIntentRevision (DB.entity (viewEngineer view))))
                   , hiddenField F.queueRevisionField (number queueVersion)
                   , hiddenField F.confirmField resumeValue
                   , E.p [] [E.text (T.pack "Select in Backlog order, including required prerequisites. Conversation captures are optional.")]
                   ]
                <> [E.label [] [E.input ([A.type_ HTML.InputCheckbox, A.name F.unitField, valueText (identityText (DB.entityKey row))] <> [A.checked | isJust (WorkUnit.governingPlan (DB.entity row))]), E.text (stagedLabel row)] | row <- staged]
                <> [E.button [submitType, classes "primary"] [E.text (T.pack (if paused then "Move selected to Ready, Resume & start" else "Move selected to Ready & start"))]]
            )
        | not (L.null staged)
        ]
          <> [E.div [classes "plan-approval"] [E.a [classes "primary", A.href (Common.projectQueueLink project)] [E.text (T.pack "View work queue "), icon Arrow]]]
  staged = stagedUnits approved (viewQueue view)
  stagedLabel row =
    WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity row))
      <> T.pack " · "
      <> identityText (DB.entityKey row)
      <> T.concat [T.pack " · requires " <> WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity prerequisite)) <> T.pack " (" <> dependencyKindText (edgeKind edge) <> T.pack ", " <> columnLabel (WorkUnit.workUnitColumn (DB.entity prerequisite)) <> T.pack ")" | edge <- queueEdges (viewQueue view), edgeUnit edge == DB.entityKey row, prerequisite <- queueUnits (viewQueue view), DB.entityKey prerequisite == edgePrerequisite edge]
  paused = Engineer.engineerIntent (DB.entity (viewEngineer view)) == Schedule.Paused
  resumeValue = if paused then T.pack "resume" else T.empty
  Project.QueueRevision queueVersion = queueRevision (viewQueue view)
  blocked c =
    not (L.null (checkProblems c)) || (not (checkRevised c) && checkNew c == 0 && checkChanged c == 0)
  amendedText c =
    if checkChanged c > 0 then " and changes " <> show (checkChanged c) <> " queued ones not started yet" else ""
  addUnit d =
    E.details
      [classes "plan-unit-editor"]
      [ E.summary [] [E.text (T.pack "+ Add Work Unit")]
      , unitForm view d units Nothing (newUnit units)
      ]
  importPanel =
    E.section
      [classes "panel"]
      [ E.h3 [] [E.text (T.pack "Import a plan")]
      , E.p [classes "small"] [E.text (T.pack "JSON in the shape the Engineer proposes. It replaces the draft, if there is one.")]
      , E.form
          (postTo (Common.planningLink project ImportPlanAction))
          [ hiddenField F.fileNameField T.empty
          , E.textarea [A.name F.bodyField, A.rows 4, placeholderText (T.pack "{\"units\": [...]}"), ariaLabel (T.pack "Plan JSON")] T.empty
          , importControl "Choose file" ".json,application/json"
          , E.button [submitType, classes "outline"] [E.text (T.pack "Import")]
          ]
      , E.details
          []
          [ E.summary [classes "small"] [E.text (T.pack "Import format")]
          , E.pre [] [E.text exampleJson]
          ]
      ]

phaseOrder :: PlanUnitDoc -> ([Int], [Int])
phaseOrder u =
  (numbers (unitDocPhase u), numbers (unitDocSubphase u))
 where
  numbers t =
    [fromMaybe 0 (readInt p) | p <- T.splitOn (T.pack ".") (T.strip t)]
  readInt p =
    if not (T.null p) && T.all (`L.elem` ['0' .. '9']) p && T.length p <= 6 then Just (T.foldl' (\n c -> n * 10 + (fromEnum c - fromEnum '0')) 0 p) else Nothing

newUnit :: [PlanUnitDoc] -> PlanUnitDoc
newUnit units =
  PlanUnitDoc
    { unitDocId = T.pack ("unit-" <> show (L.length units + 1))
    , unitDocPhase = maybe (T.pack "1") unitDocPhase (listToMaybe (L.reverse units))
    , unitDocSubphase = T.pack (show (L.length units + 1))
    , unitDocTitle = T.empty
    , unitDocDescription = T.empty
    , unitDocAcceptance = T.empty
    , unitDocDependencies = []
    }

draftFields :: DB.Entity Plan -> E.ChildHTML E.Form grandparent
draftFields d =
  E.rawHTML $
    T.pack "<input type=\"hidden\" name=\"draft\" value=\""
      <> identityText (DB.entityKey d)
      <> T.pack "\"><input type=\"hidden\" name=\"edits\" value=\""
      <> number (planEdits (DB.entity d))
      <> T.pack "\">"

planRow :: ProjectView -> Map.Map EntryKey UnitFacts -> Maybe (DB.Entity Plan) -> [PlanUnitDoc] -> (Int, PlanUnitDoc) -> E.ChildHTML E.Section grandparent
planRow view linked draft units (index, u) =
  E.article
    [classes "plan-unit"]
    [ E.div
        [classes "unit-title"]
        [ E.div [] [E.span [classes "small"] [E.text (unitDocPhase u <> T.pack "." <> unitDocSubphase u <> T.pack " ")], E.strong [] [E.text (unitDocTitle u)]]
        , case facts of
            Just f -> pill "" (columnLabel (factColumn f))
            Nothing -> pill "" (T.pack "Proposed")
        ]
    , E.p [] [E.text (unitDocDescription u)]
    , E.div
        [classes "plan-deps"]
        ( E.span [classes "small"] [E.text (T.pack "Requires:")]
            : if L.null (unitDocDependencies u)
              then [E.span [classes "small"] [E.text (T.pack " Proposed root · verify independent start against the description and current links")]]
              else
                [ E.span
                    [classes "pill"]
                    [E.text (titleOf (dependencyDocId d) <> (if dependencyDocKind d == HumanDoc then T.pack " · approval" else T.empty))]
                | d <- unitDocDependencies u
                ]
        )
    , E.p [classes "small"] [E.text (T.intercalate (T.pack " · ") [T.pack "Current link " <> dependencyKindText (edgeKind edge) <> T.pack " " <> describe row | Just f <- [facts], edge <- queueEdges (viewQueue view), edgeUnit edge == factUnit f, row <- queueUnits (viewQueue view), DB.entityKey row == edgePrerequisite edge])]
    , E.details [] [E.summary [classes "small"] [E.text (T.pack "Acceptance requirements")], E.p [] [E.text (unitDocAcceptance u)]]
    , E.div
        [classes "actions"]
        ( [E.a [classes "unit-open", A.href (Common.workUnitLink (factUnit f))] [E.text (T.pack "Open Work Unit "), icon Arrow] | Just f <- [facts]]
            <> case draft of
              Just d ->
                [ E.details
                    [classes "plan-unit-editor"]
                    [ E.summary [classes "small"] [E.text (T.pack (if isJust facts then "Edit unit (queued: only one not started can change)" else "Edit unit"))]
                    , unitForm view d units (Just index) u
                    ]
                ]
              Nothing -> []
        )
    ]
 where
  facts = (`Map.lookup` linked) =<< either (const Nothing) Just (entryKeyFromText (unitDocId u))
  describe row = WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity row)) <> T.pack " · " <> columnLabel (WorkUnit.workUnitColumn (DB.entity row))
  titleOf key =
    let
      resolved = either (const Nothing) (\k -> factUnit <$> Map.lookup k linked) (entryKeyFromText key)
    in
      case L.find (\row -> Just (DB.entityKey row) == resolved || T.pack "existing-" <> identityText (DB.entityKey row) == key) (queueUnits (viewQueue view)) of
        Just row -> describe row
        Nothing -> maybe key ((<> T.pack " · proposed") . unitDocTitle) (L.find ((== key) . unitDocId) units)

-- | Adds a unit to the draft, or changes the one at the index.
unitForm :: ProjectView -> DB.Entity Plan -> [PlanUnitDoc] -> Maybe Int -> PlanUnitDoc -> E.ChildHTML E.Details grandparent
unitForm view d units index u =
  E.form
    (classes "plan-editor-fields" : postTo (Common.planningLink project SavePlanUnitAction))
    [ draftFields d
    , maybe E.noElement (hiddenField F.indexField . T.pack . show) index
    , field "Identifier" F.unitKeyField (unitDocId u) "Lowercase letters, digits, '.', '_' or '-'. It links the unit to its queued Work Unit, so keep it once approved."
    , E.div
        [classes "setup-two"]
        [ field "Phase" F.phaseField (unitDocPhase u) ""
        , field "Subphase" F.subphaseField (unitDocSubphase u) ""
        ]
    , field "Title" F.titleField (unitDocTitle u) ""
    , area "Description" F.descriptionField (unitDocDescription u)
    , area "Acceptance requirements" F.acceptanceField (unitDocAcceptance u)
    , E.div
        []
        ( E.h3 [] [E.text (T.pack "Prerequisites")]
            : if L.null others
              then [E.p [classes "small"] [E.text (T.pack "No other units yet.")]]
              else fmap prerequisite others
        )
    , E.div
        [classes "editor-footer"]
        ( E.button [submitType, classes "primary"] [E.text (T.pack (if isJust index then "Save unit" else "Add unit"))]
            : [actionButton "outline" (Common.planningLink project RemovePlanUnitAction) "Remove from the draft" [A.customAttribute (T.pack "formnovalidate") T.empty] | isJust index]
        )
    ]
 where
  project = projectKey view
  existing = [(newUnit []) {unitDocId = T.pack "existing-" <> identityText (DB.entityKey w), unitDocTitle = WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity w)) <> T.pack " · " <> identityText (DB.entityKey w), unitDocPhase = columnLabel (WorkUnit.workUnitColumn (DB.entity w)), unitDocSubphase = T.empty} | w <- queueUnits (viewQueue view), isNothing (WorkUnit.governingPlan (DB.entity w))]
  others = existing <> [o | o <- units, unitDocId o /= unitDocId u || isNothing index]
  field label name value hint =
    E.label
      [classes "setup-field"]
      [ E.span [] [E.text (T.pack label)]
      , E.input [A.type_ HTML.InputText, A.name name, valueText value, A.required]
      , if L.null hint then E.noElement else E.small [] [E.text (T.pack hint)]
      ]
  area label name value =
    E.label [classes "setup-field"] [E.span [] [E.text (T.pack label)], E.textarea [A.name name, A.rows 3] value]
  prerequisite o =
    let
      kind = dependencyDocKind <$> L.find ((== unitDocId o) . dependencyDocId) (unitDocDependencies u)
    in
      E.div
        [classes "plan-dep-choice"]
        [ E.span [] [E.text (unitDocPhase o <> T.pack "." <> unitDocSubphase o <> T.pack " · " <> unitDocTitle o)]
        , E.label [] [E.input ([A.type_ HTML.InputCheckbox, A.name F.requiresField, valueText (unitDocId o)] <> [A.checked | kind == Just TechnicalDoc]), E.text (T.pack " Technical")]
        , E.label [] [E.input ([A.type_ HTML.InputCheckbox, A.name F.requiresApprovalField, valueText (unitDocId o)] <> [A.checked | kind == Just HumanDoc]), E.text (T.pack " Human approval")]
        ]

exampleJson :: T.Text
exampleJson =
  T.unlines
    [ T.pack "{"
    , T.pack "  \"summary\": \"How the plan builds the product.\","
    , T.pack "  \"units\": ["
    , T.pack "    {"
    , T.pack "      \"id\": \"setup\","
    , T.pack "      \"phase\": \"1\", \"subphase\": \"1\","
    , T.pack "      \"title\": \"Runnable foundation\","
    , T.pack "      \"description\": \"What it builds.\","
    , T.pack "      \"acceptance\": \"How it is verified.\","
    , T.pack "      \"dependencies\": []"
    , T.pack "    },"
    , T.pack "    {"
    , T.pack "      \"id\": \"parse-input\","
    , T.pack "      \"phase\": \"2\", \"subphase\": \"1\","
    , T.pack "      \"title\": \"…\", \"description\": \"…\", \"acceptance\": \"…\","
    , T.pack "      \"dependencies\": [{\"id\": \"setup\", \"kind\": \"technical\"}]"
    , T.pack "    }"
    , T.pack "  ]"
    , T.pack "}"
    , T.pack ("At most " <> show maxEntries <> " units.")
    ]
