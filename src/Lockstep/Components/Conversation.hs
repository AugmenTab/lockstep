{- | The conversation with a project's Engineer (R4, prototype 07 design
pass 04): a dock beside the project's pages, about the project, one Work Unit
or the review of one result.

A person's message is shown at once with the Engineer's reply, which says
whether it waits, is being answered (with how long, counted on the page), or
how it ended. While a reply is open the transcript (only it, never the message
being written) asks the server again every two seconds; the page script
replaces it only when the server's answer changed. What the Engineer proposes
changes nothing until the person acts on it with a button under it: a proposed
plan is approved and started in one step, proposed Work Units are added (one,
or all of a reply's) and started in one step, or reviewed and edited first.
-}
module Lockstep.Components.Conversation
  ( Dock (..)
  , conversationDock
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Types qualified as HTML
import Brigid.Types qualified as B
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Components.Attributes (ariaLabel, classes, elementId, hx, placeholderText, submitType, valueText)
import Lockstep.Components.Common (feedback, hiddenField, pill)
import Lockstep.Components.Icon (Icon (..), icon)
import Lockstep.Data.Conversation
  ( Asked (..)
  , Author (..)
  , Basis (..)
  , Message (..)
  , Proposal (..)
  , ProposalKind (..)
  , ReplyState (..)
  , Thread (..)
  , maxMessageLength
  , proposalKindLabel
  , replyOpen
  , replyStateLabel
  )
import Lockstep.Data.Planning (DependencyDoc (..), DependencyKindDoc (..), Plan (..), PlanDocument (..), PlanUnitDoc (..))
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Identity (MessageId (..), PlanId (..), ProjectId, RunId (..), WorkUnitId (..), identityText)
import Lockstep.Routes.Common (DocSection (..), PlanningAction (..), TalkAction (..))
import Lockstep.Routes.Common qualified as Common

-- | What the dock shows.
data Dock
  = Dock
  { dockProject :: ProjectId
  , dockProjectName :: T.Text
  , dockThread :: Thread
  , dockFocus :: T.Text
  -- ^ what the thread is about, as a person reads it
  , dockLink :: B.RelativeURL B.Get
  -- ^ this page, with the dock open
  , dockClose :: B.RelativeURL B.Get
  -- ^ the same page without it
  , dockCaptured :: [(MessageId, Maybe Int32)]
  , dockMessages :: [DB.Entity Message]
  , dockSubmission :: T.Text
  -- ^ the message form's one-time key
  , dockNow :: Basis
  -- ^ the approved requirements and plan now, to say when a reply was answered against older ones
  , dockMessage :: Maybe (Bool, T.Text)
  , dockPaused :: Bool
  , dockIntentRevision :: Int32
  , dockQueueRevision :: Int32
  , dockDraft :: Maybe (DB.Entity Plan)
  -- ^ the project's plan draft, as shown: a plan reply's own draft can be approved from the reply
  }

conversationDock :: Dock -> E.ChildHTML E.Division E.Body
conversationDock dock =
  E.aside
    [classes "conversation-dock", A.customData (T.pack "close") (Common.linkText (dockClose dock)), A.customData (T.pack "thread") (Common.linkText (dockLink dock)), A.id (elementId 'c' "onversation-dock"), ariaLabel (T.pack "Conversation with your Engineer")]
    [ E.div
        [classes "conversation-head"]
        [ E.div [] [E.span [classes "label"] [E.text (dockProjectName dock)], E.h2 [] [E.text (T.pack "Your Engineer")]]
        , E.a [A.href (dockClose dock), ariaLabel (T.pack "Close conversation")] [icon Close]
        ]
    , E.div
        [classes "conversation-context"]
        [ E.span [classes "small"] [E.text (T.pack "Conversation context")]
        , E.strong [] [E.text (dockFocus dock)]
        , case dockThread dock of
            ProjectThread -> E.span [classes "small"] [E.text (T.pack "To talk about one Work Unit or result, use Discuss on it.")]
            _ -> E.a [classes "small source-link", A.customData (T.pack "project-thread") T.empty, A.href (Common.projectTalkLink (dockProject dock))] [E.text (T.pack "Project conversation "), icon Arrow]
        , E.span [classes "small"] [E.text (T.pack "The Engineer reads the project as accepted last. What it proposes changes nothing until you add or approve it with the buttons under it.")]
        ]
    , transcript dock
    , E.div [A.id (elementId 't' "alk-feedback")] [feedback "planning-status" (dockMessage dock)]
    , E.form
        [hx "push-url" (T.pack "false"), hx "disabled-elt" (T.pack "find button[type=submit]"), classes "conversation-compose", hx "target" (T.pack "#conversation-transcript"), hx "select" (T.pack "#conversation-transcript"), hx "select-oob" (T.pack "#talk-feedback"), hx "swap" (T.pack "outerHTML show:none ignoreTitle:true"), hx "sync" (T.pack "#conversation-dock:queue all"), A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.talkLink (dockProject dock) SendAction)]
        ( threadFields (dockThread dock)
            <> [ hiddenField F.submissionField (dockSubmission dock)
               , E.label [classes "small", A.for (elementId 'c' "onversation-input")] [E.text (T.pack "Message your Engineer")]
               , E.textarea
                   [ A.id (elementId 'c' "onversation-input")
                   , A.name F.bodyField
                   , A.rows 3
                   , A.required
                   , A.maxlength (fromIntegral maxMessageLength)
                   , placeholderText (T.pack "Ask, discuss or propose a change\8230")
                   ]
                   T.empty
               , E.div
                   [classes "actions"]
                   [ E.span [classes "small"] [E.text (T.pack "Uses your provider allowance")]
                   , E.button [submitType, classes "primary"] [E.text (T.pack "Send")]
                   , E.button [submitType, A.customAttribute (T.pack "formaction") (Common.linkText (Common.talkLink (dockProject dock) AskPlanAction))] [E.text (T.pack "Request plan · 60 units, 20 prerequisites each")]
                   ]
               ]
        )
    ]

