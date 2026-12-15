{-# LANGUAGE OverloadedStrings #-}

{- | The Bard, for one person: what was recorded since they last caught up,
asking for a briefing (a catch-up, or a focused one), their briefings, one
briefing as written with what it covered and what it left out, and checking
in; for one project, or for all of theirs.
-}
module Lockstep.Components.Bard
  ( bardTab
  , briefingPage
  , allBardPage
  , allBriefingPage
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.Types qualified as B
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Bard (AllBardView (..), BardView (..), Covered (..), legacyRefusal)
import Lockstep.Components.Attributes (classes, submitType)
import Lockstep.Components.Common (areaField, pill, postForm, summaryRow)
import Lockstep.Data.Bard (Briefing (..), BriefingState (..), ProjectEvent (..), briefingOpen, briefingStateLabel, eventKindLabel)
import Lockstep.Data.Project qualified as Project
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Identity (BriefingId, ProjectId)
import Lockstep.Routes.Common (BriefingAction (..))
import Lockstep.Routes.Common qualified as Common

type Child grandparent = E.ChildHTML E.Division grandparent

number :: Integral a => a -> T.Text
number n =
  T.pack (show (toInteger n))

stateKind :: BriefingState -> String
stateKind state =
  case state of
    BriefingComplete -> "done"
    BriefingFailed -> "attention"
    BriefingCancelled -> "paused"
    _ -> "working"

-- | Where a briefing's own links go: one project's Bard, or the Bard of all projects.
data Links
  = Links
  { linkBriefing :: BriefingId -> B.RelativeURL B.Get
  , linkText :: BriefingId -> B.RelativeURL B.Get
  , linkAction :: BriefingId -> BriefingAction -> B.RelativeURL B.Post
  , linkBack :: B.RelativeURL B.Get
  }

projectLinks :: ProjectId -> Links
projectLinks project =
  Links
    { linkBriefing = Common.briefingLink project
    , linkText = Common.briefingTextLink project
    , linkAction = Common.briefingActionLink project
    , linkBack = Common.bardLink project
    }

allLinks :: Links
allLinks =
  Links
    { linkBriefing = Common.allBriefingLink
    , linkText = Common.allBriefingTextLink
    , linkAction = Common.allBriefingActionLink
    , linkBack = Common.allBardLink
    }

bardTab :: ProjectId -> BardView -> [Child grandparent]
bardTab project view =
  [ E.div
      [classes "panel"]
      [ E.h2 [] [E.text "Catch me up"]
      , E.p
          []
          [ E.text $
              if L.null (bardSince view)
                then "Nothing was recorded for this project since you last caught up."
                else number (L.length (bardSince view)) <> " events were recorded since you last caught up. The Bard explains them from Lockstep's own records: it reads no code, changes nothing and answers nothing for you."
          ]
      , E.ul [classes "events"] (fmap eventItem (L.take 12 (bardSince view)))
      , askForm (Common.askBriefingLink project) "Blank: a catch-up of everything above. A focused briefing answers one question and does not count as caught up."
      , E.p [] [E.a [A.href Common.allBardLink] [E.text "Catch up on all your projects at once"]]
      ]
  , briefingsPanel (projectLinks project) "You have not asked for a briefing of this project yet." (bardBriefings view)
  ]

askForm :: B.RelativeURL B.Post -> T.Text -> Child grandparent
askForm link hint =
  postForm
    link
    [ E.div [] [areaField F.topicField "A focused question (optional)" "" hint "" []]
    , E.button [submitType] [E.text "Catch me up"]
    ]

briefingsPanel :: Links -> T.Text -> [DB.Entity Briefing] -> Child grandparent
briefingsPanel links none briefings =
  E.div
    [classes "panel"]
    ( E.h2 [] [E.text "Your briefings"]
        : if L.null briefings
          then [E.p [] [E.text none]]
          else [E.ul [classes "briefings"] (fmap (briefingItem links) briefings)]
    )

-- | An event, linked to the Lockstep page it is about.
eventItem :: ProjectEvent -> E.ChildHTML E.UnorderedList grandparent
eventItem event =
  E.li
    []
    [ E.strong [] [E.text (eventKindLabel (eventKind event))]
    , E.text (": " <> T.take 240 (eventText event) <> " ")
    , E.a [A.href (eventPage event)] [E.text "Open"]
    ]

eventPage :: ProjectEvent -> B.RelativeURL B.Get
eventPage e =
  case (eventRun e, eventUnit e) of
    (Just run, _) -> Common.runLink (eventProject e) run
    (Nothing, Just unit) -> Common.workUnitLink unit
    (Nothing, Nothing) -> Common.projectLink (eventProject e)

briefingItem :: Links -> DB.Entity Briefing -> E.ChildHTML E.UnorderedList grandparent
briefingItem links entity =
  let
    b = DB.entity entity
  in
    E.li
      []
      [ E.a [A.href (linkBriefing links (DB.entityKey entity))] [E.text (if T.null (briefingTopic b) then "Catch-up" else "On: " <> T.take 80 (briefingTopic b))]
      , E.text " "
      , pill (stateKind (briefingState b)) (briefingStateLabel (briefingState b))
      , E.text (maybe "" (const " Not everything fitted.") (briefingOmitted b))
      ]

briefingPage :: ProjectId -> BardView -> [Covered] -> DB.Entity Briefing -> [Child grandparent]
briefingPage project view covers entity =
  let
    b = DB.entity entity
    after = L.length (L.filter ((> briefingTo b) . eventSequence) (bardSince view))
  in
    briefingBody
      (projectLinks project)
      covers
      entity
      [("Since then", if after <= 0 then "Nothing new was recorded." else number after <> " more events were recorded; they are not in this briefing.")]

{- | A briefing as written: what it covered of each project, what it left out,
the text, and checking in (which moves each covered project's checkpoint to
its cover, and no other).
-}
briefingBody :: Links -> [Covered] -> DB.Entity Briefing -> [(T.Text, T.Text)] -> [Child grandparent]
briefingBody links covers entity extra =
  let
    b = DB.entity entity
    key = DB.entityKey entity
    caughtUp = not (L.null covers) && L.all (\c -> coveredCheckpoint c >= coveredTo c) covers
    legacy = not (L.all coveredProven covers)
  in
    [ E.div
        [classes "panel"]
        ( [ E.h2 [] [E.text (if T.null (briefingTopic b) then "Catch-up briefing" else "Briefing: " <> briefingTopic b)]
          , E.div
              [classes "setup-summary"]
              ( summaryRow "State" (briefingStateLabel (briefingState b))
                  : fmap coverRow covers
                    <> fmap (uncurry summaryRow) extra
              )
          ]
            <> case briefingOmitted b of
              Just omitted ->
                [ E.div
                    [classes "callout"]
                    [ E.strong [] [E.text "Not everything fitted in this briefing."]
                    , E.ul [] [E.li [] [E.text line] | line <- T.lines omitted, not (T.null line)]
                    ]
                ]
              Nothing -> []
            <> [ E.div [classes "callout"] [E.strong [] [E.text "Coverage not confirmed."], E.text (" " <> legacyRefusal)]
               | legacy
               ]
            <> [E.p [] [E.text (briefingDetail b)] | not (T.null (briefingDetail b))]
            <> case briefingOutput b of
              Just text ->
                [ E.pre [classes "briefing"] [E.text text]
                , E.p [] [E.a [A.href (linkText links key)] [E.text "Download as a text file"]]
                ]
              Nothing -> []
            <> actions b key caughtUp legacy
            <> [E.p [] [E.a [A.href (linkBack links)] [E.text "Back to the Bard"]]]
        )
    , E.div
        [classes "panel"]
        [ E.details
            []
            [ E.summary [] [E.text "What the Bard was given"]
            , E.pre [classes "source"] [E.text (briefingSources b)]
            ]
        ]
    ]
 where
  coverRow c =
    summaryRow
      ((if coveredProven c then "Covers " else "Recorded boundary, not confirmed: ") <> coveredName c)
      ( "Events "
          <> number (coveredFrom c + 1)
          <> " to "
          <> number (coveredTo c)
          <> (if coveredCheckpoint c >= coveredTo c then "; you are caught up to there" else "; your check-in there is at event " <> number (coveredCheckpoint c))
      )
  actions b key caughtUp legacy
    | briefingOpen (briefingState b) =
        [postForm (linkAction links key CancelBriefing) [E.button [submitType, classes "outline"] [E.text "Cancel"]]]
    | legacy = []
    | briefingState b == BriefingComplete && T.null (briefingTopic b) && not caughtUp =
        [ E.p [] [E.text "Checking in marks you caught up, for each project above, to the last event this briefing covers there, and no further; anything it left out stays outstanding."]
        , postForm (linkAction links key CheckInBriefing) [E.button [submitType] [E.text "I'm caught up"]]
        ]
    | briefingState b == BriefingComplete && T.null (briefingTopic b) =
        [E.p [] [E.text "You are caught up to the end of this briefing."]]
    | otherwise = []

-- | The Bard of all the person's projects.
allBardPage :: AllBardView -> [Child grandparent]
allBardPage view =
  [ E.div
      [classes "panel"]
      [ E.h1 [] [E.text "Catch me up on everything"]
      , E.p [] [E.text "One briefing across all your projects. Each project's check-in stays its own: checking in moves each project only as far as the briefing covered it."]
      , E.ul
          [classes "events"]
          [ E.li
              []
              [ E.a [A.href (Common.bardLink (DB.entityKey p))] [E.text (Project.projectNameToText (Project.projectName (DB.entity p)))]
              , E.text (": " <> (if n == 0 then "nothing new" else number n <> (if n == 1 then " event" else " events") <> " since your last check-in there"))
              ]
          | (p, n) <- allSince view
          ]
      , askForm Common.askAllBriefingLink "Blank: a catch-up of every project above. A focused briefing answers one question across them and does not count as caught up."
      ]
  , briefingsPanel allLinks "You have not asked for a briefing of all your projects yet." (allBriefings view)
  ]

allBriefingPage :: [Covered] -> DB.Entity Briefing -> [Child grandparent]
allBriefingPage covers entity =
  briefingBody allLinks covers entity []
