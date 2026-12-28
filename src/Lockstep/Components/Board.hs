{- | The Work Queue board (six columns), the Work Unit editor and the form for
new work, as in prototype 07's board-design pass.

Dragging a card (SortableJS) submits the board's move form; so do the
editor's status choice and its Move up / Move down buttons, which are the
keyboard and plain-control alternatives. The server applies or refuses every
move; the board is always drawn from the stored queue.
-}
module Lockstep.Components.Board
  ( board
  , ReturnTo (..)
  , returnToText
  , cardStatus
  , workEditor
  , newWorkForm
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Types qualified as HTML
import Data.List qualified as L
import Data.Maybe (fromMaybe, isNothing)
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Capacity (EngineerState (..))
import Lockstep.Components.Attributes (ariaLabel, classes, elementId, hx, placeholderText, submitType, valueText)
import Lockstep.Components.Capacity (decisionText, stopButton)
import Lockstep.Components.Common (Option (..), areaField, feedback, hiddenField, pill, selectField, textField)
import Lockstep.Components.Icon (Icon (..), icon)
import Lockstep.Data.Dependency qualified as Dependency
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as Eng
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Engineering (Stage (Accepting), stageActive)
import Lockstep.Kernel.Identity (ProjectId, WorkUnitId, identityText)
import Lockstep.Kernel.Queue
  ( Column (..)
  , DependencyKind (..)
  , Edge (..)
  , Verdict (..)
  , allColumns
  , columnLabel
  , columnText
  , dependencyKindLabel
  , dependencyKindText
  , moveRefusal
  , prerequisiteVerdicts
  , unsatisfiedPrerequisites
  )
import Lockstep.Kernel.Schedule qualified as Schedule
import Lockstep.Routes.Common qualified as Common
import Lockstep.WorkQueue (Queue (..), nextEligible, queueCards, queueEdges, unitsIn)

type Unit = DB.Entity WorkUnit.WorkUnit

title :: Unit -> T.Text
title =
  WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity

columnOf :: Unit -> Column
columnOf =
  WorkUnit.workUnitColumn . DB.entity

revisionText :: WorkUnit.Revision -> T.Text
revisionText (WorkUnit.Revision n) =
  T.pack (show n)

-- | A card's status: Ready work waiting for a prerequisite is Blocked.
cardStatus :: Queue -> Unit -> (String, T.Text)
cardStatus queue unit =
  case columnOf unit of
    Backlog -> ("", T.pack "Proposed")
    Ready
      | L.null (unsatisfiedPrerequisites (queueCards queue) (queueEdges queue) (DB.entityKey unit)) -> ("", T.pack "Ready")
      | otherwise -> ("blocked attention", T.pack "Blocked")
    InProgress -> ("working", T.pack "In progress")
    NeedsAttention -> ("attention", T.pack "Question")
    InReview -> ("review", T.pack "Review ready")
    Done -> ("done", T.pack "Done")

-- | The page a move returns to: the one it was made on.
data ReturnTo
  = ReturnOverview
  | ReturnQueue
  | ReturnEditor
  deriving (Bounded, Enum, Eq)

returnToText :: ReturnTo -> T.Text
returnToText r =
  T.pack $
    case r of
      ReturnOverview -> "overview"
      ReturnQueue -> "queue"
      ReturnEditor -> "editor"

-- | The toolbar, the feedback line, the six columns and the move form.
board :: ReturnTo -> Maybe EngineerState -> ProjectId -> Queue -> Maybe (Bool, T.Text) -> [E.ChildHTML E.Division grandparent]
board returnTo state project fallback message =
  let
    queue = maybe fallback stateQueue state
    total = L.length (queueUnits queue)
    next = nextEligible queue
    active =
      [ Eng.runUnitId run
      | Just s <- [state]
      , row <- stateRuns s
      , let
          run = DB.entity row
      , stageActive (Eng.runStage run)
      , not (Eng.runStopRequested run)
      , Eng.runStage run /= Accepting || Engineer.engineerIntent (DB.entity (stateEngineer s)) /= Schedule.Idle
      ]
  in
    [ E.div
        [classes "board-toolbar"]
        [ E.div
            [classes "queue-filter"]
            [ E.input [A.type_ HTML.InputSearch, A.id (elementId 'q' "ueue-search"), ariaLabel (T.pack "Search work"), placeholderText (T.pack "Find work\8230")]
            , E.select
                [A.id (elementId 'q' "ueue-source"), ariaLabel (T.pack "Filter by work source")]
                ( E.option [valueText (T.pack "all")] [E.text (T.pack "All sources")]
                    : [E.option [valueText label] [E.text label] | label <- WorkUnit.workSourceLabels]
                )
            ]
        , E.div
            [classes "actions"]
            [ E.span [classes "small queue-count", A.id (elementId 'q' "ueue-count")] [E.text (T.pack (show total) <> T.pack " of " <> T.pack (show total) <> T.pack " work units")]
            , E.a [classes "outline", A.href (Common.newWorkLink project)] [icon Plus, E.text (T.pack "Add work")]
            ]
        ]
    , E.div [A.id (elementId 'b' "oard-feedback")] [feedback "board-feedback" (Just (fromMaybe (False, T.pack "Drag to reorder or request a status change. Open a card for its details and keyboard controls.") message))]
    , E.div
        [A.id (elementId 'q' "ueue-state")]
        [ maybe E.noElement (\s -> E.p [classes "small", A.id (elementId 'q' "ueue-decision")] [E.text (decisionText s)]) state
        , E.div
            [classes "board", A.id (elementId 'b' "oard"), ariaLabel (T.pack "Work queue")]
            (fmap (columnSection project active queue next) allColumns)
        , E.form
            [A.id (elementId 'm' "ove-form"), hx "push-url" (T.pack "false"), hx "select-oob" (T.pack "#queue-state,#project-status"), A.customAttribute (T.pack "method") (T.pack "post"), A.hidden]
            [ hiddenField F.columnField T.empty
            , hiddenField F.positionField T.empty
            , hiddenField F.revisionField T.empty
            , hiddenField F.queueRevisionField (queueRevisionText queue)
            , hiddenField F.returnField (returnToText returnTo)
            ]
        ]
    ]

-- | The revision of the order the board shows, which a move carries.
queueRevisionText :: Queue -> T.Text
queueRevisionText queue =
  let
    Project.QueueRevision n = queueRevision queue
  in
    T.pack (show n)

columnSection :: ProjectId -> [WorkUnitId] -> Queue -> Maybe WorkUnitId -> Column -> E.ChildHTML E.Division E.Division
columnSection project active queue next column =
  let
    units = unitsIn column queue
    count = T.pack (show (L.length units))
  in
    E.section
      [classes "column", A.customData (T.pack "column") (columnText column), ariaLabel (columnLabel column)]
      [ E.div [classes "column-head"] [E.span [] [E.text (columnLabel column)], E.span [classes "column-count"] [E.text count]]
      , E.div
          [classes "column-cards", A.customData (T.pack "column") (columnText column)]
          (fmap (card project active queue next) units)
      , if L.null units then E.div [classes "empty"] [E.text (T.pack "No work")] else E.noElement
      ]

card :: ProjectId -> [WorkUnitId] -> Queue -> Maybe WorkUnitId -> Unit -> E.ChildHTML E.Division E.Section
card project active queue next unit =
  let
    (kind, status) = cardStatus queue unit
    isNext = next == Just (DB.entityKey unit)
    source = WorkUnit.workUnitSource (DB.entity unit)
    links = prerequisiteVerdicts (queueCards queue) (queueEdges queue) (DB.entityKey unit)
    describe verdict =
      let
        edge = verdictEdge verdict
        key = edgePrerequisite edge
        label = dependencyKindLabel (edgeKind edge) <> T.pack " · " <> maybe (T.pack "Missing prerequisite") title (L.find ((== key) . DB.entityKey) (queueUnits queue)) <> maybe T.empty ((T.pack " · " <>) . columnLabel) (verdictColumn verdict) <> T.pack (if verdictSatisfied verdict then " · satisfied" else " · blocking")
      in
        E.a [classes "small", A.href (Common.workUnitLink key), noDrag] [E.text label]
    noDrag = A.customAttribute (T.pack "draggable") (T.pack "false")
  in
    E.div
      [ classes (if isNext then "work-card next-card" else "work-card")
      , A.customData (T.pack "move-url") (Common.linkText (Common.workMoveLink (DB.entityKey unit)))
      , A.customData (T.pack "revision") (revisionText (WorkUnit.workUnitRevision (DB.entity unit)))
      , A.customData (T.pack "title") (T.toLower (title unit))
      , A.customData (T.pack "source") (WorkUnit.workSourceLabel source)
      , A.title (title unit)
      ]
      [ E.a [A.href (Common.workUnitLink (DB.entityKey unit)), noDrag] [E.strong [] [E.text (title unit)]]
      , pill kind status
      , if DB.entityKey unit `L.elem` active then stopButton project else E.noElement
      , if L.null links then E.span [classes "small"] [E.text (T.pack "No prerequisites recorded")] else E.div [] (fmap describe links)
      , if isNext then E.span [classes "next-tag"] [E.text (T.pack "Next eligible")] else E.noElement
      , E.span [classes "source"] [E.text (WorkUnit.workSourceLabel source)]
      ]

{- | The editor: details, status (only the transitions people may make),
priority, dependencies, and an honest account of verification.
-}
workEditor :: T.Text -> Queue -> Unit -> Maybe (Bool, T.Text) -> [E.ChildHTML E.Aside E.Main]
workEditor projectName queue unit message =
  let
    key = DB.entityKey unit
    current = columnOf unit
    editable = WorkUnit.editableColumn current
    revision = revisionText (WorkUnit.workUnitRevision (DB.entity unit))
    (kind, status) = cardStatus queue unit
    peers = fmap DB.entityKey (unitsIn current queue)
    index = L.elemIndex key peers
    source = WorkUnit.workUnitSource (DB.entity unit)
    readOnly :: [A.Attribute tag]
    readOnly = [A.customAttribute (T.pack "readonly") T.empty | not editable]
    dependencies = L.filter ((== key) . Dependency.dependencyUnitId . DB.entity) (queueDependencies queue)
    dependents = L.filter ((== key) . Dependency.dependencyPrerequisiteId . DB.entity) (queueDependencies queue)
    unitTitle u = maybe (T.pack "Missing Work Unit") title (L.find ((== u) . DB.entityKey) (queueUnits queue))
    waiting = fmap edgePrerequisite (unsatisfiedPrerequisites (queueCards queue) (queueEdges queue) key)
    candidates = L.filter (\u -> DB.entityKey u /= key && DB.entityKey u `L.notElem` fmap (Dependency.dependencyPrerequisiteId . DB.entity) dependencies) (queueUnits queue)
    moveButton label position aria =
      E.button
        [ submitType
        , classes "outline"
        , A.customAttribute (T.pack "formaction") (Common.linkText (Common.workMoveLink key))
        , A.name F.positionField
        , valueText (T.pack (show position))
        , ariaLabel aria
        ]
        [E.text label]
  in
    [ E.div
        [classes "work-editor"]
        [ E.div [classes "run-top"] [E.span [classes "label"] [E.text (projectName <> T.pack " \183 " <> WorkUnit.workSourceLabel source)], pill kind status]
        , E.h1 [] [E.text (title unit)]
        , E.div
            [classes "origin-line"]
            [ E.span [classes "small"] [E.text (T.pack "Source")]
            , E.details [] [E.summary [] [E.text (WorkUnit.workSourceLabel source)], E.p [classes "small"] [E.text (WorkUnit.workSourceDetail source)]]
            , E.a [classes "outline", A.href (Common.unitTalkLink key)] [E.text (T.pack "Discuss with Engineer")]
            ]
        , E.form
            [A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.saveWorkUnitLink key), A.id (elementId 'w' "ork-form")]
            [ hiddenField F.revisionField revision
            , hiddenField F.queueRevisionField (queueRevisionText queue)
            , hiddenField F.returnField (returnToText ReturnEditor)
            , E.div
                []
                [ textField F.titleField (T.pack "Title") (title unit) T.empty T.empty (A.required : readOnly)
                , areaField F.descriptionField (T.pack "Description") (WorkUnit.workUnitDescription (DB.entity unit)) T.empty T.empty readOnly
                , areaField F.acceptanceField (T.pack "Acceptance requirements") (WorkUnit.workUnitAcceptance (DB.entity unit)) T.empty T.empty readOnly
                , selectField
                    F.columnField
                    (T.pack "Status")
                    (columnText current)
                    (fmap (\c -> Option (columnText c) (columnLabel c) (c == current || (editable && isNothing (moveRefusal current c)))) allColumns)
                    (T.pack "Only the changes you can make now are offered. Engineering, review and acceptance move work into the other columns.")
                    []
                ]
            , if editable
                then
                  E.div
                    [classes "priority-actions"]
                    [ E.span [classes "small"] [E.text (T.pack "Priority within " <> columnLabel current)]
                    , maybe E.noElement (\i -> if i > 0 then moveButton (T.pack "\8593 Move up") (i - 1) (T.pack "Move priority up") else E.noElement) index
                    , maybe E.noElement (\i -> if i + 1 < L.length peers then moveButton (T.pack "\8595 Move down") (i + 1) (T.pack "Move priority down") else E.noElement) index
                    ]
                else E.noElement
            , feedback "editor-feedback" message
            , E.div
                [classes "editor-footer"]
                ( [E.button [submitType, classes "primary"] [E.text (T.pack "Save changes")] | editable]
                    <> [E.a [classes "outline", A.href (Common.projectQueueLink (WorkUnit.workUnitProjectId (DB.entity unit)))] [E.text (T.pack "Close")]]
                )
            ]
        , E.h2 [] [E.text (T.pack "Dependencies")]
        , if L.null dependencies
            then E.p [classes "small"] [E.text (T.pack "No prerequisites recorded")]
            else
              E.div
                []
                ( fmap
                    ( \d ->
                        let
                          dependency = DB.entity d
                          prerequisite = Dependency.dependencyPrerequisiteId dependency
                          blocked = prerequisite `L.elem` waiting
                        in
                          E.div
                            [classes "dep-row"]
                            [ E.a [A.href (Common.workUnitLink prerequisite)] [E.text (unitTitle prerequisite), icon Arrow]
                            , pill (if blocked then "blocked attention" else "done") (T.pack (if blocked then "Waiting" else "Satisfied"))
                            , E.span [classes "small"] [E.text (dependencyKindLabel (Dependency.dependencyKind dependency))]
                            , if editable
                                then
                                  E.form
                                    [classes "inline-form", A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.workDependencyRemoveLink key (DB.entityKey d))]
                                    [ hiddenField F.revisionField revision
                                    , E.button [submitType, classes "small", ariaLabel (T.pack "Remove dependency on " <> unitTitle prerequisite)] [E.text (T.pack "\215")]
                                    ]
                                else E.noElement
                            ]
                    )
                    dependencies
                )
        , if editable && not (L.null candidates)
            then
              E.form
                [classes "dependency-add", A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.workDependenciesLink key)]
                [ hiddenField F.revisionField revision
                , E.select
                    [A.name F.prerequisiteField, ariaLabel (T.pack "Select prerequisite"), A.required]
                    ( E.option [valueText T.empty] [E.text (T.pack "Add prerequisite\8230")]
                        : fmap (\u -> E.option [valueText (identityText (DB.entityKey u))] [E.text (title u)]) candidates
                    )
                , E.select
                    [A.name F.dependencyKindField, ariaLabel (T.pack "Dependency type")]
                    (fmap (\k -> E.option [valueText (dependencyKindText k)] [E.text (dependencyKindLabel k)]) [Technical, HumanApproval])
                , E.button [submitType, classes "outline"] [E.text (T.pack "Add")]
                ]
            else E.noElement
        , if L.null dependents
            then E.noElement
            else
              E.div
                []
                ( E.h3 [] [E.text (T.pack "Depended on by")]
                    : fmap (\d -> let u = Dependency.dependencyUnitId (DB.entity d) in E.a [classes "dep-link small", A.href (Common.workUnitLink u)] [E.text (unitTitle u), icon Arrow]) dependents
                )
        , E.h2 [] [E.text (T.pack "Engineering")]
        , E.div
            [classes "actions"]
            [ if current `L.elem` [Ready, InProgress, NeedsAttention]
                then
                  E.form
                    [classes "inline-form", A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.unitActionLink key Common.CancelUnitAction)]
                    [E.button [submitType, classes "outline"] [E.text (T.pack "Cancel: stop it and move it to Backlog")]]
                else E.noElement
            , if current == NeedsAttention
                then
                  E.form
                    [classes "inline-form", A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.unitActionLink key Common.RetryUnitAction)]
                    [E.button [submitType, classes "outline"] [E.text (T.pack "Retry: back to Ready")]]
                else E.noElement
            , E.a [classes "outline", A.href (Common.projectReviewLink (WorkUnit.workUnitProjectId (DB.entity unit)))] [E.text (T.pack "Runs and evidence")]
            ]
        , E.p [classes "small"] [E.text (T.pack "Work cannot be marked Done before technical acceptance.")]
        ]
    ]