threadFields :: Thread -> [E.ChildHTML E.Form grandparent]
threadFields thread =
  case thread of
    ProjectThread -> []
    UnitThread u -> [hiddenField F.unitField (identityText u)]
    ReviewThread u r -> [hiddenField F.unitField (identityText u), hiddenField F.runField (identityText r)]

transcript :: Dock -> E.ChildHTML E.Aside grandparent
transcript dock =
  E.div
    ( [hx "sync" (T.pack "#conversation-dock:abort"), classes "conversation-transcript", A.id (elementId 'c' "onversation-transcript"), A.customAttribute (T.pack "aria-live") (T.pack "polite")]
        <> if waiting
          then
            [ hx "get" (Common.linkText (dockLink dock))
            , hx "select" (T.pack "#conversation-transcript")
            , hx "target" (T.pack "this")
            , hx "swap" (T.pack "outerHTML show:none ignoreTitle:true")
            , hx "trigger" (T.pack "every 2s")
            ]
          else []
    )
    ( if L.null messages
        then [E.p [classes "small"] [E.text opening]]
        else fmap (message dock lastKey) messages
    )
 where
  messages = dockMessages dock
  waiting = L.any (maybe False replyOpen . messageState . DB.entity) messages
  lastKey = DB.entityKey <$> listToMaybe (L.reverse messages)
  opening =
    T.pack $
      case dockThread dock of
        ProjectThread -> "Tell your Engineer what you want to build, or ask about the project: its requirements, decisions, plan and queue. You can capture what you agree into the requirements, a decision or a Work Unit."
        UnitThread _ -> "Ask about this Work Unit: what it does, why it waits, how it will be verified."
        ReviewThread _ _ -> "Ask about this result: what changed, how it was checked, what to try."

listToMaybe :: [a] -> Maybe a
listToMaybe xs =
  case xs of
    x : _ -> Just x
    [] -> Nothing

timeText :: Time.UTCTime -> T.Text
timeText =
  T.pack . Time.formatTime Time.defaultTimeLocale "%Y-%m-%d %H:%M"

-- | The time as the page script reads it.
isoText :: Time.UTCTime -> T.Text
isoText =
  T.pack . Time.formatTime Time.defaultTimeLocale "%Y-%m-%dT%H:%M:%SZ"

