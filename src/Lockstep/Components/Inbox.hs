{- | The Inbox (R4, prototype 07 design pass 06): every question, approval,
result ready for review and proposed plan of the workspace's projects, with
whether it still needs a response (read from the work itself, as the
project's pages are) and whether this person has read it.

A question or approval is answered here as on the project's Overview: the
answer names the run and the moment it was asked, so an answer to a question
that changed since the page was shown is refused. Reading an entry answers
nothing.
-}
module Lockstep.Components.Inbox
  ( InboxView (..)
  , inboxPage
  , matching
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Data.List qualified as L
import Data.Maybe (isJust)
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Components.Attributes (ariaLabel, classes, submitType, valueText)
import Lockstep.Components.Common (feedback, hiddenField, pill)
import Lockstep.Components.Icon (Icon (..), icon)
import Lockstep.Data.Notice (Notice (..), NoticeKind (..), episodeText, noticeInformational, noticeKindLabel)
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Identity (NoticeId (..), ProjectId (..), RunId (..), identityText)
import Lockstep.Notices (InboxEntry (..))
import Lockstep.Routes.Common (DocSection (..), EngineeringAction (..), InboxAction (..), InboxFilter (..), InboxScope (..), SettingsSection (Providers), inboxFilterText, inboxScopeText)
import Lockstep.Routes.Common qualified as Common

type Content = [E.ChildHTML E.Division E.Main]

data InboxView
  = InboxView
  { inboxEntries :: [InboxEntry]
  -- ^ every entry of the workspace, newest first
  , inboxFilter :: InboxFilter
  , inboxScope :: InboxScope
  , inboxSelected :: Maybe NoticeId
  , inboxProjects :: [(ProjectId, T.Text)]
  , inboxMessage :: Maybe (Bool, T.Text)
  }

inScope :: InboxScope -> InboxEntry -> Bool
inScope scope e =
  case scope of
    AllProjects -> True
    OneProject p -> noticeProjectId (DB.entity (entryNotice e)) == p

passes :: InboxFilter -> InboxEntry -> Bool
passes filter' e =
  case filter' of
    NeedsResponseFilter -> entryOpen e
    UnreadFilter -> not (entryRead e)
    AllFilter -> True
    -- Answered or no longer waiting: what once asked for a response (a warning or progress never did).
    AnsweredFilter -> not (entryOpen e) && not (noticeInformational (noticeKind (DB.entity (entryNotice e))))

-- | The entries shown, newest first.
matching :: InboxView -> [InboxEntry]
matching v =
  [e | e <- inboxEntries v, inScope (inboxScope v) e, passes (inboxFilter v) e]

inboxPage :: InboxView -> Content
inboxPage v =
  [ E.div
      [classes "head"]
      [ E.div [] [E.h1 [] [E.text (T.pack "Inbox")], E.p [] [E.text (T.pack "Questions, approvals, results to review and proposed plans from your Engineers, with provider warnings and, if you chose them in Settings, routine progress.")]]
      , E.span [classes "small"] [E.text (T.pack (show outstanding <> " need a response"))]
      ]
  , feedback "comm-notice" (inboxMessage v)
  , E.div
      [classes "comm-toolbar"]
      [ E.nav
          [classes "comm-filter", ariaLabel (T.pack "Message filter")]
          [ filterLink f label
          | (f, label) <- [(NeedsResponseFilter, "Needs response"), (UnreadFilter, "Unread"), (AllFilter, "All messages"), (AnsweredFilter, "Answered")]
          ]
      , E.span [classes "comm-grow"] []
      , E.form
          [classes "inline-form", A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.inboxActionLink ShowAction)]
          [ hiddenField F.filterField (inboxFilterText (inboxFilter v))
          , E.select
              [A.name F.scopeField, ariaLabel (T.pack "Filter by project"), A.customAttribute (T.pack "data-submit-on-change") T.empty]
              ( E.option ([valueText (T.pack "all")] <> [A.selected | inboxScope v == AllProjects]) [E.text (T.pack "All projects")]
                  : [E.option ([valueText (identityText p)] <> [A.selected | inboxScope v == OneProject p]) [E.text name] | (p, name) <- inboxProjects v]
              )
          , E.button [submitType, classes "outline"] [E.text (T.pack "Show")]
          ]
      , E.form
          [classes "inline-form", A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.inboxActionLink MarkReadAction)]
          ( returnFields v
              <> [hiddenField F.noticeField (identityText (DB.entityKey (entryNotice e))) | e <- shown, not (entryRead e)]
              <> [E.button [submitType, classes "outline"] [E.text (T.pack "Mark shown read")]]
          )
      ]
  , E.div
      [classes "comm-layout"]
      [ E.section
          [classes "panel comm-list", ariaLabel (T.pack "Messages")]
          ( E.div [classes "comm-list-title"] [E.h3 [] [E.text (T.pack "Messages")], E.span [classes "small"] [E.text (T.pack (show (L.length shown) <> " shown"))]]
              : if L.null shown
                then [E.p [classes "comm-empty"] [E.text (T.pack "Nothing here. Try another filter or project.")]]
                else fmap (row v selected) shown
          )
      , maybe caughtUp (detail v) selected
      ]
  ]
 where
  shown = matching v
  outstanding = L.length [() | e <- inboxEntries v, entryOpen e]
  selected =
    case inboxSelected v of
      Just key | Just e <- L.find ((== key) . DB.entityKey . entryNotice) (inboxEntries v) -> Just e
      _ -> listToMaybe shown
  filterLink f label =
    E.a
      ( [classes (if f == inboxFilter v then "active" else ""), A.href (Common.inboxViewLink f (inboxScope v))]
          <> [A.customAttribute (T.pack "aria-current") (T.pack "page") | f == inboxFilter v]
      )
      [E.text (T.pack (label <> " ")), E.span [classes "small"] [E.text (T.pack (show (L.length [() | e <- inboxEntries v, inScope (inboxScope v) e, passes f e])))]]
  caughtUp =
    E.section
      [classes "panel comm-detail"]
      [ E.h2 [] [E.text (T.pack "You're all caught up here.")]
      , E.p [classes "muted"] [E.text (T.pack "Other filters show answered entries and everything else.")]
      ]

