{-# LANGUAGE OverloadedStrings #-}

{- | Reviewing one exact result: a walkthrough of what changed and why, the
changed files with the person's review marks, one file's diff and exact
source with the feedback anchored to it, general feedback (earlier results'
shown as theirs), trying the result and delivering it locally, and reviewing
the results waiting together.
-}
module Lockstep.Components.Review
  ( ReviewContext (..)
  , reviewSections
  , filePage
  , groupPage
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Types qualified as HTML
import Data.List qualified as L
import Data.Maybe (isJust, isNothing)
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Components.Attributes (classes, submitType, valueText)
import Lockstep.Components.Common (Option (..), areaField, hiddenField, pill, postForm, selectField, summaryRow, textField)
import Lockstep.Data.Engineering qualified as Eng
import Lockstep.Data.Review (Delivery (..), DeliveryKind (..), ReviewComment (..), deliveryKindLabel, deliveryKindText)
import Lockstep.Data.Roles (Contract (..))
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.Changes (Blob (..), blobLimit)
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Engineering (ContractTest (..), Requirement (..), obligationIdText)
import Lockstep.Kernel.GitBasis (CommitId, commitIdText)
import Lockstep.Kernel.Identity (ProjectId, identityText)
import Lockstep.Kernel.Queue (Column (..))
import Lockstep.Kernel.Review
  ( DiffLine (..)
  , FileChange (..)
  , Hunk (..)
  , LineKind (..)
  , MarkState (..)
  , Side (..)
  , changeBinary
  , changeExecutable
  , changeKindLabel
  , changeLink
  , fileIdentity
  , markState
  , sideText
  , walkSection
  , walkSectionLabel
  )
import Lockstep.Review (FileView (..), Result (..))
import Lockstep.Routes.Common (CommentAction (..))
import Lockstep.Routes.Common qualified as Common

type Child grandparent = E.ChildHTML E.Division grandparent

number :: Integral a => a -> T.Text
number n =
  T.pack (show (toInteger n))

short :: CommitId -> T.Text
short =
  T.take 12 . commitIdText

-- | What the run page shows beside the run's evidence.
data ReviewContext
  = ReviewContext
  { contextResult :: Maybe Result
  -- ^ the run's result, when it has one
  , contextWaiting :: [(DB.Entity WorkUnit.WorkUnit, DB.Entity Eng.Run)]
  -- ^ the project's results waiting for a person, in Work Queue order
  , contextDeliveries :: [DB.Entity Delivery]
  -- ^ the run's deliveries, newest first
  , contextContract :: Maybe Contract
  -- ^ the Contract revision the result was verified against
  , contextReviewer :: Maybe T.Text
  -- ^ the independent Reviewer's last answer, as it gave it
  , contextArtifact :: Maybe Eng.Artifact
  }

{- | The result's review: where it stands among those waiting, the
walkthrough, its changed files, the feedback on it, and trying and
delivering it.
-}
reviewSections :: ProjectId -> ReviewContext -> [Child grandparent]
reviewSections project context =
  case contextResult context of
    Nothing -> []
    Just result ->
      navigation project result (contextWaiting context)
        <> walkthrough project context result
        <> changesList project result
        <> feedbackSection project result
        <> trySection project context result

identity :: Result -> Child grandparent
identity result =
  let
    run = DB.entity (resultRun result)
  in
    E.p
      [classes "small"]
      [ E.text
          ( "Result "
              <> commitIdText (resultOf result)
              <> " on basis "
              <> commitIdText (Eng.runBasis run)
              <> (if resultCurrent result then " \183 the Work Unit's current result" else " \183 historical: not the Work Unit's current result, so it cannot be accepted or delivered")
          )
      ]

navigation :: ProjectId -> Result -> [(DB.Entity WorkUnit.WorkUnit, DB.Entity Eng.Run)] -> [Child grandparent]
navigation project result waiting =
  let
    key = DB.entityKey (resultRun result)
    keys = fmap (DB.entityKey . snd) waiting
    place = L.elemIndex key keys
    at i = if i >= 0 then L.find ((== i) . fst) (L.zip [0 ..] keys) else Nothing
    link label i = maybe E.noElement (\(_, r) -> E.a [classes "outline", A.href (Common.runLink project r)] [E.text label]) (at i)
  in
    [ E.div
        [classes "run-top"]
        [ E.span [] [E.text (maybe (number (L.length waiting) <> " results wait for you") (\i -> "Waiting for you: " <> number (i + 1) <> " of " <> number (L.length waiting)) place)]
        , maybe E.noElement (\i -> link "Previous" (i - 1)) place
        , maybe E.noElement (\i -> link "Next" (i + 1)) place
        , if L.length waiting > 1 then E.a [classes "outline", A.href (Common.groupReviewLink project)] [E.text ("Review the " <> number (L.length waiting) <> " together")] else E.noElement
        ]
    | not (L.null waiting)
    ]

{- | What was asked, how it was checked and judged, and what changed, by what
the Contract says of each file. Written from the records, not by a model.
-}
walkthrough :: ProjectId -> ReviewContext -> Result -> [Child grandparent]
walkthrough project context result =
  let
    run = DB.entity (resultRun result)
    contract = contextContract context
    tests = maybe [] (fmap testPath . contractTests) contract
    scope = maybe [] contractScope contract
  in
    [ E.div [classes "section"] [E.h2 [] [E.text "Walkthrough"]]
    , E.div
        [classes "panel"]
        ( [ identity result
          , E.h3 [] [E.text "What was asked"]
          , case contract of
              Nothing -> E.p [classes "small"] [E.text "No Contract was recorded for this run."]
              Just c -> E.ul [] [E.li [] [E.text (obligationIdText (requirementId r) <> ": " <> requirementText r)] | r <- contractRequirements c]
          , E.h3 [] [E.text "How it was checked"]
          , case (Eng.runRevalidates run, Eng.runAccepted run) of
              -- Revalidated with no change: no new review was made; the approval is the earlier run's.
              (Just prior, Just accepted)
                | accepted == Eng.runBasis run ->
                    E.p
                      []
                      [ E.text "Revalidated: every check of its unchanged Contract passed again in a clean verifier on this exact result, the current development head. Nothing changed, so no Reviewer was asked again: the independent review is the one of "
                      , E.a [A.href (Common.runLink project prior)] [E.text "the run this revalidates"]
                      , E.text ". The checks and their output are under Evidence below."
                      ]
              (_, Just _) -> E.p [] [E.text "Every check of the Contract passed in a clean verifier on this exact result, and the independent Reviewer approved it in this run. The checks and their output are under Evidence below."]
              (_, Nothing) -> E.p [] [E.text "This result was not accepted technically; see the checks and the Reviewer under Evidence below."]
          , maybe E.noElement (\answer -> E.details [] [E.summary [] [E.text "The independent Reviewer's answer"], E.pre [] [E.text answer]]) (contextReviewer context)
          , E.h3 [] [E.text "What changed"]
          ]
            <> case resultChanges result of
              Left reason -> [E.p [classes "small"] [E.text ("The changes cannot be shown: " <> reason)]]
              Right (changes, cut) ->
                let
                  indexed = L.zip [0 :: Int ..] changes
                  sections = L.nub (L.sort (fmap (walkSection tests scope . snd) indexed))
                in
                  [ E.div
                      []
                      ( E.h4 [] [E.text (walkSectionLabel section)]
                          : [ E.p
                                []
                                [ E.a [A.href (Common.runFileLink project (DB.entityKey (resultRun result)) i)] [E.text (changePath c)]
                                , E.text (" \183 " <> T.toLower (changeKindLabel c) <> countsText c)
                                ]
                            | (i, c) <- indexed
                            , walkSection tests scope c == section
                            ]
                      )
                  | section <- sections
                  ]
                    <> [E.p [classes "small"] [E.text "More files changed than are listed."] | cut]
        )
    ]

countsText :: FileChange -> T.Text
countsText change =
  case changeCounts change of
    Just (added, removed) -> " \183 +" <> number added <> " \8722" <> number removed
    Nothing -> " \183 binary"

markText :: MarkState -> T.Text
markText state =
  case state of
    MarkedHere -> "Reviewed"
    CarriedFrom c -> "Reviewed on result " <> short c <> " (the same file before and after)"
    ChangedSince c -> "Reviewed on result " <> short c <> ", changed since: review it again"
    Unmarked -> "Not reviewed"

changesList :: ProjectId -> Result -> [Child grandparent]
changesList project result =
  [ E.div [classes "section"] [E.h2 [] [E.text "Changes"]]
  , E.div
      [classes "panel subpage"]
      ( case resultChanges result of
          Left reason -> [E.p [classes "small"] [E.text reason]]
          Right ([], _) -> [E.p [classes "small"] [E.text "The result changes no file."]]
          Right (changes, _) ->
            [ E.div
                [classes "listrow"]
                [ E.div
                    []
                    [ E.a [A.href (Common.runFileLink project (DB.entityKey (resultRun result)) i)] [E.strong [] [E.text (changePath c)]]
                    , E.div
                        [classes "small"]
                        [ E.text
                            ( changeKindLabel c
                                <> maybe "" (" from " <>) (changeOldPath c)
                                <> countsText c
                                <> (if changeExecutable c then " \183 executable" else "")
                                <> (if changeLink c then " \183 symbolic link" else "")
                            )
                        ]
                    ]
                , pill (if state == MarkedHere || isCarried state then "done" else "paused") (markText state)
                ]
            | (i, c) <- L.zip [0 :: Int ..] changes
            , let
                state = markState (resultOf result) c (resultMarks result)
            ]
      )
  ]
 where
  isCarried state =
    case state of
      CarriedFrom _ -> True
      _ -> False

-- | A comment as shown: its anchor and the result it was made on, its text and whether it is resolved.
commentRow :: ProjectId -> Result -> DB.Entity ReviewComment -> Child grandparent
commentRow project result entity =
  let
    c = DB.entity entity
    here = commentResult c == resultOf result
    anchor =
      case (commentPath c, commentSide c, commentLine c) of
        (Just path, Just side, Just line) -> path <> ", " <> sideText side <> " line " <> number line
        (Just path, _, _) -> path
        _ -> "General"
    resolved = isJust (commentResolvedAt c)
  in
    E.div
      [classes ("comment" <> (if resolved then " resolved" else ""))]
      [ E.div
          [classes "small"]
          [ E.text
              ( anchor
                  <> (if here then "" else " \183 on result " <> short (commentResult c) <> " (historical)")
                  <> (if resolved then " \183 resolved" else "")
              )
          ]
      , maybe E.noElement (\t -> E.pre [classes "anchor-line"] [E.text t]) (commentLineText c)
      , E.p [] [E.text (commentBody c)]
      , postForm
          (Common.commentActionLink project (DB.entityKey (resultRun result)) (DB.entityKey entity) (if resolved then ReopenComment else ResolveComment))
          [E.button [submitType, classes "outline"] [E.text (if resolved then "Open again" else "Resolve")]]
      ]

feedbackSection :: ProjectId -> Result -> [Child grandparent]
feedbackSection project result =
  let
    key = DB.entityKey (resultRun result)
    -- This exact result's; a run's earlier candidates' are earlier results, shown as theirs.
    (here, earlier) = L.partition ((== resultOf result) . commentResult . DB.entity) (resultComments result)
  in
    [ E.div [classes "section"] [E.h2 [] [E.text "Feedback"], E.span [] [E.text (number (L.length here) <> " on this result")]]
    , E.div
        [classes "panel"]
        ( fmap (commentRow project result) here
            <> [ E.form
                   [A.customAttribute "method" "post", A.action (Common.runCommentsLink project key)]
                   [ hiddenField F.resultField (commitIdText (resultOf result))
                   , E.div [] [areaField F.bodyField "General feedback on this result" "" "Kept with this exact result. It does not change the work by itself: to have it changed, send it back with a correction." "" [A.required]]
                   , E.button [submitType, classes "outline"] [E.text "Add feedback"]
                   ]
               ]
            <> ( if L.null earlier
                   then []
                   else E.h3 [] [E.text "On earlier results of this Work Unit"] : fmap (commentRow project result) earlier
               )
        )
    ]

{- | Trying the result: the artifact its verification built, by digest, and
the exact source; delivering either locally once a person accepted it.
-}
trySection :: ProjectId -> ReviewContext -> Result -> [Child grandparent]
trySection project context result =
  let
    key = DB.entityKey (resultRun result)
    done = WorkUnit.workUnitColumn (DB.entity (resultUnit result)) == Done
    deliverable = resultCurrent result && done
  in
    [ E.div [classes "section"] [E.h2 [] [E.text "Try the result and deliver it"]]
    , E.div
        [classes "panel"]
        ( [ case contextArtifact context of
              Just artifact ->
                E.div
                  []
                  [ summaryRow "Artifact" (Eng.artifactName artifact <> " \183 " <> number (Eng.artifactSize artifact) <> " bytes")
                  , E.p [classes "small"] [E.text ("Built by the project's own build in the clean verifier of this result, after every check passed. SHA-256 " <> Eng.artifactSha256 artifact <> ". Download it from Evidence below and run it yourself; Lockstep never runs it on this computer.")]
                  ]
              Nothing -> E.p [classes "small"] [E.text "This result has no artifact: its Contract names none, or no verification of it kept one. Ask for one in a correction (the file the project's build makes), and the next verification keeps it."]
          , summaryRow "Exact source" ("commit " <> commitIdText (resultOf result))
          , summaryRow
              "Status"
              ( case (resultCurrent result, done) of
                  (True, True) -> "Accepted by a person (Done): it can be delivered"
                  (True, False) -> "Accepted technically, waiting for a person's decision: accept it to deliver it"
                  _ -> "Historical: only a Work Unit's current, accepted result is delivered"
              )
          ]
            <> [ E.form
                   [A.customAttribute "method" "post", A.action (Common.runDeliveriesLink project key)]
                   [ hiddenField F.resultField (commitIdText (resultOf result))
                   , E.div
                       []
                       [ selectField
                           F.deliveryKindField
                           "Deliver"
                           (deliveryKindText SourceArchive)
                           [ Option (deliveryKindText SourceArchive) (deliveryKindLabel SourceArchive <> " (.tar.gz of the commit's files, exactly as committed)") True
                           , Option (deliveryKindText VerifiedArtifact) (deliveryKindLabel VerifiedArtifact) (isJust (contextArtifact context))
                           ]
                           "Prepared for this exact result, then downloaded by your browser to the folder you choose, again if it did not arrive, while this result is the one accepted. Nothing is pushed, merged, published or deployed, nothing is run, and your checkout is not touched."
                           []
                       ]
                   , E.button [submitType, classes "primary"] [E.text "Prepare the delivery"]
                   ]
               | deliverable
               ]
            <> (if L.null (contextDeliveries context) then [] else E.h3 [] [E.text "Deliveries"] : fmap (deliveryRow project) (contextDeliveries context))
        )
    ]

deliveryRow :: ProjectId -> DB.Entity Delivery -> Child grandparent
deliveryRow project entity =
  let
    d = DB.entity entity
    when' = T.pack . Time.formatTime Time.defaultTimeLocale "%Y-%m-%d %H:%M UTC"
  in
    E.div
      [classes "listrow"]
      [ E.div
          []
          [ E.strong [] [E.text (deliveryKindLabel (deliveryKind d) <> " \183 " <> deliveryName d)]
          , E.div
              [classes "small"]
              [ E.text
                  ( "result "
                      <> short (deliveryResult d)
                      <> case deliveryOfferedAt d of
                        Just at ->
                          " \183 offered to your browser "
                            <> maybe "" (\n -> number n <> (if n == 1 then " time" else " times") <> ", last ") (deliveryOffers d)
                            <> when' at
                            <> maybe "" (" \183 SHA-256 " <>) (deliverySha256 d)
                            <> maybe "" (\b -> " \183 " <> number b <> " bytes") (deliveryBytes d)
                            <> maybe
                              ". Lockstep cannot know whether it arrived in full: compare the file's SHA-256, and download it again if it did not."
                              (\r -> " \183 you said you received it " <> when' r)
                              (deliveryReceivedAt d)
                        Nothing -> " \183 prepared, not offered yet"
                      <> maybe "" (" \183 last attempt refused: " <>) (deliveryFailure d)
                  )
              ]
          ]
      , E.div
          []
          [ E.a [classes "outline", A.href (Common.deliveryLink project (DB.entityKey entity))] [E.text (if isJust (deliveryOfferedAt d) then "Download again" else "Download")]
          , if isJust (deliveryOfferedAt d) && isNothing (deliveryReceivedAt d)
              then postForm (Common.deliveryReceivedLink project (DB.entityKey entity)) [E.button [submitType, classes "outline"] [E.text "I received it in full"]]
              else E.noElement
          ]
      ]

-- | One changed file of the result: its diff with the feedback on its lines, its exact source, and the person's mark.
filePage :: ProjectId -> Result -> FileView -> Maybe (Bool, T.Text) -> [Child grandparent]
filePage project result view message =
  let
    key = DB.entityKey (resultRun result)
    change = fileChange view
    state = markState (resultOf result) change (resultMarks result)
    -- Placed on lines only when made on this exact result: an earlier result's (even the same run's) lines are not these.
    onFile = L.filter (\c -> commentPath (DB.entity c) == Just (changePath change)) (resultComments result)
    (mine, older) = L.partition ((== resultOf result) . commentResult . DB.entity) onFile
    onLine side line = [c | c <- mine, commentSide (DB.entity c) == Just side, fmap fromIntegral (commentLine (DB.entity c)) == Just line]
    unplaced = [c | c <- mine, isNothing (commentLine (DB.entity c))]
    shownFields = [hiddenField F.resultField (commitIdText (resultOf result)), hiddenField F.fileIdentityField (fileIdentity change)]
  in
    [ E.div
        [classes "run-top"]
        [ E.h2 [] [E.text (changePath change)]
        , E.a [classes "outline", A.href (Common.runLink project key)] [E.text "Back to the result"]
        ]
    , maybe E.noElement (\(bad, text) -> E.div [classes (if bad then "feedback error" else "feedback")] [E.text text]) message
    , E.div
        [classes "panel"]
        [ identity result
        , summaryRow "Change" (changeKindLabel change <> maybe "" (" from " <>) (changeOldPath change) <> countsText change)
        , summaryRow "Mode" (changeOldMode change <> " \8594 " <> changeNewMode change)
        , summaryRow "Your review" (markText state)
        , postForm
            (Common.runMarkLink project key (fileIndex view))
            (shownFields <> [E.button [submitType, classes "outline"] [E.text (if state == MarkedHere then "Take back my review mark" else "Mark this file reviewed")]])
        ]
    , E.div [classes "section"] [E.h2 [] [E.text "Diff"]]
    , E.div
        [classes "panel diffview"]
        ( if changeBinary change
            then [E.p [classes "small"] [E.text "Git compares this file as binary, so there are no lines to show."]]
            else
              fmap (hunkView project result onLine) (fileHunks view)
                <> [E.p [classes "small"] [E.text ("The diff is longer than " <> number blobLimit <> " bytes; it was cut here.")] | fileCut view]
        )
    , E.div [classes "section"] [E.h2 [] [E.text "Feedback on a line"]]
    , E.div
        [classes "panel"]
        ( fmap (commentRow project result) unplaced
            <> [ E.form
                   [A.customAttribute "method" "post", A.action (Common.runCommentsLink project key)]
                   ( shownFields
                       <> [ hiddenField F.fileField (number (fileIndex view))
                          , E.div
                              [classes "setting-fields"]
                              [ selectField F.sideField "Side" (sideText NewSide) [Option (sideText NewSide) "As it is in the result" True, Option (sideText OldSide) "As it was at the basis" True] "" []
                              , textField F.lineField "Line" "" "The line's number on that side, as the diff and the source show it." "" [A.required]
                              ]
                          , E.div [] [areaField F.bodyField "Feedback" "" "Kept with this exact line of this exact result." "" [A.required]]
                          , E.button [submitType, classes "outline"] [E.text "Add feedback"]
                          ]
                   )
               ]
            <> ( if L.null older
                   then []
                   else E.h3 [] [E.text "On earlier results of this file (historical: their lines are not placed here)"] : fmap (commentRow project result) older
               )
        )
    , E.div [classes "section"] [E.h2 [] [E.text "Source"]]
    , E.div
        [classes "panel"]
        [ sourceView "As it is in the result" (fileNew view)
        , sourceView "As it was at the basis" (fileOld view)
        ]
    ]

hunkView :: ProjectId -> Result -> (Side -> Int -> [DB.Entity ReviewComment]) -> Hunk -> Child grandparent
hunkView project result onLine hunk =
  E.div
    [classes "hunk"]
    ( E.div [classes "hunk-header"] [E.text (hunkHeader hunk)]
        : L.concatMap line (hunkLines hunk)
    )
 where
  line l =
    let
      kind =
        case diffKind l of
          AddedLine -> "dl add"
          RemovedLine -> "dl del"
          ContextLine -> "dl ctx"
      sign =
        case diffKind l of
          AddedLine -> "+"
          RemovedLine -> "\8722"
          ContextLine -> " "
      -- Feedback on either side's number of this line: a context line has both.
      comments = maybe [] (onLine NewSide) (diffNew l) <> maybe [] (onLine OldSide) (diffOld l)
    in
      E.div
        [classes kind]
        [ E.span [classes "ln"] [E.text (maybe "" number (diffOld l))]
        , E.span [classes "ln"] [E.text (maybe "" number (diffNew l))]
        , E.code [] [E.text (sign <> " " <> diffText l)]
        ]
        : fmap (commentRow project result) comments

sourceView :: T.Text -> Either T.Text Blob -> Child grandparent
sourceView label blob =
  E.details
    []
    [ E.summary [] [E.text label]
    , case blob of
        Left reason -> E.p [classes "small"] [E.text reason]
        Right (BinaryBlob size) -> E.p [classes "small"] [E.text ("Binary, " <> number size <> " bytes: it is not shown as text.")]
        Right (LargeBlob size) -> E.p [classes "small"] [E.text (number size <> " bytes: larger than Lockstep shows (" <> number blobLimit <> " bytes).")]
        Right (TextBlob text) ->
          E.pre
            [classes "source"]
            [E.text (T.unlines [T.justifyRight 6 ' ' (number n) <> "  " <> l | (n, l) <- L.zip [1 :: Int ..] (T.lines text)])]
    ]

{- | The project's results waiting for a person, to look at in turn and accept
together: each listed by its exact result, the group confirmed explicitly.
-}
groupPage :: ProjectId -> [(DB.Entity WorkUnit.WorkUnit, DB.Entity Eng.Run)] -> Maybe (Bool, T.Text) -> [Child grandparent]
groupPage project waiting message =
  [ E.div [classes "run-top"] [E.h2 [] [E.text "Review together"], E.a [classes "outline", A.href (Common.projectReviewLink project)] [E.text "Back to Review & delivery"]]
  , maybe E.noElement (\(bad, text) -> E.div [classes (if bad then "feedback error" else "feedback")] [E.text text]) message
  , if L.null waiting
      then E.div [classes "panel setup-no-work"] [E.p [] [E.text "No result is waiting for you."]]
      else
        E.form
          [A.customAttribute "method" "post", A.action (Common.groupAcceptLink project)]
          [ E.div
              [classes "panel subpage"]
              ( E.p [classes "small"] [E.text "Each result was verified in a clean verifier and approved by the independent Reviewer. Open each to look at it; accepting moves every chosen Work Unit to Done, or none if any of them changed since this page was shown."]
                  : [ E.div
                        [classes "listrow"]
                        [ E.label
                            []
                            [ E.input [A.type_ HTML.InputCheckbox, A.name F.decidedField, valueText (identityText (DB.entityKey r) <> ":" <> maybe "" commitIdText (Eng.runAccepted (DB.entity r))), A.checked]
                            , E.strong [] [E.text (" " <> WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity u)))]
                            , E.span [classes "small"] [E.text (" \183 result " <> maybe "" commitIdText (Eng.runAccepted (DB.entity r)))]
                            ]
                        , E.a [classes "outline", A.href (Common.runLink project (DB.entityKey r))] [E.text "Open"]
                        ]
                    | (u, r) <- waiting
                    ]
              )
          , E.label [classes "setup-choice"] [E.input [A.type_ HTML.InputCheckbox, A.name F.confirmField, valueText "on", A.required], E.span [] [E.strong [] [E.text "I looked at the results listed above and accept the chosen ones as Done."]]]
          , E.button [submitType, classes "primary"] [E.text "Accept the chosen results"]
          ]
  ]