-- | The form for a direct request.
newWorkForm :: T.Text -> ProjectId -> Maybe (Bool, T.Text) -> (T.Text, T.Text, T.Text, Column) -> [E.ChildHTML E.Aside E.Main]
newWorkForm projectName project message (titleValue, description, acceptance, column) =
  [ E.div
      [classes "work-editor"]
      [ E.div [classes "label"] [E.text (projectName <> T.pack " \183 Direct request")]
      , E.h1 [] [E.text (T.pack "Add work")]
      , E.p [] [E.text (T.pack "Add a direct request to this project's queue. You can organize dependencies in its editor.")]
      , E.form
          [A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.createWorkLink project)]
          [ E.div
              []
              [ textField F.titleField (T.pack "Title") titleValue T.empty (T.pack "What needs doing?") [A.required]
              , areaField F.descriptionField (T.pack "Description") description T.empty T.empty []
              , areaField F.acceptanceField (T.pack "Acceptance requirements") acceptance T.empty T.empty []
              , selectField F.columnField (T.pack "Initial status") (columnText column) [Option (columnText Backlog) (columnLabel Backlog) True, Option (columnText Ready) (columnLabel Ready) True] T.empty []
              ]
          , E.p [classes "small"] [E.text (T.pack "Adding work does not start an Engineer. An Engineer you have started takes work from Ready, in order.")]
          , feedback "editor-feedback" message
          , E.div
              [classes "editor-footer"]
              [ E.button [submitType, classes "primary"] [E.text (T.pack "Add Work Unit")]
              , E.a [classes "outline", A.href (Common.projectQueueLink project)] [E.text (T.pack "Cancel")]
              ]
          ]
      ]
  ]