listToMaybe :: [a] -> Maybe a
listToMaybe xs =
  case xs of
    x : _ -> Just x
    [] -> Nothing

returnFields :: InboxView -> [E.ChildHTML E.Form grandparent]
returnFields v =
  [ hiddenField F.filterField (inboxFilterText (inboxFilter v))
  , hiddenField F.scopeField (inboxScopeText (inboxScope v))
  ]

timeText :: Time.UTCTime -> T.Text
timeText =
  T.pack . Time.formatTime Time.defaultTimeLocale "%b %e, %H:%M"

stateLabel :: InboxEntry -> (String, T.Text)
stateLabel e =
  let
    n = DB.entity (entryNotice e)
  in
    case noticeKind n of
      NoticeProvider -> ("attention", T.pack "Warning")
      NoticeProgress -> ("", T.pack "Update")
      kind
        | entryOpen e -> (if kind == NoticeReview then "review" else "attention", T.pack "Needs response")
        | isJust (noticeResolvedAt n) -> ("done", T.pack "Answered")
        | otherwise -> ("", T.pack "No longer waiting")

row :: InboxView -> Maybe InboxEntry -> InboxEntry -> E.ChildHTML E.Section grandparent
row v selected e =
  E.a
    ( [classes (if isSelected then "comm-entry selected" else "comm-entry"), A.href (Common.inboxEntryLink (inboxFilter v) (inboxScope v) key)]
        <> [A.customAttribute (T.pack "aria-current") (T.pack "true") | isSelected]
    )
    [ E.div
        [classes "comm-meta"]
        ( [ E.span [classes "comm-project-chip"] [E.span [classes "proj-symbol"] [E.text (T.take 1 (entryProject e))], E.text (entryProject e)]
          , E.span [] [E.text (T.pack "· " <> timeText (DB.entityInsertedAt (entryNotice e)))]
          ]
            <> [E.span [classes "comm-unread", A.title (T.pack "Unread"), ariaLabel (T.pack "Unread")] [] | not (entryRead e)]
        )
    , E.div [classes "comm-entry-top"] [E.strong [] [E.text (noticeTitle n)]]
    , pill kind label
    , E.span [classes "small"] [E.text (T.pack " " <> noticeKindLabel (noticeKind n))]
    , E.p [] [E.text (if T.length (noticeBody n) > 120 then T.take 117 (noticeBody n) <> T.pack "\8230" else noticeBody n)]
    ]
 where
  n = DB.entity (entryNotice e)
  key = DB.entityKey (entryNotice e)
  isSelected = fmap (DB.entityKey . entryNotice) selected == Just key
  (kind, label) = stateLabel e