message :: Dock -> Maybe MessageId -> DB.Entity Message -> E.ChildHTML E.Division grandparent
message dock lastKey entity =
  case messageAuthor m of
    HumanAuthor _ ->
      E.article
        [classes "conversation-message mine", A.customData (T.pack "accepted") (fromMaybe T.empty (messageSubmission m)), A.customData (T.pack "message") (identityText key)]
        [ meta (T.pack "You") (if messageAsked m == AskedPlan then T.pack "Asked for a plan" else T.empty)
        , E.p [] [E.text (messageBody m)]
        , E.div
            [classes "capture-actions"]
            [ actionForm CaptureRequirementAction [hiddenField F.titleField (T.pack "From the conversation")] "+ Requirements draft"
            , if captured Nothing then added else workForm Nothing "+ Work Unit" (firstLine (messageBody m)) (messageBody m) T.empty
            ]
        ]
    EngineerAuthor ->
      E.article
        [classes "conversation-message"]
        ( [ meta (T.pack "Engineer") (maybe T.empty replyStateLabel state)
          ]
            <> body
            <> basisNote
            <> fmap (uncurry proposal) (L.zip [0 :: Int ..] (messageProposals m))
            <> addAll
        )
 where
  m = DB.entity entity
  key = DB.entityKey entity
  state = messageState m
  project = dockProject dock
  meta who status =
    E.div
      [classes "msg-meta"]
      [ E.strong [] [E.text who]
      , E.span [] [E.text (if T.null status then timeText (DB.entityInsertedAt entity) else status <> T.pack " · " <> timeText (DB.entityInsertedAt entity))]
      ]
  body =
    case state of
      Just ReplyAnswered ->
        [E.p [] [E.text (messageBody m)]]
          <> [E.p [classes "small"] [E.text (messageDetail m)] | not (T.null (messageDetail m))]
          <> case messagePlan m of
            Just plan
              | Just draft <- dockDraft dock
              , DB.entityKey draft == plan ->
                  [planActions draft]
            Just _ -> [E.a [classes "source-link", A.href (Common.documentsLink project PlanSection)] [E.text (T.pack "Review the proposed plan "), icon Arrow]]
            Nothing
              | Nothing <- basisRequirements (dockNow dock) ->
                  [ E.p [classes "small"] [E.text (T.pack "To turn this reply into a plan, first approve the project's "), E.a [classes "source-link", A.href (Common.documentsLink project RequirementsSection)] [E.text (T.pack "product requirements")], E.text (T.pack ". Then return to this reply.")]
                  , actionForm CaptureRequirementAction [hiddenField F.titleField (T.pack "From the Engineer")] "Add reply to requirements draft"
                  ]
            Nothing -> [actionForm AskPlanAction [hiddenField F.submissionField (T.take 20 (dockSubmission dock) <> T.pack "-plan-" <> identityText key)] "Turn suggestion into a plan"]
      Just s
        | replyOpen s ->
            [ working s
            , E.p [classes "small"] [E.text (if T.null (messageDetail m) then waitingText s else messageDetail m)]
            , actionForm CancelReplyAction [] "Cancel"
            ]
      Just _ ->
        E.p [classes "conversation-failed", A.customAttribute (T.pack "role") (T.pack "alert")] [E.text (if T.null (messageDetail m) then T.pack "The Engineer could not answer." else messageDetail m)]
          : [actionForm SendAgainAction [] "Send again" | lastKey == Just key]
      Nothing -> [E.p [] [E.text (messageBody m)]]
  -- How long it has been at it is counted on the page, from when it was asked: the server's copy stays the same, so it is not replaced each time it is asked again.
  working s =
    E.div
      [classes "conversation-working", A.customAttribute (T.pack "data-working-since") (isoText (DB.entityInsertedAt entity))]
      [ E.span [classes "working-dot", A.customAttribute (T.pack "aria-hidden") (T.pack "true")] []
      , E.strong [] [E.text (T.pack (if s == ReplyWaiting then "Waiting to start" else "Working"))]
      , E.span [classes "working-clock", A.customAttribute (T.pack "data-elapsed") T.empty] []
      ]
  limitMinutes :: Int
  limitMinutes =
    if messageAsked m == AskedPlan then 30 else 15
  waitingText s =
    if s == ReplyWaiting
      then T.pack "Waiting to be sent."
      else T.pack "The Engineer is answering. It may read the project's files first. If it has not answered within " <> number limitMinutes <> T.pack " minutes, Lockstep stops it and says so here."
  -- The preview and version token come from the same draft row.
  planActions draft =
    E.form
      [hx "push-url" (T.pack "false"), hx "disabled-elt" (T.pack "find button[type=submit], find button[formaction]"), classes "conversation-plan", hx "target" (T.pack "#talk-feedback"), hx "swap" (T.pack "none"), hx "sync" (T.pack "#conversation-dock:queue all"), A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.planningLink project ApprovePlanAction)]
      [ hiddenField F.confirmField (if dockPaused dock then T.pack "resume" else T.empty)
      , hiddenField F.revisionField (T.pack (show (dockIntentRevision dock)))
      , hiddenField F.queueRevisionField (T.pack (show (dockQueueRevision dock)))
      , hiddenField F.draftField (identityText (DB.entityKey draft))
      , hiddenField F.editsField (T.pack (show (planEdits (DB.entity draft))))
      , E.strong [] [E.text (T.pack "Current plan draft")]
      , E.ol [] (fmap planUnit (documentUnits (planDocument (DB.entity draft))))
      , E.div
          [classes "capture-actions"]
          [ E.button [submitType, classes "primary", A.customAttribute (T.pack "formaction") (Common.linkText (Common.planningLink project ApproveStartAction))] [E.text (T.pack ("Approve plan" <> startLabel))]
          , E.button [submitType] [E.text (T.pack "Approve plan to Backlog")]
          , E.a [classes "source-link", A.href (Common.documentsLink project PlanSection)] [E.text (T.pack "Review it first "), icon Arrow]
          ]
      , E.p [classes "small"] [E.text (T.pack "Approve & start appends only new units to Ready. Earlier eligible work and continuations can run first. If prerequisites are in Backlog, approve to Backlog and select them together on the plan page.")]
      ]
  planUnit unit =
    E.li
      []
      [ E.strong [] [E.text (unitDocTitle unit)]
      , E.span [] [E.text (T.pack " · " <> unitDocId unit <> T.pack " · Phase " <> unitDocPhase unit <> T.pack "." <> unitDocSubphase unit)]
      , E.p [classes "small"] [E.text (T.pack "Prerequisites · " <> prerequisites unit)]
      , E.details
          []
          [ E.summary [] [E.text (T.pack "Description and acceptance")]
          , E.p [] [E.text (unitDocDescription unit)]
          , E.p [] [E.text (unitDocAcceptance unit)]
          ]
      ]
  prerequisites unit =
    case unitDocDependencies unit of
      [] -> T.pack "None"
      dependencies -> T.intercalate (T.pack ", ") (fmap prerequisite dependencies)
  prerequisite dep =
    dependencyDocId dep <> case dependencyDocKind dep of
      TechnicalDoc -> T.pack " (technical)"
      HumanDoc -> T.pack " (human acceptance)"
  startLabel = if dockPaused dock then ", Resume & start" else " & start"
  workProposals =
    [p | (i, p) <- L.zip [0 ..] (messageProposals m), proposalKind p == ProposeWork, not (captured (Just i))]
  captured index = (key, index) `L.elem` dockCaptured dock
  added :: E.ChildHTML E.Division grandparent
  added = E.span [classes "small"] [E.text (T.pack "Already added to the queue")]
  addAll =
    [ E.div
        [classes "capture-actions"]
        [ actionForm AddAllWorkAction [] "Add all to Backlog"
        , actionForm AddAllStartWorkAction [] ("Add all " <> show (L.length workProposals) <> " Work Units" <> startLabel)
        , E.p [classes "small"] [E.text (T.pack "Start authorizes all eligible Ready work. These Work Units can run independently. For work with prerequisites, ask for a plan.")]
        ]
    | L.length workProposals > 1
    ]
  basisNote =
    case messageBasis m of
      Just b
        | state == Just ReplyAnswered
        , changed <- changes b
        , not (L.null changed) ->
            [E.p [classes "small"] [E.text (T.pack "Answered before " <> T.intercalate (T.pack " and ") changed <> T.pack " changed.")]]
      _ -> []
  changes b =
    [T.pack "the requirements" | basisRequirements b /= basisRequirements (dockNow dock)]
      <> [T.pack "the plan" | basisPlan b /= basisPlan (dockNow dock)]
  proposal index p =
    E.div
      [classes "comm-context"]
      [ E.div [classes "msg-meta"] [pill "" (proposalKindLabel (proposalKind p)), E.strong [] [E.text (proposalTitle p)]]
      , E.p [] [E.text (proposalText p)]
      , maybe E.noElement (\a -> E.p [classes "small"] [E.text (T.pack "Acceptance: " <> a)]) (proposalAcceptance p)
      , E.div
          [classes "capture-actions"]
          ( if proposalKind p == ProposeWork && captured (Just (fromIntegral index))
              then [added]
              else
                [ case proposalKind p of
                    ProposeRequirement -> actionForm CaptureRequirementAction [hiddenField F.proposalField (number index)] "+ Requirements draft"
                    ProposeDecision -> actionForm CaptureDecisionAction [hiddenField F.proposalField (number index)] "Record as agreed decision"
                    ProposeWork ->
                      actionForm
                        AddStartWorkAction
                        [ hiddenField F.proposalField (number index)
                        , hiddenField F.titleField (proposalTitle p)
                        , hiddenField F.bodyField (proposalText p)
                        , hiddenField F.acceptanceField (fromMaybe T.empty (proposalAcceptance p))
                        ]
                        ("Add" <> startLabel)
                , case proposalKind p of
                    ProposeWork -> actionForm AddWorkAction [hiddenField F.proposalField (number index), hiddenField F.titleField (proposalTitle p), hiddenField F.bodyField (proposalText p), hiddenField F.acceptanceField (fromMaybe T.empty (proposalAcceptance p))] "Add to Backlog"
                    _ -> E.noElement
                , case proposalKind p of
                    ProposeWork -> workForm (Just index) "Edit, then add" (proposalTitle p) (proposalText p) (fromMaybe T.empty (proposalAcceptance p))
                    _ -> E.noElement
                ]
          )
      ]
  -- A small form of its own: the message, and what the action needs.
  reviewed = [hiddenField F.revisionField (T.pack (show (dockIntentRevision dock))), hiddenField F.queueRevisionField (T.pack (show (dockQueueRevision dock))), hiddenField F.confirmField (if dockPaused dock then T.pack "resume" else T.empty)]
  actionForm action extra label =
    E.form
      ([hx "push-url" (T.pack "false"), hx "disabled-elt" (T.pack "find button[type=submit]"), classes "inline-form", A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.talkLink project action)] <> if action `L.elem` [CancelReplyAction, SendAgainAction, AskPlanAction] then [hx "target" (T.pack "#conversation-transcript"), hx "select" (T.pack "#conversation-transcript"), hx "select-oob" (T.pack "#talk-feedback"), hx "sync" (T.pack "#conversation-dock:queue all"), hx "swap" (T.pack "outerHTML show:none ignoreTitle:true")] else [hx "target" (T.pack "#talk-feedback"), hx "swap" (T.pack "none"), hx "sync" (T.pack "#conversation-dock:queue all")])
      ( threadFields (dockThread dock)
          <> reviewed
          <> [hiddenField F.messageField (identityText key)]
          <> extra
          <> [E.button [submitType] [E.text (T.pack label)]]
      )
  -- The person reviews the Work Unit before it is added to Backlog.
  workForm index summary title description acceptance =
    E.details
      [A.customAttribute (T.pack "data-work-editor") (identityText key <> maybe T.empty (T.cons '-' . number) index)]
      [ E.summary [] [E.text (T.pack summary)]
      , E.form
          [hx "push-url" (T.pack "false"), hx "disabled-elt" (T.pack "find button[type=submit], find button[formaction]"), classes "plan-editor-fields", hx "target" (T.pack "#talk-feedback"), hx "swap" (T.pack "none"), hx "sync" (T.pack "#conversation-dock:queue all"), A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.talkLink project AddWorkAction)]
          ( threadFields (dockThread dock)
              <> reviewed
              <> [hiddenField F.proposalField (number i) | i <- maybe [] pure index]
              <> [ hiddenField F.messageField (identityText key)
                 , E.label [classes "setup-field"] [E.span [] [E.text (T.pack "Title")], E.input [A.type_ HTML.InputText, A.name F.titleField, valueText title, A.required]]
                 , E.label [classes "setup-field"] [E.span [] [E.text (T.pack "Description")], E.textarea [A.name F.bodyField, A.rows 4] description]
                 , E.label [classes "setup-field"] [E.span [] [E.text (T.pack "Acceptance requirements")], E.textarea [A.name F.acceptanceField, A.rows 3] acceptance]
                 , E.div
                     [classes "actions"]
                     [ E.button [submitType, classes "primary", A.customAttribute (T.pack "formaction") (Common.linkText (Common.talkLink project AddStartWorkAction))] [E.text (T.pack ("Add" <> startLabel))]
                     , E.button [submitType] [E.text (T.pack "Add to Backlog")]
                     ]
                 , E.p [classes "small"] [E.text (T.pack "Add & start puts it in Ready and starts the Engineer. In Backlog it waits until you move it.")]
                 ]
          )
      ]

firstLine :: T.Text -> T.Text
firstLine =
  T.take 85 . T.strip . T.takeWhile (/= '\n')

number :: Int -> T.Text
number =
  T.pack . show
