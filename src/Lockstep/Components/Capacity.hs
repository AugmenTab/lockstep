{-# LANGUAGE OverloadedStrings #-}

{- | What the pages show of continuous engineering: an Engineer's controls and
why it waits, the Engineers in priority order, the shared resource limits
beside what the launcher measured, the provider accounts' limits and use, and
the model each activity uses. What is reserved, what was measured and what is
unknown are always told apart.
-}
module Lockstep.Components.Capacity
  ( engineerActions
  , stopButton
  , decisionText
  , skippedText
  , pauseAllControl
  , engineerRow
  , resourceSettings
  , accountSettings
  , roleFields
  , Inherited (..)
  , engineerConfiguration
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.Types qualified as B
import Data.List qualified as L
import Data.Maybe (fromMaybe, isJust, maybeToList)
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Capacity (AccountUse (..), EngineerState (..), Installation (..), ScheduleView (..), Spend (..), configurationProblems, effectiveRoles, fromVmAllocation, microsText, overridableRoles, overrideFor)
import Lockstep.Components.Attributes (ariaLabel, buttonType, classes, elementId, hx, idSelector, submitType)
import Lockstep.Components.Common (Choice (..), Option (..), areaField, checkList, hiddenField, pill, postForm, selectField, summaryRow, textField)
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as Eng
import Lockstep.Data.Notice (episodeText)
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.Skill (Skill, SkillOff)
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.Vm qualified as Vm
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Engineering (Role (..), Stage (Implementing, Planning, Reviewing), activityLabel, effortText, modelText, stageActive, stageLabel)
import Lockstep.Kernel.Engineering qualified as Engineering
import Lockstep.Kernel.Identity (ProjectId, identityText)
import Lockstep.Kernel.Provider (AuthKind (..), Options (..), Provider (..), authKindLabel, authKindText, providerLabel, providerText, verbosityText)
import Lockstep.Kernel.Queue (Edge (..))
import Lockstep.Kernel.Schedule
  ( Allocation (..)
  , Decision (..)
  , Intent (..)
  , Limits (..)
  , allocationLabel
  , hostReserve
  , intentLabel
  , waitingText
  )
import Lockstep.Kernel.Schedule qualified as Schedule
import Lockstep.Routes.Common (EngineeringAction (..), EveryoneAction (..), PriorityMove (..), ProviderAction (..), SettingsSection (..))
import Lockstep.Routes.Common qualified as Common
import Lockstep.WorkQueue (Queue (..))

type Child grandparent = E.ChildHTML E.Division grandparent

number :: Integral a => a -> T.Text
number n =
  T.pack (show (toInteger n))

-- Engineers --------------------------------------------------------------------------

-- | The activity panel and active card submit the header's one Stop form.
stopButton :: ProjectId -> Child grandparent
stopButton project =
  E.button [submitType, classes "outline stop-engineer", A.customAttribute "form" (B.idToText (stopId project))] [E.text "Stop Engineer"]

stopId :: ProjectId -> B.Id
stopId project = elementId 's' ("top-engineer-" <> T.unpack (identityText project))

{- | Swap only the controls, with the current activity as a secondary update.
Polling yields to a submission. Stop supersedes an in-flight request and
a losing revision gets the current forms back with an explicit refusal.
-}
engineerActions :: ProjectId -> Engineer.Engineer -> Bool -> [DB.Entity Eng.Run] -> B.RelativeURL B.Get -> Maybe T.Text -> [Child grandparent]
engineerActions project engineer writer runs origin problem =
  [ E.div
      ([classes "actions engineer-controls", A.id key, A.customAttribute "aria-live" "polite"] <> swapAttributes <> [hx "select-oob" related] <> polling)
      ( [pill (if working then "working" else "paused") status]
          <> [E.p [classes "setup-error", A.customAttribute "role" "alert"] [E.text reason] | Just reason <- [problem]]
          <> [E.span [classes "control-failure", A.hidden, A.customAttribute "role" "alert"] [E.text "No confirmation received. Refresh the controls and try again."]]
          <> actions
      )
  ]
 where
  key = elementId 'e' ("ngineer-controls-" <> T.unpack (identityText project))
  selector = idSelector key
  intent = Engineer.engineerIntent engineer
  active = L.find (stageActive . Eng.runStage . DB.entity) runs
  working = isJust active
  unconfirmed = writer && not working
  pending = maybe False (Eng.runStopRequested . DB.entity) active
  accepting = fmap (Eng.runStage . DB.entity) active == Just Engineering.Accepting
  status
    | unconfirmed && intent == Idle = "Dispatch stopped. Process termination unconfirmed."
    | unconfirmed = "Dispatch held. Process termination unconfirmed."
    | pending = "Stop requested. Waiting for termination."
    | accepting && intent == Idle = "Dispatch stopped. Acceptance is finishing."
    | working = intentLabel intent <> " · " <> maybe "" (stageLabel . Eng.runStage . DB.entity) active
    | intent == Idle && isJust (Engineer.engineerIntentBy engineer) = "Stopped"
    | otherwise = intentLabel intent
  actions
    | pending || ((unconfirmed || accepting) && intent == Idle) = []
    | otherwise = case intent of
        Idle | working -> [stop]
        Idle -> [act StartAction "primary" "Start the Engineer"]
        Running -> [act PauseAction "outline" "Pause", stop]
        Paused -> [act ContinueAction "primary" "Continue", stop]
  stop = act StopAction "outline" "Stop Engineer"
  swapAttributes = [hx "target" selector, hx "select" selector, hx "swap" "outerHTML show:none"]
  related
    | Common.linkText origin == Common.linkText Common.engineersLink = "#work-" <> identityText project
    | otherwise = "#project-status,#queue-state"
  onSubmit
    | Common.linkText origin == Common.linkText (Common.projectLink project) || Common.linkText origin == Common.linkText (Common.projectTalkLink project) = "#engineer-run," <> related
    | otherwise = related
  polling
    | isJust problem = []
    | otherwise = [hx "get" (Common.linkText origin), hx "trigger" "every 3s", hx "sync" "this:abort"]
  act action kind label =
    let
      url = Common.engineeringLink project action
      sync = if action == StopAction then ":replace" else ":queue all"
    in
      E.form
        ( [classes "inline-form", A.customAttribute "method" "post", A.action url, hx "post" (Common.linkText url), hx "sync" (selector <> sync), hx "select-oob" onSubmit]
            <> [A.id (stopId project) | action == StopAction]
        )
        [hiddenField F.returnField (Common.linkText origin), hiddenField F.revisionField (number (Engineer.engineerIntentRevision engineer)), E.button [submitType, classes kind] [E.text label]]

decisionText :: EngineerState -> T.Text
decisionText state =
  case stateDecision state of
    Dispatch (Schedule.StartUnit unit) -> "Next claim · start " <> name unit
    Dispatch (Schedule.ContinueRun key) -> "Next claim · continue " <> maybe (identityText key) describe (L.find ((== key) . DB.entityKey) runs)
    Wait waiting ->
      T.intercalate " · " $
        [waitingText waiting]
          <> ["Working on " <> describe r | r <- runs, stageActive (Eng.runStage (DB.entity r))]
          <> ["Continuation waiting for " <> describe r | Just r <- [stateContinuation state]]
          <> ["Other paused run · " <> describe r | r <- runs, Eng.runStage (DB.entity r) == Engineering.Paused, Just (DB.entityKey r) /= fmap DB.entityKey (stateContinuation state)]
          <> ["First eligible in Ready · " <> name (DB.entityKey unit) | Just unit <- [stateNext state]]
 where
  runs = stateRuns state
  describe r = name (Eng.runUnitId (DB.entity r)) <> " (run " <> identityText (DB.entityKey r) <> ")"
  name key = maybe "Missing Work Unit" (WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity) (L.find ((== key) . DB.entityKey) (queueUnits (stateQueue state))) <> " [" <> identityText key <> "]"

-- | Ready work passed over because something it depends on is not finished.
skippedText :: EngineerState -> [T.Text]
skippedText state =
  [ unitTitle unit <> " is skipped until " <> listed (fmap prerequisite edges) <> (if L.length edges == 1 then " is finished." else " are finished.")
  | (unit, edges) <- stateSkipped state
  ]
 where
  listed titles =
    case L.reverse titles of
      lastTitle : earlier@(_ : _) -> T.intercalate ", " (L.reverse earlier) <> " and " <> lastTitle
      _ -> T.concat titles
  unitTitle = WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity
  prerequisite edge =
    maybe
      "a removed Work Unit"
      unitTitle
      (L.find ((== edgePrerequisite edge) . DB.entityKey) (queueUnits (stateQueue state)))

pauseAllControl :: ScheduleView -> Child grandparent
pauseAllControl view =
  if S.limitPausedAll (viewLimit view)
    then postForm (Common.everyoneLink ResumeAllAction) [E.button [submitType, classes "primary"] [E.text "Resume all"]]
    else postForm (Common.everyoneLink PauseAllAction) [E.button [submitType, classes "outline"] [E.text "Pause all"]]

-- | One Engineer in the priority order, with its place (from 1).
engineerRow :: Eng.ProviderSetting -> Installation -> Int -> EngineerState -> Child E.Division
engineerRow setting installation place state =
  let
    project = DB.entityKey (stateProject state)
    name = Project.projectNameToText (Project.projectName (DB.entity (stateProject state)))
    engineer = DB.entity (stateEngineer state)
    move direction label text =
      postForm (Common.priorityLink project direction) [E.button [submitType, classes "small", ariaLabel (label <> name)] [E.text text]]
  in
    E.section
      [classes "panel engineer-row"]
      [ E.div
          [classes "run-top"]
          [ E.h2 [] [E.text (number place <> ". " <> name <> " Engineer")]
          ]
      , E.div [A.id (elementId 'w' ("ork-" <> T.unpack (identityText project)))] (summaryRow "Now" (decisionText state) : currentWork installation state)
      , E.div [] (fmap (\t -> E.p [classes "small"] [E.text t]) (skippedText state))
      , summaryRow "Development VM" (allocationLabel (stateAllocation state) <> maybe " (installation's size)" (const " (its own size)") (Engineer.engineerAllocation engineer))
      , E.div [] (fmap (uncurry summaryRow) (roleRows setting installation engineer))
      , E.div
          [classes "actions"]
          ( engineerActions project engineer (stateWriting state) (stateRuns state) Common.engineersLink Nothing
              <> [ move PriorityUp "Raise the priority of " "\8593"
                 , move PriorityDown "Lower the priority of " "\8595"
                 , E.a [classes "outline", A.href (Common.projectLink project)] [E.text "Open project"]
                 ]
          )
      ]

{- | Each run the Engineer has now: its Work Unit, its step and for how long,
its attempts and tokens so far (and whether some usage is unknown), the
account and model its step's activity was fixed with when the run started
(not today's settings), and what it waits for.
-}
currentWork :: Installation -> EngineerState -> [Child E.Section]
currentWork installation state =
  [summaryRow (titleOf (DB.entity r)) (detail (DB.entity r)) | r <- stateRuns state]
 where
  accounts = fmap fst (installationAccounts installation)
  titleOf run =
    maybe "A Work Unit" (WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity) (L.find ((== Eng.runUnitId run) . DB.entityKey) (queueUnits (stateQueue state)))
  detail run =
    stageLabel (Eng.runStage run)
      <> " for "
      <> durationText (Time.diffUTCTime (installationNow installation) (Eng.runStageSince run))
      <> " \183 attempt "
      <> number (Eng.runAttempts run)
      <> " of "
      <> number (Eng.runLimitAttempts run)
      <> " \183 "
      <> number (Eng.allowanceUsedTokens run)
      <> " of "
      <> number (Eng.runLimitTokens run)
      <> (if isJust (Eng.runAllowanceUsed run) then " tokens excluding cache reads" else " tokens including cache reads")
      <> (if Eng.runUsageUnknown run then " (some usage unknown)" else "")
      <> maybe "" (" \183 " <>) (activityOf run)
      <> (if T.null (Eng.runWaiting run) then "" else " \183 " <> Eng.runWaiting run)
  activityOf run = do
    role <- stageRole (Eng.runStage run)
    config <- L.find ((== role) . S.configRole) (fromMaybe [] (Eng.runRoles run))
    let
      account =
        maybe
          "a removed account"
          (\a -> S.accountLabel (DB.entity a) <> " (" <> providerLabel (S.accountProvider (DB.entity a)) <> ")")
          (L.find ((== S.configAccount config) . DB.entityKey) accounts)
    pure (activityLabel role <> " on " <> account <> ", " <> modelText (S.configModel config))

-- | The activity whose model call a step makes, if it makes one.
stageRole :: Stage -> Maybe Role
stageRole stage =
  case stage of
    Planning -> Just Planner
    Implementing -> Just Implementer
    Reviewing -> Just Reviewer
    _ -> Nothing

-- | A duration as a person reads it: seconds, minutes, or hours and minutes.
durationText :: Time.NominalDiffTime -> T.Text
durationText d
  | seconds < 60 = number seconds <> " s"
  | seconds < 3600 = number (seconds `div` 60) <> " min"
  | otherwise = number (seconds `div` 3600) <> " h " <> number ((seconds `mod` 3600) `div` 60) <> " min"
 where
  seconds = max 0 (floor (Time.nominalDiffTimeToSeconds d)) :: Integer

-- | Each activity with the model it will use and where that comes from.
roleRows :: Eng.ProviderSetting -> Installation -> Engineer.Engineer -> [(T.Text, T.Text)]
roleRows setting installation =
  effectiveRows (installationNow installation) setting (fmap fst (installationAccounts installation))

effectiveRows :: Time.UTCTime -> Eng.ProviderSetting -> [DB.Entity S.ProviderAccount] -> Engineer.Engineer -> [(T.Text, T.Text)]
effectiveRows now setting accounts engineer =
  case L.find ((== S.mainAccountName) . S.accountName . DB.entity) accounts of
    Nothing -> [("Provider", "Main account missing. Set up AI providers in Settings.")]
    Just main ->
      [ ( activityLabel (S.configRole c)
        , T.intercalate " · " $
            [ describe (S.configAccount c)
            , modelText (S.configModel c)
            , maybe "CLI effort" (("Effort " <>) . effortText) (S.configEffort c)
            , "Fallback " <> maybe "off" describe (S.configFallback c)
            ]
              <> maybeToList (S.configOrigin c)
              <> configurationProblems accounts c
        )
      | c <- effectiveRoles setting accounts (Just engineer) (DB.entityKey main)
      ]
 where
  describe key = case DB.entity <$> L.find ((== key) . DB.entityKey) accounts of
    Nothing -> "Missing account. Select another account and save."
    Just a ->
      S.accountLabel a
        <> " ("
        <> providerLabel (S.accountProvider a)
        <> ") "
        <> maybe "available by account status" (<> ". Check AI providers in Settings.") (S.accountUnavailable now a)

-- Resource limits ----------------------------------------------------------------------

notSetUp :: Child E.Division
notSetUp =
  E.section [classes "panel"] [E.p [] [E.text "Lockstep is still starting; reload in a moment."]]

resourceSettings :: Maybe Installation -> [Child E.Division]
resourceSettings found =
  case found of
    Nothing -> [notSetUp]
    Just installation ->
      let
        view = installationSchedule installation
        limit = viewLimit view
        limits = viewLimits view
      in
        [ E.section
            [classes "panel"]
            [ E.h2 [] [E.text "Shared resource limits"]
            , E.p [classes "settings-intro"] [E.text "Every Engineer shares these. An Engineer's development VM reserves its size while it works; the verifiers' are always reserved, so checking can always progress. Work already running is never interrupted by a change here."]
            , summaryRow "Engineers working" (number (viewWorking view) <> " of " <> number (limitEngineers limits))
            , summaryRow "Reserved now" (allocationLabel (viewReserved view))
            , summaryRow "Budget" (allocationLabel (limitBudget limits))
            , E.form
                [A.customAttribute "method" "post", A.action (Common.saveSettingsSectionLink Resources)]
                [ E.div
                    [classes "setting-fields"]
                    [ textField F.engineersField "Engineers at once" (number (S.limitEngineers limit)) "1 to 8. Registered projects are not limited." "" [A.required]
                    , textField F.verifiersField "Verifier VMs" (number (S.limitVerifierSlots limit)) "1 or 2; each checks one candidate at a time." "" [A.required]
                    , textField F.cpusField "CPU budget" (number (S.limitCpus limit)) "Virtual CPUs of every VM together." "" [A.required]
                    , textField F.memoryField "Memory budget (MiB)" (number (S.limitMemoryMib limit)) "Memory of every VM together." "" [A.required]
                    , textField F.diskField "Disk budget (GiB)" (number (S.limitDiskGib limit)) "Disk of every VM together, at most; disks grow as they are used." "" [A.required]
                    ]
                , E.div [classes "setting-footer"] [E.button [submitType, classes "primary"] [E.text "Save limits"]]
                ]
            ]
        , measuredPanel (installationMeasured installation)
        ]

-- | What the launcher measured of this computer and the running VMs; nothing is guessed.
measuredPanel :: Maybe Vm.Measured -> Child E.Division
measuredPanel found =
  E.section
    [classes "panel"]
    ( E.h2 [] [E.text "Measured"]
        : case found of
          Nothing -> [E.p [classes "small"] [E.text "The launcher has not measured this computer in the last 30 seconds, so nothing is known of what is really in use."]]
          Just measured ->
            [ summaryRow "This computer" (known (fmap (\n -> number n <> " CPUs") (Vm.measuredCpus measured)) <> " \183 " <> known (fmap (\n -> number n <> " MiB memory") (Vm.measuredMemoryMib measured)) <> " \183 " <> known (fmap (\n -> number n <> " GiB disk free") (Vm.measuredFreeDiskGib measured)))
            , maybe E.noElement (summaryRow "Kept for you" . allocationLabel . hostReserve) (hostSize measured)
            , E.div [] (if L.null (Vm.measuredVms measured) then [E.p [classes "small"] [E.text "No VM is running."]] else fmap vmRow (Vm.measuredVms measured))
            ]
    )
 where
  known = fromMaybe "unknown"
  vmRow vm =
    summaryRow
      (Vm.usageName vm)
      ( "reserves "
          <> known (fmap (allocationLabel . fromVmAllocation) (Vm.usageReserved vm))
          <> "; uses "
          <> known (fmap (\k -> number (k `div` 1024) <> " MiB") (Vm.usageResidentKib vm))
          <> ", "
          <> known (fmap (\p -> T.pack (show p) <> "% CPU") (Vm.usageCpuPercent vm))
          <> ", "
          <> known (fmap (\k -> number (k `div` 1048576) <> " GiB disk") (Vm.usageDiskUsedKib vm))
      )

hostSize :: Vm.Measured -> Maybe Schedule.HostSize
hostSize measured =
  Schedule.HostSize <$> Vm.measuredCpus measured <*> Vm.measuredMemoryMib measured <*> Vm.measuredFreeDiskGib measured

-- Provider accounts ----------------------------------------------------------------------

{- | Every provider account: its sign-in (given, as the CLI's own flow shows
it), its limits and what it used, then a form to add another.
-}
accountSettings :: Maybe Installation -> (DB.Entity S.ProviderAccount -> [Child E.Division]) -> [Child E.Division]
accountSettings found signInOf =
  case found of
    Nothing -> [notSetUp]
    Just installation ->
      E.section
        [classes "panel"]
        [ E.h2 [] [E.text "Provider accounts"]
        , E.p [classes "settings-intro"] [E.text "Each account is one provider CLI (Claude Code or Codex) signed in with its own credentials, in a runtime of its own; Engineers on different accounts work at the same time. An activity uses the account chosen for it in Model configuration. Lockstep never moves work to another account by itself, except to a fallback you chose for an activity, and never to paid use you did not set up."]
        ]
        : L.concatMap
          (\(entity, use) -> signInOf entity <> [accountPanel (installationNow installation) (entity, use)])
          (installationAccounts installation)
          <> [addAccountPanel]

-- | A new account: its short name, label, provider and how it pays.
addAccountPanel :: Child E.Division
addAccountPanel =
  E.section
    [classes "panel"]
    [ E.h2 [] [E.text "Add an account"]
    , E.p [classes "settings-intro"] [E.text "Its runtime starts once it is added; then sign it in above. A Codex account signs in with a ChatGPT plan; Codex API keys are not supported. A metered Claude account (Claude Console) sends nothing until you set its daily spending limit."]
    , E.form
        [A.customAttribute "method" "post", A.action (Common.saveSettingsSectionLink Providers)]
        [ E.div
            [classes "setting-fields"]
            [ textField F.accountNameField "Short name" "" "Lowercase letters and digits, starting with a letter (for example claude2 or codex1). It names the account's runtime and cannot change." "" [A.required]
            , textField F.accountLabelField "Label" "" "How the account is shown, for example Personal Claude Max." "" [A.required]
            , selectField F.accountProviderField "Provider" (providerText ClaudeCode) [Option (providerText p) (providerLabel p) True | p <- [minBound .. maxBound]] "" []
            , selectField F.authKindField "Pays with" (authKindText Subscription) [Option (authKindText k) (authKindLabel k) True | k <- [minBound .. maxBound]] "" []
            ]
        , E.div [classes "setting-footer"] [E.button [submitType, classes "primary"] [E.text "Add account"]]
        ]
    ]

accountPanel :: Time.UTCTime -> (DB.Entity S.ProviderAccount, AccountUse) -> Child E.Division
accountPanel now (entity, use) =
  let
    account = DB.entity entity
    key = DB.entityKey entity
    panel = if S.accountName account == S.mainAccountName then "#provider-account" else "#provider-account-" <> S.accountName account
    resting = L.find (> now) (S.accountCooldownUntil account)
    metered = S.accountAuth account == Metered
  in
    E.section
      [classes "panel"]
      [ E.h2 [] [E.text (S.accountLabel account <> ": limits and use")]
      , E.p [classes "settings-intro"] [E.text "Every Engineer configured with this account shares it."]
      , summaryRow "Invocations running" (number (useRunning use) <> " of " <> number (S.accountConcurrency account))
      , summaryRow
          "Tokens used"
          ( (if useUnknown use > 0 then "at least " else "")
              <> number (useKnown use)
              <> " in "
              <> number (useInvocations use)
              <> " invocations since "
              <> utc (S.accountAllowanceSince account)
          )
      , if useUnknown use > 0 then E.p [classes "small"] [E.text (number (useUnknown use) <> " invocations ended without their whole usage being reported; what they used is unknown.")] else E.noElement
      , if useReserved use > 0 then summaryRow "Reserved now" (number (useReserved use) <> " tokens, by the invocations running") else E.noElement
      , case (S.accountAllowance account, S.accountHeldSince account) of
          (Just allowance, _) | fromIntegral (useKnown use) > allowance -> summaryRow "Over the allowance by" (number (useKnown use - fromIntegral allowance) <> " tokens")
          _ -> E.noElement
      , E.div
          [A.id (elementId 'p' ("rovider-gate-" <> T.unpack (S.accountName account)))]
          [ summaryRow "Dispatch" (fromMaybe "Account gates open. Runtime, capacity and spending are checked before dispatch." (S.accountUnavailable now account))
          , case S.accountHeldSince account of
              Nothing -> E.noElement
              Just since ->
                E.div
                  [hx "target" panel, hx "select" panel, hx "swap" "outerHTML show:none", hx "select-oob" ("#provider-gate-" <> S.accountName account)]
                  [ summaryRow "Held" (fromMaybe ("since " <> utc since <> " \183 the provider kept saying the account reached a limit, so nothing is sent on it") (S.accountIncident account))
                  , postForm (Common.providerActionLink key ReleaseHoldAction) [hiddenField F.episodeField (episodeText since), hiddenField F.signInField (fromMaybe "" (S.accountAuthChange account)), E.button [submitType, classes "outline"] [E.text "Release the hold"]]
                  ]
          , maybe
              E.noElement
              (summaryRow "Sign-in not confirmed" . (<> " \183 nothing is sent on it until a check confirms it is signed in the way it is authorized to pay (sign in above if needed, then press Check again)") . ("since " <>) . utc)
              (S.accountSignInNeeded account)
          , maybe E.noElement (summaryRow "Resting until" . utc) resting
          ]
      , if T.null (S.accountLastLimit account) then E.noElement else summaryRow "Last limit" (S.accountLastLimit account)
      , if metered
          then summaryRow "Spending" (maybe "no daily limit set, so nothing is sent on it" (\l -> "daily limit " <> microsText l) (S.accountSpendLimitMicros account) <> " \183 each invocation at most " <> microsText (fromMaybe S.defaultInvocationCap (S.accountInvocationCapMicros account)))
          else E.noElement
      , if metered
          then
            let
              spend = useSpend use
            in
              E.div
                []
                [ summaryRow "Spent today (UTC)" (microsText (spendKnown spend) <> " reported by the provider" <> (if spendUnknown spend > 0 then ", and more not reported" else ""))
                , summaryRow "Reserved now" (microsText (spendReserved spend) <> " by its invocations running (each its bound)")
                , if spendUnknown spend > 0
                    then E.p [classes "small"] [E.text (number (spendUnknown spend) <> " invocations that started ended without saying what they cost: what was spent is unknown, so nothing more is sent until you authorize spending again below.")]
                    else E.noElement
                , if spendOverrun spend > 0
                    then E.p [classes "small"] [E.text (number (spendOverrun spend) <> " invocations said they cost more than they were authorized to spend (the provider's own bound was passed): their cost is counted as reported, and nothing more is sent until you authorize spending again below.")]
                    else E.noElement
                ]
          else E.noElement
      , E.form
          [A.customAttribute "method" "post", A.action (Common.providerActionLink key SaveAccountAction)]
          [ E.div
              [classes "setting-fields"]
              ( [ textField F.accountLabelField "Label" (S.accountLabel account) "" "" [A.required]
                , textField F.concurrencyField "Invocations at once" (number (S.accountConcurrency account)) "1 to 5, for all Engineers together." "" [A.required]
                , textField F.allowanceField "Token allowance" (maybe "" number (S.accountAllowance account)) "For all runs together; blank: only each run's own allowance applies." "" []
                ]
                  <> ( if metered
                         then
                           [ textField F.spendLimitField "Daily spending limit (USD)" (maybe "" dollars (S.accountSpendLimitMicros account)) "What its invocations may spend in a day (UTC) together; blank: nothing is sent." "" []
                           , textField F.invocationCapField "Per invocation at most (USD)" (dollars (fromMaybe S.defaultInvocationCap (S.accountInvocationCapMicros account))) "Each invocation is stopped by Claude Code when it would spend more." "" [A.required]
                           ]
                         else []
                     )
                  <> [ checkList
                         F.renewAllowanceField
                         [ Choice
                             { choiceValue = "on"
                             , choiceTitle = "Start counting again from now"
                             , choiceHint = "Use that has ended, known or unknown, no longer counts against the allowance; invocations still running count in the new one." <> (if metered then " For a metered account this also authorizes spending again after an invocation whose cost was not reported." else "")
                             , choiceSelected = False
                             , choiceAvailable = True
                             }
                         ]
                     ]
              )
          , E.div [classes "setting-footer"] [E.button [submitType, classes "primary"] [E.text "Save"]]
          ]
      , E.div
          [classes "actions"]
          [ if isJust (S.accountDisconnectedAt account)
              then postForm (Common.providerActionLink key ReconnectAction) [E.button [submitType, classes "outline"] [E.text "Connect again"]]
              else postForm (Common.providerActionLink key DisconnectAction) [E.button [submitType, classes "outline"] [E.text "Disconnect"]]
          ]
      ]

-- | Millionths of a dollar as typed in a form: "2.50".
dollars :: Int64 -> T.Text
dollars micros =
  let
    (whole, part) = (micros `div` 10000) `divMod` 100
  in
    number whole <> "." <> T.justifyRight 2 '0' (number part)

utc :: Time.UTCTime -> T.Text
utc =
  T.pack . Time.formatTime Time.defaultTimeLocale "%Y-%m-%d %H:%M UTC"

-- Models -----------------------------------------------------------------------------------

{- | Each activity's own account, model, effort and advanced options; blank is
inherited, as each hint says. Options a provider does not offer are refused
when saved, each saying why.
-}
roleFields :: [DB.Entity S.ProviderAccount] -> Maybe [S.RoleOverride] -> (Role -> T.Text) -> [Child grandparent]
roleFields =
  activityFields False "Blank inherits the main account."

activityFields :: Bool -> T.Text -> [DB.Entity S.ProviderAccount] -> Maybe [S.RoleOverride] -> (Role -> T.Text) -> [Child grandparent]
activityFields defaults accountHint accounts overrides inherited =
  fmap fields (if defaults then [Planner] else overridableRoles)
 where
  accountOptions =
    [ Option (identityText (DB.entityKey a)) (S.accountLabel (DB.entity a) <> " (" <> providerLabel (S.accountProvider (DB.entity a)) <> (if S.accountConnected (DB.entity a) then ")" else ", not connected)")) True
    | a <- accounts
    ]
  choices value = accountOptions <> [Option value "Missing account — select another or clear" True | not (T.null value), value /= "off", L.all ((/= value) . identityText . DB.entityKey) accounts]
  whole = maybe "" number
  fallbackValue choice =
    case choice of
      S.FallbackTo a -> identityText a
      S.FallbackOff -> "off"
  fields role =
    let
      own = overrideFor role overrides
      options = own >>= S.overrideOptions
      heading = if defaults then "Engineer default" else activityLabel role
      label part = heading <> " " <> part
    in
      E.div
        [classes "activity-config"]
        [ E.h3 [] [E.text heading]
        , E.button [buttonType, classes "outline clear-activity"] [E.text "Clear overrides on save"]
        , E.div
            [classes "setting-fields"]
            [ selectField (if defaults then F.defaultField "account" else F.roleAccountField role) (label "account") (maybe "" identityText (own >>= S.overrideAccount)) (Option "" "Inherited" True : choices (maybe "" identityText (own >>= S.overrideAccount))) accountHint []
            , textField (if defaults then F.defaultField "model" else F.roleModelField role) (label "model") (maybe "" modelText (own >>= S.overrideModel)) ("Blank: " <> inherited role <> ". Claude Code takes an alias or model name; Codex one of its models, such as gpt-6.3-astra.") "" []
            , selectField
                (if defaults then F.defaultField "effort" else F.roleEffortField role)
                (label "effort")
                (maybe "" effortText (own >>= S.overrideEffort))
                (Option "" "Inherited" True : fmap (\e -> Option (effortText e) (effortText e) True) [minBound .. maxBound])
                "Codex takes low to max."
                []
            ]
        , E.details
            []
            [ E.summary [] [E.text "Advanced options"]
            , E.div
                [classes "setting-fields"]
                [ textField (if defaults then F.defaultField "context" else F.roleContextField role) (label "context window (tokens)") (whole (options >>= optionContextTokens)) "Blank: inherited, else the model's own. Claude Code 50,000 to 1,000,000; Codex 50,000 up to the model's largest." "" []
                , textField (if defaults then F.defaultField "compact" else F.roleCompactField role) (label "compact at (tokens)") (whole (options >>= optionCompactTokens)) "When the CLI summarizes earlier context. Claude Code 100,000 to 1,000,000; Codex 20,000 up to the context window." "" []
                , textField (if defaults then F.defaultField "output" else F.roleOutputField role) (label "output limit (tokens)") (whole (options >>= optionOutputTokens)) "Per response. Claude Code only: 4,000 to 128,000." "" []
                , selectField
                    (if defaults then F.defaultField "verbosity" else F.roleVerbosityField role)
                    (label "verbosity")
                    (maybe "" verbosityText (options >>= optionVerbosity))
                    (Option "" "Inherited" True : fmap (\v -> Option (verbosityText v) (verbosityText v) True) [minBound .. maxBound])
                    "Codex only."
                    []
                , selectField
                    (if defaults then F.defaultField "fallback" else F.roleFallbackField role)
                    (label "fallback account")
                    (maybe "" fallbackValue (own >>= S.overrideFallback))
                    (Option "" "Inherited" True : Option "off" "Off (none, whatever is inherited)" True : choices (maybe "" fallbackValue (own >>= S.overrideFallback)))
                    "Used only while the activity's own account cannot take work (disconnected, signed out, rate limited or resting). An integration incident blocks fallback. It must be a subscription account of the same provider offering the same model: another is refused when saved. Blank: inherited (none unless the installation chose one)."
                    []
                , areaField (if defaults then F.defaultField "guidance" else F.roleGuidanceField role) (label "guidance") (maybe "" optionGuidance options) "Added below the activity's fixed instructions, which it cannot change; at most 4,000 characters. Blank: inherited." "" []
                ]
            ]
        ]

-- | What an Engineer inherits from the installation.
data Inherited
  = Inherited
  { inheritedSetting :: Eng.ProviderSetting
  , inheritedVm :: Allocation
  , inheritedAccounts :: [DB.Entity S.ProviderAccount]
  , inheritedSkills :: [DB.Entity Skill]
  -- ^ every Skill, the installation's and each project's
  , inheritedSkillsOff :: [DB.Entity SkillOff]
  , inheritedNow :: Time.UTCTime
  }

-- | One Engineer's own models and VM size, on its project's Settings.
engineerConfiguration :: Inherited -> ProjectId -> Engineer.Engineer -> Child E.Division
engineerConfiguration inherited project engineer =
  let
    setting = inheritedSetting inherited
    vm = inheritedVm inherited
    own = Engineer.engineerAllocation engineer
    size part = maybe "" (number . part) own
    accounts = inheritedAccounts inherited
    base = engineer {Engineer.engineerOverrides = Nothing}
    installationModel role = case L.find ((== S.mainAccountName) . S.accountName . DB.entity) accounts of
      Nothing -> "set up the missing main account"
      Just main -> maybe "provider default" (modelText . S.configModel) (L.find ((== role) . S.configRole) (effectiveRoles setting accounts (Just base) (DB.entityKey main)))
  in
    E.form
      [classes "panel", A.customAttribute "method" "post", A.action (Common.engineerConfigurationLink project)]
      [ E.p [classes "small"] [E.text "A project has one Engineer: these are its settings, for this project only. Blank activity choices inherit the Engineer default before installation settings. A run keeps what it started with; changes apply to the next one, and to the project's conversation, plans and briefings from their next model call."]
      , E.h3 [] [E.text "Effective activities from saved settings"]
      , E.div [] (fmap (uncurry summaryRow) (effectiveRows (inheritedNow inherited) setting accounts engineer))
      , E.div [] (activityFields True "Blank inherits each installation activity’s account or the main account." (inheritedAccounts inherited) (Engineer.engineerDefaults engineer) (const "installation activity"))
      , E.p [classes "small"] [E.text "Activity choices below override the Engineer default. Clear a choice to inherit it."]
      , E.div [] (activityFields False "Blank inherits the Engineer default, then installation activity, then main account." (inheritedAccounts inherited) (Engineer.engineerOverrides engineer) installationModel)
      , E.div
          [classes "setting-fields"]
          [ textField F.cpusField "Development VM CPUs" (size allocationCpus) ("Blank: " <> number (allocationCpus vm)) "" []
          , textField F.memoryField "Development VM memory (MiB)" (size allocationMemoryMib) ("Blank: " <> number (allocationMemoryMib vm)) "" []
          , textField F.diskField "Development VM disk (GiB)" (size allocationDiskGib) ("Blank: " <> number (allocationDiskGib vm) <> ". Fill in all three, or none.") "" []
          ]
      , E.div [classes "setting-footer"] [E.button [submitType, classes "primary"] [E.text "Save Engineer configuration"]]
      ]