detail :: InboxView -> InboxEntry -> E.ChildHTML E.Division grandparent
detail v e =
  E.article
    [classes "panel comm-detail", ariaLabel (T.pack "Selected message")]
    ( [ E.div
          [classes "comm-kicker"]
          [ pill kind label
          , E.span [classes "small"] [E.text (entryProject e <> T.pack " · " <> timeText (DB.entityInsertedAt (entryNotice e)) <> T.pack " · " <> noticeKindLabel (noticeKind n))]
          ]
      , E.h2 [] [E.text (noticeTitle n)]
      , E.p [classes "comm-text"] [E.text (noticeBody n)]
      ]
        <> related
        <> respond
        <> [ E.div [classes "comm-divider"] []
           , E.div
               [classes "actions"]
               [ E.form
                   [classes "inline-form", A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.inboxActionLink (if entryRead e then MarkUnreadAction else MarkReadAction))]
                   ( returnFields v
                       <> [ hiddenField F.noticeField (identityText key)
                          , E.button [submitType, classes "outline"] [E.text (T.pack (if entryRead e then "Mark unread" else "Mark read"))]
                          ]
                   )
               , E.a [classes "outline", A.href (Common.projectLink project)] [E.text (T.pack "Open project "), icon Arrow]
               ]
           , E.p [classes "comm-inline-note"] [E.text (T.pack "Reading an entry does not answer a question or accept work.")]
           ]
    )
 where
  n = DB.entity (entryNotice e)
  key = DB.entityKey (entryNotice e)
  project = noticeProjectId n
  (kind, label) = stateLabel e
  related =
    case noticeUnit n of
      Just unit ->
        [ E.div
            [classes "comm-context"]
            [ E.div [classes "label"] [E.text (T.pack "Related Work Unit")]
            , E.div
                [classes "actions"]
                ( [ E.a [classes "outline", A.href (Common.workUnitLink unit)] [E.text (T.pack "Open Work Unit "), icon Arrow]
                  , E.a [classes "outline", A.href (Common.unitTalkLink unit)] [E.text (T.pack "Discuss with Engineer")]
                  ]
                    <> [E.a [classes "outline", A.href (Common.runLink project r)] [E.text (T.pack "Inspect result")] | noticeKind n == NoticeReview, Just r <- [noticeRun n]]
                )
            ]
        ]
      Nothing -> []
  respond
    | entryOpen e =
        case (noticeKind n, noticeRun n, noticeEpisode n) of
          (NoticeQuestion, Just r, Just episode)
            | Just revision <- entryIntentRevision e ->
                [ E.form
                    [A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.engineeringLink project ResumeAction)]
                    [ hiddenField F.runField (identityText r)
                    , hiddenField F.revisionField (T.pack (show revision))
                    , hiddenField F.episodeField (episodeText episode)
                    , hiddenField F.returnField (T.pack "inbox")
                    , E.label [classes "setup-field"] [E.span [] [E.text (T.pack "Your response")], E.textarea [A.name F.answerField, A.required, A.rows 4] T.empty]
                    , E.div [classes "actions"] [E.button [submitType, classes "primary"] [E.text (T.pack "Send response")]]
                    , E.p [classes "comm-inline-note"] [E.text (T.pack "This answers this question and resumes its run. It does not start a paused Engineer.")]
                    ]
                ]
          (NoticeApproval, Just r, Just episode)
            | Just revision <- entryIntentRevision e ->
                [ E.form
                    [A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.engineeringLink project ApproveAction)]
                    ( [ hiddenField F.runField (identityText r)
                      , hiddenField F.revisionField (T.pack (show revision))
                      , hiddenField F.episodeField (episodeText episode)
                      , hiddenField F.returnField (T.pack "inbox")
                      ]
                        <> maybe [] (\rev -> [hiddenField F.contractRevisionField (T.pack (show rev))]) (noticeRevision n)
                        <> [ E.div
                               [classes "actions"]
                               [ E.button [submitType, classes "primary"] [E.text (T.pack "Approve this revision")]
                               , E.a [classes "outline", A.href (Common.projectLink project)] [E.text (T.pack "Read it on the Overview")]
                               ]
                           , E.p [classes "comm-inline-note"] [E.text (T.pack "Approving binds this Contract revision for the run, which then goes on.")]
                           ]
                    )
                ]
          (NoticeReview, Just r, _) ->
            [E.div [classes "actions"] [E.a [classes "primary", A.href (Common.runLink project r)] [E.text (T.pack "Review the result "), icon Arrow]]]
          (NoticePlan, _, _) ->
            [E.div [classes "actions"] [E.a [classes "primary", A.href (Common.documentsLink project PlanSection)] [E.text (T.pack "Review the plan "), icon Arrow]]]
          _ -> []
    | noticeKind n == NoticeProvider =
        [ E.div
            [classes "comm-reply"]
            [ E.div [classes "label"] [E.text (T.pack "What to do")]
            , E.p [] [E.text (T.pack "Only a person can resolve this: in Settings, AI providers, sign the account in again, connect or release it, or set or authorize its spending. Work configured with it waits meanwhile; nothing is moved to another account. The run's own page says whether it still waits.")]
            , E.div [classes "actions"] [E.a [classes "primary", A.href (Common.settingsSectionLink Providers)] [E.text (T.pack "Open AI providers "), icon Arrow]]
            ]
        ]
    | noticeKind n == NoticeProgress = []
    | otherwise =
        case noticeResolvedAt n of
          Just at ->
            [ E.div
                [classes "comm-reply"]
                [ E.div [classes "label"] [E.text (T.pack "Recorded response · " <> timeText at)]
                , E.p [] [E.text (if T.null (noticeResolution n) then T.pack "Answered." else noticeResolution n)]
                ]
            ]
          Nothing ->
            [ E.div
                [classes "comm-reply"]
                [ E.div [classes "label"] [E.text (T.pack "No longer waiting")]
                , E.p [] [E.text (T.pack "The work moved on: the run was stopped or changed, or the plan was replaced. Nothing was answered here.")]
                ]
            ]
