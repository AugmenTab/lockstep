{-# LANGUAGE OverloadedStrings #-}

{- | The project's Bard, for one person: what was recorded since they last
caught up, asking for a briefing (a catch-up, or a focused one), their
briefings, one briefing as written with what it covered, and checking in.
-}
module Lockstep.Components.Bard
  ( bardTab
  , briefingPage
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Bard (BardView (..))
import Lockstep.Components.Attributes (classes, submitType)
import Lockstep.Components.Common (areaField, pill, postForm, summaryRow)
import Lockstep.Data.Bard (Briefing (..), BriefingState (..), ProjectEvent (..), briefingOpen, briefingStateLabel, eventKindLabel)
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Identity (ProjectId)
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
      , postForm
          (Common.askBriefingLink project)
          [ E.div [] [areaField F.topicField "A focused question (optional)" "" "Blank: a catch-up of everything above. A focused briefing answers one question and does not count as caught up." "" []]
          , E.button [submitType] [E.text "Catch me up"]
          ]
      ]
  , E.div
      [classes "panel"]
      ( E.h2 [] [E.text "Your briefings"]
          : if L.null (bardBriefings view)
            then [E.p [] [E.text "You have not asked for a briefing of this project yet."]]
            else [E.ul [classes "briefings"] (fmap (briefingItem project) (bardBriefings view))]
      )
  ]

eventItem :: ProjectEvent -> E.ChildHTML E.UnorderedList grandparent
eventItem event =
  E.li [] [E.strong [] [E.text (eventKindLabel (eventKind event))], E.text (": " <> T.take 240 (eventText event))]

briefingItem :: ProjectId -> DB.Entity Briefing -> E.ChildHTML E.UnorderedList grandparent
briefingItem project entity =
  let
    b = DB.entity entity
  in
    E.li
      []
      [ E.a [A.href (Common.briefingLink project (DB.entityKey entity))] [E.text (if T.null (briefingTopic b) then "Catch-up" else "On: " <> T.take 80 (briefingTopic b))]
      , E.text " "
      , pill (stateKind (briefingState b)) (briefingStateLabel (briefingState b))
      , E.text (" Events " <> number (briefingFrom b + 1) <> " to " <> number (briefingTo b) <> ".")
      ]

briefingPage :: ProjectId -> BardView -> DB.Entity Briefing -> [Child grandparent]
briefingPage project view entity =
  let
    b = DB.entity entity
    key = DB.entityKey entity
    caughtUp = bardCheckpoint view >= briefingTo b
    after = L.length (L.filter ((> briefingTo b) . eventSequence) (bardSince view))
  in
    [ E.div
        [classes "panel"]
        ( [ E.h2 [] [E.text (if T.null (briefingTopic b) then "Catch-up briefing" else "Briefing: " <> briefingTopic b)]
          , E.div
              [classes "setup-summary"]
              [ summaryRow "State" (briefingStateLabel (briefingState b))
              , summaryRow "Covers" ("Events " <> number (briefingFrom b + 1) <> " to " <> number (briefingTo b) <> ", captured when you asked")
              , summaryRow "Since then" (if after <= 0 then "Nothing new was recorded." else number after <> " more events were recorded; they are not in this briefing.")
              ]
          ]
            <> [E.p [] [E.text (briefingDetail b)] | not (T.null (briefingDetail b))]
            <> case briefingOutput b of
              Just text ->
                [ E.pre [classes "briefing"] [E.text text]
                , E.p [] [E.a [A.href (Common.briefingTextLink project key)] [E.text "Download as a text file"]]
                ]
              Nothing -> []
            <> actions b key caughtUp
            <> [E.p [] [E.a [A.href (Common.bardLink project)] [E.text "Back to the Bard"]]]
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
  actions b key caughtUp
    | briefingOpen (briefingState b) =
        [postForm (Common.briefingActionLink project key CancelBriefing) [E.button [submitType, classes "outline"] [E.text "Cancel"]]]
    | briefingState b == BriefingComplete && T.null (briefingTopic b) && not caughtUp =
        [ E.p [] [E.text ("Checking in marks you caught up to event " <> number (briefingTo b) <> ", what this briefing covers, and no further.")]
        , postForm (Common.briefingActionLink project key CheckInBriefing) [E.button [submitType] [E.text "I'm caught up"]]
        ]
    | briefingState b == BriefingComplete && T.null (briefingTopic b) =
        [E.p [] [E.text "You are caught up to the end of this briefing."]]
    | otherwise = []
