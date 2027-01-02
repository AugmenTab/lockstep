{-# LANGUAGE OverloadedStrings #-}

{- | The pages' engineering parts: the Engineer's run on a project's
Overview (Start, the stage, how long it has run, what the running role is
doing, Pause, Stop, and the person's answer to resume), the Review &
delivery tab (every run's evidence: Contract revisions, invocations, checks,
the change, generated files and the artifact; accepting the result or
correcting it), and the provider and model sections of Settings.

Nothing here invents activity: every line is read from the records the
Supervisor wrote, or from what the provider printed.
-}
module Lockstep.Components.Engineering
  ( runPanel
  , questionPanels
  , reviewTab
  , providerSettings
  , providerSettingsWithMessage
  , modelSettings
  , roleModelRows
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Types qualified as HTML
import Brigid.Types qualified as B
import Data.Char (isAlphaNum)
import Data.List qualified as L
import Data.Maybe (isJust, isNothing)
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Capacity (EngineerState (..))
import Lockstep.Components.Attributes (buttonType, classes, elementId, hx, idSelector, submitType)
import Lockstep.Components.Capacity (decisionText, roleFields, skippedText, stopButton)
import Lockstep.Components.Common (Choice (..), Option (..), areaField, checkList, feedback, hiddenField, pill, postForm, selectField, summaryRow, textField)
import Lockstep.Components.Review (ReviewContext, reviewSections)
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as Eng
import Lockstep.Data.Notice (episodeText)
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.Roles (Contract (..))
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.Provider (Ending (..))
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Engineering
  ( AcceptanceCase (..)
  , ContractTest (..)
  , Effort
  , Model
  , Requirement (..)
  , Stage (..)
  , Supersession (..)
  , effortText
  , modelText
  , obligationIdText
  , polarityText
  , roleLabel
  , stageActive
  , stageLabel
  , usageTotal
  )
import Lockstep.Kernel.Engineering qualified as Obligation
import Lockstep.Kernel.GitBasis (CommitId, commitIdText)
import Lockstep.Kernel.Identity (ProjectId, identityText)
import Lockstep.Kernel.Provider (AuthKind (..), Provider (..), authKindLabel, authSupported, providerLabel)
import Lockstep.Kernel.Queue (Column (..))
import Lockstep.Kernel.Schedule qualified as Schedule
import Lockstep.Projects (ProjectView (..))
import Lockstep.ProviderAccount (Account (..), Check (..), SignedIn (..))
import Lockstep.Routes.Common (EngineeringAction (..), ProviderAction (..), SettingsSection (..), WorkDecision (..))
import Lockstep.Routes.Common qualified as Common
import Lockstep.Runs (Activity (..), RunEvidence (..), RunSummary (..))
import Lockstep.WorkQueue (Queue (..), nextEligible)

type Child grandparent = E.ChildHTML E.Division grandparent

projectKey :: ProjectView -> ProjectId
projectKey =
  DB.entityKey . viewProject

ready :: ProjectView -> Bool
ready view =
  Repository.repositorySetup (DB.entity (viewRepository view)) == Repository.SetupReady

unitTitle :: Queue -> DB.Entity Eng.Run -> T.Text
unitTitle queue r =
  maybe
    "A removed Work Unit"
    (WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity)
    (L.find ((== Eng.runUnitId (DB.entity r)) . DB.entityKey) (queueUnits queue))

-- | Seconds as "1h 02m", "4m 05s" or "12s".
duration :: Time.NominalDiffTime -> T.Text
duration span' =
  let
    total = max 0 (floor span' :: Int)
    (hours, rest) = total `divMod` 3600
    (minutes, seconds) = rest `divMod` 60
    two n = T.justifyRight 2 '0' (T.pack (show n))
  in
    case () of
      _
        | hours > 0 -> T.pack (show hours) <> "h " <> two minutes <> "m"
        | minutes > 0 -> T.pack (show minutes) <> "m " <> two seconds <> "s"
        | otherwise -> T.pack (show seconds) <> "s"

number :: Integral a => a -> T.Text
number n =
  T.pack (show (toInteger n))

-- The run on the Overview --------------------------------------------------------

{- | The Engineer: its run, what it does next or why it waits, and its
controls. While a run works, or the Engineer is running and may take work,
the panel asks the server again every two seconds and replaces itself; the
questions it asks are in panels of their own ('questionPanels') that never
do, so nothing the person types is lost.
-}
runPanel :: Maybe EngineerState -> ProjectView -> Child grandparent
runPanel state view =
  E.div
    ([classes "panel run", A.id (elementId 'e' "ngineer-run")] <> polling)
    ( [E.div [classes "run-top"] [E.span [classes "label"] [E.text "Engineer activity"], stagePill]]
        <> body
        <> questionsNotice
        <> controls
    )
 where
  current = viewRun view
  stage = fmap (Eng.runStage . DB.entity . summaryRun) current
  working = maybe False stageActive stage
  intent = Engineer.engineerIntent (DB.entity (viewEngineer view))
  questionsNotice =
    case waitingRuns state view of
      [] -> []
      waiting ->
        [ E.p
            [classes "setup-error"]
            [ E.text (number (L.length waiting) <> (if L.length waiting == 1 then " Work Unit needs" else " Work Units need") <> " your answer. ")
            , E.a [A.href (Common.projectLink (projectKey view))] [E.text "Show the questions"]
            ]
        ]
  controls =
    [ summaryRow "Engineer" (Schedule.intentLabel intent)
    , if stage == Just Accepting
        then E.p [classes "small"] [E.text "Acceptance finishes recording this result. Stop prevents the next claim."]
        else E.noElement
    , maybe E.noElement (summaryRow "Now" . decisionText) state
    , E.div [] (fmap (\t -> E.p [classes "small"] [E.text t]) (maybe [] skippedText state))
    , if intent == Schedule.Idle && not (ready view)
        then E.p [classes "small"] [E.text "The repository must be ready before the Engineer can start."]
        else if working then stopButton (projectKey view) else E.noElement
    ]
  polling =
    if working || intent == Schedule.Running
      then
        [ hx "get" (Common.linkText (Common.projectLink (projectKey view)))
        , hx "trigger" "every 2s"
        , hx "select" "#engineer-run"
        , hx "swap" "outerHTML"
        ]
      else []
  stagePill =
    case stage of
      Nothing -> pill "paused" (Schedule.intentLabel intent)
      Just s
        | stageActive s -> pill "working" (stageLabel s)
        | s == Attention -> pill "attention" (stageLabel s)
        | s == Accepted -> pill "done" (stageLabel s)
        | otherwise -> pill "paused" (stageLabel s)
  body =
    case current of
      Just summary | working -> workingBody view summary
      _ -> idleBody view current

-- | The project's runs waiting for a person's answer.
waitingRuns :: Maybe EngineerState -> ProjectView -> [DB.Entity Eng.Run]
waitingRuns state view =
  L.filter
    ((== Attention) . Eng.runStage . DB.entity)
    (maybe (maybe [] (pure . summaryRun) (viewRun view)) stateRuns state)

-- | Each question, with the run it is about and the forms that answer it.
questionPanels :: Maybe EngineerState -> ProjectView -> [Child grandparent]
questionPanels state view =
  fmap
    ( \r ->
        E.div
          [classes "panel run"]
          ( E.div [classes "run-top"] [E.span [classes "label"] [E.text "Question"], pill "attention" (stageLabel Attention)]
              : waitingBody view r
          )
    )
    (waitingRuns state view)

allowanceText :: Eng.Run -> T.Text
allowanceText run =
  number (Eng.allowanceUsedTokens run)
    <> " of "
    <> number (Eng.runLimitTokens run)
    <> case Eng.runAllowanceUsed run of
      Nothing -> " tokens including cached reads (legacy)"
      Just _ -> " tokens excluding cached reads · " <> number (Eng.runTokens run) <> " reported over the full run"

workingBody :: ProjectView -> RunSummary -> [Child grandparent]
workingBody view summary =
  let
    r = summaryRun summary
    run = DB.entity r
    now = summaryNow summary
  in
    [ E.h2 [] [E.text (unitTitle (viewQueue view) r)]
    , summaryRow "Stage" (stageLabel (Eng.runStage run) <> " for " <> duration (Time.diffUTCTime now (Eng.runStageSince run)))
    , summaryRow "Running for" (duration (Time.diffUTCTime now (DB.entityInsertedAt r)))
    , summaryRow "Run allowance" (allowanceText run)
    , summaryRow "Implementer attempts" (number (Eng.runAttempts run) <> " of " <> number (Eng.runLimitAttempts run))
    , E.div [] (fmap (uncurry summaryRow) (modelRows run))
    , if T.null (Eng.runWaiting run) then E.noElement else summaryRow "Waiting" (Eng.runWaiting run)
    , activityList (summaryActivity summary)
    , if Eng.runStopRequested run || Eng.runPauseRequested run
        then E.p [classes "small"] [E.text (if Eng.runStopRequested run then "Stop requested. Waiting for termination." else "Pausing once what it is doing now ends\8230")]
        else E.noElement
    , E.div [classes "actions"] [E.a [classes "outline", A.href (Common.runLink (projectKey view) (DB.entityKey r))] [E.text "Evidence so far"]]
    ]

{- | The model of each activity, as the run started with it: its fixed role
configurations, or for a run older than them, the one model it recorded.
-}
modelRows :: Eng.Run -> [(T.Text, T.Text)]
modelRows run =
  roleModelRows (Eng.runRoles run) (Eng.runModel run) (Eng.runEffort run)

roleModelRows :: Maybe [S.RoleConfig] -> Model -> Maybe Effort -> [(T.Text, T.Text)]
roleModelRows fixed recorded recordedEffort =
  case fixed of
    Just roles -> fmap (\c -> (roleLabel (S.configRole c) <> " model", described (S.configModel c) (S.configEffort c))) roles
    Nothing -> [("Model", described recorded recordedEffort)]
 where
  described model effort = modelText model <> maybe "" ((" \183 effort " <>) . effortText) effort

activityList :: Maybe Activity -> Child grandparent
activityList found =
  case found of
    Nothing -> E.p [classes "small"] [E.text "No role is working this moment: the Supervisor is collecting, checking or recording."]
    Just activity ->
      E.div
        [classes "activity"]
        [ E.span [classes "label"] [E.text (roleLabel (activityRole activity) <> maybe "" (\t -> " \183 " <> number t <> " tokens so far") (activityTokens activity))]
        , if L.null (activitySteps activity)
            then E.p [classes "small"] [E.text "Starting\8230"]
            else E.ul [classes "activity-steps"] (fmap (\s -> E.li [] [E.text s]) (activitySteps activity))
        ]

waitingBody :: ProjectView -> DB.Entity Eng.Run -> [Child grandparent]
waitingBody view r =
  let
    run = DB.entity r
    -- Unknown usage stays unknown: only the person's explicit authorization lets the run spend again (R2-B6).
    intentRevision = number (Engineer.engineerIntentRevision (DB.entity (viewEngineer view)))
    renewal =
      [ E.div
          []
          [ checkList
              F.renewUsageField
              [ Choice
                  { choiceValue = "on"
                  , choiceTitle = "Authorize a new allowance although some usage is unknown"
                  , choiceHint = "An invocation ended without the provider reporting all it used, so what remains of the allowance cannot be established. Without this, nothing more is sent to the model."
                  , choiceSelected = False
                  , choiceAvailable = True
                  }
              ]
          ]
      | Eng.runUsageUnknown run
      ]
  in
    [ E.h2 [] [E.text (unitTitle (viewQueue view) r)]
    , E.p [classes "setup-error", A.customAttribute "role" "alert"] [E.text (Eng.runMessage run)]
    , summaryRow "Will continue at" (maybe "Planning" stageLabel (Eng.runResumeStage run))
    , summaryRow "Run allowance" (allowanceText run)
    , case Eng.runPendingRevision run of
        Nothing -> E.noElement
        Just revision ->
          postForm
            (Common.engineeringLink (projectKey view) ApproveAction)
            -- The exact run and revision shown: a stale page approves nothing (R2-B8).
            ( [ hiddenField F.runField (identityText (DB.entityKey r))
              , hiddenField F.episodeField (episodeText (Eng.runStageSince run))
              , hiddenField F.revisionField intentRevision
              , hiddenField F.contractRevisionField (number revision)
              , E.p [classes "small"] [E.text ("Contract revision " <> number revision <> " changes what was agreed (see the evidence). Approve it to let it bind, or answer below to have it revised again.")]
              ]
                <> renewal
                <> [E.button [submitType, classes "primary"] [E.text ("Approve revision " <> number revision <> " and resume")]]
            )
    , postForm
        (Common.engineeringLink (projectKey view) ResumeAction)
        ( [hiddenField F.revisionField intentRevision, hiddenField F.runField (identityText (DB.entityKey r)), hiddenField F.episodeField (episodeText (Eng.runStageSince run)), E.div [] [areaField F.answerField "Your answer" "" (if isJust (Eng.runPendingAttempt run) then "Resume retries verification of the saved candidate. It keeps the original token limit, tokens used and attempts already charged." else "Told to the next role. Resuming gives the run a fresh allowance of attempts and tokens.") "" []]]
            <> renewal
            <> [E.button [submitType, classes "primary"] [E.text "Answer and resume"]]
        )
    , E.div
        [classes "actions"]
        [ postForm (Common.engineeringLink (projectKey view) StopRunAction) [hiddenField F.episodeField (episodeText (Eng.runStageSince run)), hiddenField F.runField (identityText (DB.entityKey r)), E.button [submitType, classes "outline"] [E.text "Stop this run"]]
        , E.a [classes "outline", A.href (Common.runLink (projectKey view) (DB.entityKey r))] [E.text "See the evidence"]
        ]
    ]

idleBody :: ProjectView -> Maybe RunSummary -> [Child grandparent]
idleBody view latest =
  let
    queue = viewQueue view
    eligible = nextEligible queue >>= \key -> L.find ((== key) . DB.entityKey) (queueUnits queue)
    last' =
      case latest of
        Nothing -> [E.h2 [] [E.text "No engineering has run"]]
        Just summary ->
          let
            r = summaryRun summary
          in
            [ E.h2 [] [E.text ("Last run: " <> unitTitle queue r)]
            , E.p [classes "small"] [E.text (Eng.runMessage (DB.entity r))]
            , E.a [classes "small", A.href (Common.runLink (projectKey view) (DB.entityKey r))] [E.text "See its evidence"]
            ]
  in
    last'
      <> [ E.div
             [classes "next-summary"]
             [ E.span [classes "label"] [E.text "Next eligible work"]
             , E.strong [] [E.text (maybe "None available" (WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity) eligible)]
             ]
         , case eligible of
             Just _ -> E.noElement
             Nothing -> E.p [classes "small"] [E.text "Move a Work Unit to Ready, with its prerequisites done, for the Engineer to take it."]
         ]

-- Review & delivery --------------------------------------------------------------

{- | The project's runs, and one run's evidence: the newest unless another
was chosen.
-}
reviewTab :: ProjectView -> [RunSummary] -> Maybe RunEvidence -> ReviewContext -> [Child grandparent]
reviewTab view runs chosen context =
  [ E.div
      [classes "section first-section"]
      [E.h2 [] [E.text "Runs"], E.span [] [E.text (number (L.length runs) <> " runs")]]
  , if L.null runs
      then E.div [classes "panel setup-no-work"] [E.p [] [E.text "Nothing has been engineered yet. Start the Engineer from the Overview."]]
      else E.div [classes "panel subpage"] (fmap runRow runs)
  ]
    <> maybe [] (evidence view context) chosen
 where
  runRow summary =
    let
      r = summaryRun summary
      run = DB.entity r
    in
      E.div
        [classes "listrow"]
        [ E.div
            []
            [ E.strong [] [E.text (unitTitle (viewQueue view) r)]
            , E.div [classes "small"] [E.text (stageLabel (Eng.runStage run) <> " \183 " <> number (Eng.runTokens run) <> " tokens \183 started " <> T.pack (Time.formatTime Time.defaultTimeLocale "%Y-%m-%d %H:%M UTC" (DB.entityInsertedAt r)))]
            ]
        , E.a [classes "outline", A.href (Common.runLink (projectKey view) (DB.entityKey r))] [E.text "Evidence"]
        ]

evidence :: ProjectView -> ReviewContext -> RunEvidence -> [Child grandparent]
evidence view context found =
  let
    summary = evidenceSummary found
    r = summaryRun summary
    key = DB.entityKey r
    run = DB.entity r
    unit = L.find ((== Eng.runUnitId run) . DB.entityKey) (queueUnits (viewQueue view))
    column = fmap (WorkUnit.workUnitColumn . DB.entity) unit
  in
    [ E.div
        [classes "section", A.id (elementId 'e' "vidence")]
        [ E.h2 [] [E.text ("Evidence: " <> unitTitle (viewQueue view) r)]
        , E.a [classes "outline", A.href (Common.reviewTalkLink (projectKey view) key)] [E.text "Discuss this result"]
        ]
    , E.div
        [classes "panel"]
        [ summaryRow "Stage" (stageLabel (Eng.runStage run))
        , if stageActive (Eng.runStage run) then stopButton (projectKey view) else E.noElement
        , summaryRow "Message" (Eng.runMessage run)
        , summaryRow "Basis" (T.take 12 (commitIdText (Eng.runBasis run)))
        , summaryRow "Candidate" (maybe "None yet" (T.take 12 . commitIdText) (Eng.runCandidate run))
        , summaryRow "Result revision" (maybe "Not accepted" (\c -> commitIdText c <> " on lockstep/development") (Eng.runAccepted run))
        , summaryRow "Run allowance" (allowanceText run)
        , -- Each activity's model as the run started with it: a run routed to Codex says Codex's model.
          E.div [] (fmap (uncurry summaryRow) (modelRows run))
        , case (evidenceArtifact found, Eng.runArtifact run) of
            -- Kept only once every check passed on the candidate, bound to that verification by its digest.
            (Just artifact, _) ->
              E.div
                [classes "setup-summary-row"]
                [ E.span [] [E.text "Artifact"]
                , E.a [A.href (Common.runArtifactLink (projectKey view) key)] [E.text ("Download " <> Eng.artifactName artifact)]
                , E.span [classes "small"] [E.text (" SHA-256 " <> Eng.artifactSha256 artifact <> " \183 attempt " <> number (Eng.artifactAttempt artifact) <> " \183 Contract revision " <> number (Eng.artifactContract artifact))]
                ]
            (Nothing, Just name) -> summaryRow "Artifact" (name <> " was built before artifacts were bound to their verification, so it is not offered for download.")
            (Nothing, Nothing) -> E.noElement
        , case (column, Eng.runStage run, Eng.runAccepted run) of
            (Just InReview, Accepted, Just result) -> decisionForms unit key result
            _ -> E.noElement
        ]
    ]
      <> reviewSections (projectKey view) context
      <> [ E.div [classes "section"] [E.h2 [] [E.text "Evidence"]]
         , E.div [classes "section"] [E.h2 [] [E.text "Contract"], E.span [] [E.text (number (L.length (evidenceContracts found)) <> " revisions")]]
         , E.div [classes "panel subpage"] (fmap contractRevision (evidenceContracts found))
         , E.div [classes "section"] [E.h2 [] [E.text "Checks in the clean verifier"]]
         , E.div [classes "panel subpage"] (if L.null (evidenceChecks found) then [E.p [classes "small"] [E.text "No checks have run."]] else fmap checkRow (evidenceChecks found))
         , E.div [classes "section"] [E.h2 [] [E.text "Generated files"]]
         , E.div
             [classes "panel"]
             [ if T.null (T.strip (Eng.runOutputs run))
                 then E.p [classes "small"] [E.text "The checks left no files that Git ignores."]
                 else E.pre [] [E.text (Eng.runOutputs run)]
             , E.p [classes "small"] [E.text "Generated files are never committed; they are listed so you can see what the checks produced."]
             ]
         , E.div [classes "section"] [E.h2 [] [E.text "Change"]]
         , E.div
             [classes "panel"]
             [ maybe
                 (E.p [classes "small"] [E.text "No candidate yet."])
                 (\d -> E.details [] [E.summary [] [E.text "The whole diff, basis to candidate"], E.pre [classes "diff"] [E.text d]])
                 (evidenceDiff found)
             ]
         , E.div [classes "section"] [E.h2 [] [E.text "Provider invocations"]]
         , E.div [classes "panel subpage"] (fmap invocationRow (evidenceInvocations found))
         ]

{- | Accept or correct this run's result: each form names the run and the
result revision it was shown, so a decision about an older page is refused.
-}
decisionForms :: Maybe (DB.Entity WorkUnit.WorkUnit) -> Eng.RunId -> CommitId -> Child grandparent
decisionForms found run result =
  case found of
    Nothing -> E.noElement
    Just unit ->
      let
        bound =
          [ hiddenField F.runField (identityText run)
          , hiddenField F.resultField (commitIdText result)
          ]
      in
        E.div
          [classes "decision"]
          [ E.p [] [E.text "The Supervisor accepted this result technically: every check passed in the clean verifier and the Reviewer approved it. Accept it, or say what must change."]
          , postForm (Common.workDecisionLink (DB.entityKey unit) AcceptDecision) (bound <> [E.button [submitType, classes "primary"] [E.text "Accept: move to Done"]])
          , postForm
              (Common.workDecisionLink (DB.entityKey unit) CorrectDecision)
              ( bound
                  <> [ E.div [] [areaField F.correctionField "What must change" "" "Added to the Work Unit, which goes back to Ready to be engineered again on this result. Work that depends on it goes back to Ready too." "" [A.required]]
                     , E.button [submitType, classes "outline"] [E.text "Send back with this correction"]
                     ]
              )
          ]

contractRevision :: Eng.ContractRevision -> Child grandparent
contractRevision revision =
  let
    contract = Eng.contractBody revision
  in
    E.details
      []
      [ E.summary [] [E.text ("Revision " <> number (Eng.contractRevision revision) <> ": " <> contractSummary contract)]
      , if T.null (Eng.contractReason revision) then E.noElement else E.p [classes "small"] [E.text ("Why it was revised: " <> Eng.contractReason revision)]
      , listed "Requirements" [obligationIdText (requirementId r) <> (if requirementBehavior r then " (behavior)" else "") <> ": " <> requirementText r | r <- contractRequirements contract]
      , listed "Acceptance cases" [obligationIdText (caseId c) <> " (" <> polarityText (casePolarity c) <> "): " <> caseText c | c <- contractCases contract]
      , listed "Scope" (contractScope contract)
      , listed "Checks" [Obligation.checkName c <> ": " <> Obligation.checkCommand c | c <- contractChecks contract]
      , listed "Protected tests" (fmap testPath (contractTests contract))
      , listed "Supersessions" [supersededName s <> ": " <> supersededJustification s | s <- contractSupersessions contract]
      , maybe E.noElement (\a -> E.p [classes "small"] [E.text ("Artifact: " <> a)]) (contractArtifact contract)
      ]

listed :: T.Text -> [T.Text] -> E.ChildHTML E.Details grandparent
listed label items =
  if L.null items
    then E.noElement
    else E.div [] [E.span [classes "label"] [E.text label], E.ul [] (fmap (\i -> E.li [] [E.text i]) items)]

checkRow :: Eng.CheckResult -> Child grandparent
checkRow check =
  E.details
    []
    [ E.summary
        []
        [ pill (if Eng.checkOutcome check == Eng.CheckPassed then "done" else "attention") (Eng.checkOutcomeText (Eng.checkOutcome check))
        , E.text (" " <> Eng.checkName check <> " \183 attempt " <> number (Eng.checkAttempt check) <> " \183 exit " <> maybe "none" number (Eng.checkExit check) <> " \183 " <> number (Eng.checkMillis check) <> " ms")
        ]
    , E.pre [] [E.text ("$ " <> Eng.checkCommand check)]
    , if T.null (Eng.checkStdout check) then E.noElement else E.pre [] [E.text (Eng.checkStdout check)]
    , if T.null (Eng.checkStderr check) then E.noElement else E.pre [classes "stderr"] [E.text (Eng.checkStderr check)]
    ]

invocationRow :: Eng.Invocation -> Child grandparent
invocationRow invocation =
  E.details
    []
    [ E.summary
        []
        [ pill (if Eng.invocationOutcome invocation == Eng.OutcomeAnswered then "done" else "attention") (Eng.invocationOutcomeText (Eng.invocationOutcome invocation))
        , E.text
            ( " "
                <> roleLabel (Eng.invocationRole invocation)
                <> " \183 attempt "
                <> number (Eng.invocationAttempt invocation)
                <> maybe "" (\c -> " \183 Contract revision " <> number c) (Eng.invocationContract invocation)
                <> " \183 "
                <> modelText (Eng.invocationModel invocation)
                <> maybe "" ((\u -> " \183 " <> number u <> " tokens") . usageTotal) (Eng.invocationUsage invocation)
            )
        ]
    , if T.null (Eng.invocationDetail invocation) then E.noElement else E.p [classes "small"] [E.text (Eng.invocationDetail invocation)]
    , maybe
        E.noElement
        (\given -> E.div [] [E.span [classes "label"] [E.text "Given below its fixed instructions (Skills and guidance)"], E.pre [] [E.text given]])
        (Eng.invocationInstructions invocation)
    , maybe E.noElement (\a -> E.pre [] [E.text a]) (Eng.invocationAnswer invocation)
    ]

-- Settings -----------------------------------------------------------------------

{- | One provider account's sign-in: whether its CLI is signed in, and signing
in or out with the CLI's own flow, in the account's own runtime.
-}
providerSettings :: DB.Entity S.ProviderAccount -> Account -> [Child grandparent]
providerSettings = providerSettingsWithMessage Nothing

providerSettingsWithMessage :: Maybe (Bool, T.Text) -> DB.Entity S.ProviderAccount -> Account -> [Child grandparent]
providerSettingsWithMessage message entity account =
  [ E.div
      ([classes "panel", A.id (panelId "account"), hx "history" "false", hx "select-oob" ("#provider-gate-" <> S.accountName stored), hx "sync" "this:replace"] <> if anyRunning && not standingStill then polling (panelId "account") True else [hx "target" (idSelector (panelId "account")), hx "select" ("div" <> idSelector (panelId "account")), hx "swap" "outerHTML show:none"])
      ( [ E.div
            [classes "run-top"]
            [ E.h2 [] [E.text (S.accountLabel stored)]
            , pill (if S.accountConnected stored then "working" else "paused") (if S.accountConnected stored then "Connected" else "Not connected")
            ]
        , feedback "setting-result" message
        , summaryRow "Provider" (providerLabel provider <> " \183 " <> authKindLabel (S.accountAuth stored) <> " \183 short name " <> S.accountName stored)
        , E.p [classes "settings-intro"] [E.text intro]
        , E.div
            ([A.id (panelId "status")] <> polling (panelId "status") (running (accountStatus account) && standingStill))
            [ summaryRow "Last sign-in check" (signedInText (accountSignedIn account) (accountStatus account))
            , postForm (action CheckStatusAction) [E.button [submitType, classes "outline"] [E.text "Check again"]]
            ]
        ]
          <> ( case authSupported provider (S.accountAuth stored) of
                 Left reason -> [E.p [classes "small"] [E.text reason]]
                 Right () ->
                   [ E.h2 [] [E.text "Sign in"]
                   , E.p [classes "small"] [E.text signInHint]
                   , E.div
                       [classes "actions"]
                       [ postForm (action SignInAction) [E.button [submitType, classes "outline"] [E.text "Start signing in"]]
                       , postForm (action SignOutAction) [E.button [submitType, classes "outline"] [E.text "Sign out"]]
                       ]
                   ]
             )
          <> maybe [] signInBody (accountSignIn account)
      )
  ]
 where
  stored = DB.entity entity
  provider = S.accountProvider stored
  action = Common.providerActionLink (DB.entityKey entity)
  -- The main account keeps the names its panel always had.
  panelId part =
    if S.accountName stored == S.mainAccountName
      then elementId 'p' ("rovider-" <> T.unpack part)
      else elementId 'p' ("rovider-" <> T.unpack part <> "-" <> T.unpack (S.accountName stored))
  intro =
    case (provider, S.accountAuth stored) of
      (ClaudeCode, Subscription) -> "Claude Code, signed in with a Claude subscription. Its credentials stay in this account's own provider runtime; project code and other accounts never see them."
      (ClaudeCode, Metered) -> "Claude Code, signed in to the Claude Console: every invocation is paid for, and is sent only within the daily spending limit set below. Its credentials stay in this account's own provider runtime."
      (Codex, _) -> "Codex, signed in with a ChatGPT plan. Its credentials stay in this account's own provider runtime; project code and other accounts never see them."
  signInHint =
    case provider of
      ClaudeCode -> "Starts Claude Code's own sign-in. Open the sign-in page, sign in, and paste the code you are given here."
      Codex -> "Starts Codex's own device sign-in. Open the page it names, sign in with your ChatGPT account and enter the code it printed there; this page notices when it is done."
  running = maybe False ((== Nothing) . checkEnding)
  anyRunning = running (accountStatus account) || running (accountSignIn account)
  {- Once the CLI has printed its sign-in address the panel stands still, so
  what the person reads, selects or types (the link, Claude Code's code field,
  Codex's one-time code) is not replaced under them; only a running check's
  line is refreshed, and for Codex, which takes nothing here, one line saying
  whether its sign-in is still waiting.
  -}
  deviceCode check = L.find (\word -> T.length word `L.elem` [9, 10] && T.take 1 (T.drop 4 word) == "-" && T.all isAlphaNum (T.filter (/= '-') word) && T.count "-" word == 1) (T.words (checkOutput check))
  standingStill = maybe False (\check -> running (Just check) && isJust (signInAddress (checkOutput check)) && (provider /= Codex || isJust (deviceCode check))) (accountSignIn account)
  progressId = panelId "signin-progress"
  polling target refreshing =
    if refreshing
      then
        [ hx "target" "this"
        , hx "get" (Common.linkText (Common.settingsSectionLink Providers))
        , hx "trigger" "every 2s"
        , hx "select" (idSelector target)
        , hx "swap" "outerHTML"
        ]
      else []
  signInBody check =
    case (checkEnding check, signInAddress (checkOutput check)) of
      (Just _, _)
        | provider == Codex && S.accountAuthChange stored == Just (checkName check) && isNothing (S.accountAuthClosedAt stored) ->
            [ E.form
                [A.id progressId, A.customAttribute "method" "post", A.action (action CheckStatusAction), hx "post" (Common.linkText (action CheckStatusAction)), hx "trigger" "load delay:250ms"]
                [hiddenField F.signInField (checkName check), E.button [submitType] [E.text "Checking sign-in…"]]
            ]
      (Just ending, _) -> [E.p [classes "small", A.id progressId] [E.text ("This sign-in has ended: " <> endingText ending <> ". Press Check again above to see whether the account is signed in.")]]
      (Nothing, Nothing) -> [E.pre [classes "signin-output"] [E.text (if T.null (checkOutput check) then "Starting\8230" else checkOutput check)]]
      (Nothing, Just address) ->
        E.p [] [E.a [classes "primary", A.href (B.mkRawURL address), A.target HTML.Blank, A.rel HTML.Rel_NoOpener] [E.text ("Open " <> providerLabel provider <> "'s sign-in page")]]
          : case provider of
            ClaudeCode ->
              [ postForm
                  (action SendCodeAction)
                  [ -- The code is for this sign-in alone.
                    hiddenField F.signInField (checkName check)
                  , E.div [] [textField F.codeField "Code" "" "The code the sign-in page showed." "" [A.required]]
                  , E.button [submitType, classes "primary"] [E.text "Send code"]
                  ]
              ]
            Codex ->
              [ case deviceCode check of
                  Nothing -> E.pre [classes "signin-output"] [E.text "Waiting for the device code…"]
                  Just code -> E.div [classes "device-code", A.customAttribute "data-attempt" (checkName check)] [E.pre [classes "signin-output"] [E.text code], E.button [buttonType, classes "copy-device"] [E.text "Copy code"], E.span [classes "copy-result"] []]
              , E.p
                  ([classes "small", A.id progressId] <> polling progressId standingStill)
                  [E.text "Waiting for you to finish on OpenAI's page. This line updates by itself; the code above stays as it is."]
              ]

{- | The sign-in page's address in what the CLI printed: its first word that
begins with @https://@. Nothing until the CLI has printed it. The link's
attribute is written as it is, so an address with a character that could end
it is not taken.
-}
signInAddress :: T.Text -> Maybe T.Text
signInAddress output =
  L.find (\word -> T.isPrefixOf "https://" word && T.all (`L.notElem` ['"', '\'', '<', '>', '\\']) word) (T.words output)

signedInText :: Maybe SignedIn -> Maybe Check -> T.Text
signedInText signed status =
  case (signed, status) of
    (Just s, _)
      -- Codex names no plan: then none is said.
      | signedIn s -> "Yes \183 " <> nonEmpty (signedInMethod s) <> (if T.null (signedInSubscription s) then "" else " \183 " <> signedInSubscription s <> " subscription")
      | otherwise -> "No \183 sign in below"
    (Nothing, Nothing) -> "Not checked yet"
    (Nothing, Just check) ->
      case checkEnding check of
        Nothing -> "Checking\8230"
        Just ending -> "Could not tell (" <> endingText ending <> "). Is the provider running? ./lockstep diagnose shows it."
 where
  nonEmpty t = if T.null t then "unknown" else t

endingText :: Ending -> T.Text
endingText ending =
  case ending of
    EndedExited 0 -> "it finished"
    EndedExited code -> "it exited with " <> T.pack (show code)
    EndedCancelled -> "it was cancelled"
    EndedTimedOut -> "it took too long"
    EndedLost -> "the provider stopped while it ran"
    EndedIntegration why -> why
    EndedRefused why -> "the provider refused it: " <> why
    EndedUnknown -> "its ending could not be read"

-- | The model, its effort and the limits every new run is given, and each activity's configuration.
modelSettings :: [DB.Entity S.ProviderAccount] -> Eng.ProviderSetting -> [Child grandparent]
modelSettings accounts setting =
  [ E.section
      [classes "panel"]
      [ E.h2 [] [E.text "Model and limits"]
      , E.p [classes "settings-intro"] [E.text "A run keeps the model, effort and limits it started with; changes here apply to the next run."]
      , E.form
          [A.customAttribute "method" "post", A.action (Common.saveSettingsSectionLink Models)]
          [ E.div
              [classes "setting-fields"]
              [ textField F.modelField "Model" (modelText (Eng.settingModel setting)) "A model name or alias Claude Code accepts: opus, sonnet, claude-opus-5-5\8230" "" [A.required]
              , selectField
                  F.effortField
                  "Effort"
                  (maybe "" effortText (Eng.settingEffort setting))
                  (Option "" "Claude Code's default" True : fmap (\e -> Option (effortText e) (effortText e) True) [minBound .. maxBound])
                  ""
                  []
              , textField F.attemptsField "Implementer attempts per run" (number (Eng.settingAttempts setting)) "A first try and its retries." "" [A.required]
              , textField F.supersessionsField "Contract revisions per run" (number (Eng.settingSupersessions setting)) "Revisions after the first Contract." "" [A.required]
              , textField F.unreadableField "Unreadable answers per run" (number (Eng.settingUnreadable setting)) "Answers that do not match the role's form before a person is asked." "" [A.required]
              , textField F.tokensField "Tokens per run" (number (Eng.settingTokens setting)) "New input, output and cache writes count. Retrying verification keeps the remaining allowance. Cached reads remain in reported usage and account limits." "" [A.required]
              ]
          , E.h2 [] [E.text "For each activity"]
          , E.p [classes "small"] [E.text "Every Engineer inherits these unless its own configuration (on its project's Settings) says otherwise; anything left blank is inherited from the line above. A proposed plan is Planning work."]
          , E.div [] (roleFields accounts (Eng.settingRoles setting) (const "the model above"))
          , E.div [classes "setting-footer"] [E.button [submitType, classes "primary"] [E.text "Save"]]
          ]
      ]
  ]
