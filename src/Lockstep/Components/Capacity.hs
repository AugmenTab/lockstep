{-# LANGUAGE OverloadedStrings #-}

{- | What the pages show of continuous engineering: an Engineer's controls and
why it waits, the Engineers in priority order, the shared resource limits
beside what the launcher measured, the provider accounts' limits and use, and
the model each activity uses. What is reserved, what was measured and what is
unknown are always told apart.
-}
module Lockstep.Components.Capacity
  ( engineerActions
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
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Capacity (AccountUse (..), EngineerState (..), Installation (..), ScheduleView (..), effectiveRoles, fromVmAllocation, overridableRoles, overrideFor, roleOrigin)
import Lockstep.Components.Attributes (ariaLabel, classes, submitType)
import Lockstep.Components.Common (Choice (..), Option (..), checkList, pill, postForm, selectField, summaryRow, textField)
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as Eng
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.Vm qualified as Vm
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Engineering (Role, effortText, modelText, roleLabel)
import Lockstep.Kernel.Identity (ProjectId)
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

-- | Start, or Pause and Stop, or Continue and Stop: what the person can do to the Engineer now.
engineerActions :: ProjectId -> Intent -> [Child grandparent]
engineerActions project intent =
  case intent of
    Idle -> [act StartAction "primary" "Start the Engineer"]
    Running -> [act PauseAction "outline" "Pause", act StopAction "outline" "Stop"]
    Paused -> [act ContinueAction "primary" "Continue", act StopAction "outline" "Stop"]
 where
  act action kind label =
    postForm (Common.engineeringLink project action) [E.button [submitType, classes kind] [E.text label]]

decisionText :: Decision -> T.Text
decisionText decision =
  case decision of
    Dispatch _ -> "Starting its next work\8230"
    Wait waiting -> waitingText waiting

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
    intent = Engineer.engineerIntent engineer
    move direction label text =
      postForm (Common.priorityLink project direction) [E.button [submitType, classes "small", ariaLabel (label <> name)] [E.text text]]
  in
    E.section
      [classes "panel engineer-row"]
      [ E.div
          [classes "run-top"]
          [ E.h2 [] [E.text (number place <> ". " <> name <> " Engineer")]
          , pill (if stateWriting state then "working" else "paused") (if stateWriting state then "Working" else intentLabel intent)
          ]
      , summaryRow "Now" (decisionText (stateDecision state))
      , E.div [] (fmap (\t -> E.p [classes "small"] [E.text t]) (skippedText state))
      , summaryRow "Development VM" (allocationLabel (stateAllocation state) <> maybe " (installation's size)" (const " (its own size)") (Engineer.engineerAllocation engineer))
      , E.div [] (fmap (uncurry summaryRow) (roleRows setting installation engineer))
      , E.div
          [classes "actions"]
          ( engineerActions project intent
              <> [ move PriorityUp "Raise the priority of " "\8593"
                 , move PriorityDown "Lower the priority of " "\8595"
                 , E.a [classes "outline", A.href (Common.projectLink project)] [E.text "Open project"]
                 ]
          )
      ]

-- | Each activity with the model it will use and where that comes from.
roleRows :: Eng.ProviderSetting -> Installation -> Engineer.Engineer -> [(T.Text, T.Text)]
roleRows setting installation engineer =
  case L.find ((== S.mainAccountName) . S.accountName . DB.entity . fst) (installationAccounts installation) of
    Nothing -> []
    Just (main, _) ->
      [ ( roleLabel (S.configRole config)
        , modelText (S.configModel config)
            <> maybe "" ((" \183 effort " <>) . effortText) (S.configEffort config)
            <> " \183 "
            <> roleOrigin setting (Just engineer) (S.configRole config)
        )
      | config <- effectiveRoles setting engineer (DB.entityKey main)
      ]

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

-- | The connected account's limits and what it used.
accountSettings :: Maybe Installation -> [Child E.Division]
accountSettings found =
  case found of
    Nothing -> [notSetUp]
    Just installation ->
      fmap
        (accountPanel (installationNow installation))
        (L.filter (S.accountConnected . DB.entity . fst) (installationAccounts installation))

accountPanel :: Time.UTCTime -> (DB.Entity S.ProviderAccount, AccountUse) -> Child E.Division
accountPanel now (entity, use) =
  let
    account = DB.entity entity
    resting = L.find (> now) (S.accountCooldownUntil account)
  in
    E.section
      [classes "panel"]
      [ E.h2 [] [E.text (S.accountLabel account <> ": limits and use")]
      , E.p [classes "settings-intro"] [E.text "Every Engineer shares this account. Lockstep never switches to another account or to paid API use."]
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
      , case S.accountHeldSince account of
          Nothing -> E.noElement
          Just since ->
            E.div
              []
              [ summaryRow "Held" ("since " <> utc since <> " \183 the provider kept saying the account reached a limit, so nothing is sent on it")
              , postForm (Common.providerActionLink ReleaseHoldAction) [E.button [submitType, classes "outline"] [E.text "Release the hold"]]
              ]
      , maybe E.noElement (summaryRow "Sign-in refused" . (<> " \183 sign in again above, then press Check again") . utc) (S.accountSignInNeeded account)
      , maybe E.noElement (summaryRow "Resting until" . utc) resting
      , if T.null (S.accountLastLimit account) then E.noElement else summaryRow "Last limit" (S.accountLastLimit account)
      , E.form
          [A.customAttribute "method" "post", A.action (Common.saveSettingsSectionLink Providers)]
          [ E.div
              [classes "setting-fields"]
              [ textField F.concurrencyField "Invocations at once" (number (S.accountConcurrency account)) "1 to 5, for all Engineers together." "" [A.required]
              , textField F.allowanceField "Token allowance" (maybe "" number (S.accountAllowance account)) "For all runs together; blank: only each run's own allowance applies." "" []
              , checkList
                  F.renewAllowanceField
                  [ Choice
                      { choiceValue = "on"
                      , choiceTitle = "Start counting again from now"
                      , choiceHint = "Use that has ended, known or unknown, no longer counts against the allowance; invocations still running count in the new one."
                      , choiceSelected = False
                      , choiceAvailable = True
                      }
                  ]
              ]
          , E.div [classes "setting-footer"] [E.button [submitType, classes "primary"] [E.text "Save"]]
          ]
      ]

utc :: Time.UTCTime -> T.Text
utc =
  T.pack . Time.formatTime Time.defaultTimeLocale "%Y-%m-%d %H:%M UTC"

-- Models -----------------------------------------------------------------------------------

-- | Each activity's own model and effort; blank is inherited, as the hint says.
roleFields :: Maybe [S.RoleOverride] -> (Role -> T.Text) -> [Child grandparent]
roleFields overrides inherited =
  L.concatMap fields overridableRoles
 where
  fields role =
    let
      own = overrideFor role overrides
    in
      [ textField (F.roleModelField role) (roleLabel role <> " model") (maybe "" modelText (own >>= S.overrideModel)) ("Blank: " <> inherited role) "" []
      , selectField
          (F.roleEffortField role)
          (roleLabel role <> " effort")
          (maybe "" effortText (own >>= S.overrideEffort))
          (Option "" "Inherited" True : fmap (\e -> Option (effortText e) (effortText e) True) [minBound .. maxBound])
          ""
          []
      ]

-- | What an Engineer inherits from the installation.
data Inherited
  = Inherited
  { inheritedSetting :: Eng.ProviderSetting
  , inheritedVm :: Allocation
  }

-- | One Engineer's own models and VM size, on its project's Settings.
engineerConfiguration :: Inherited -> ProjectId -> Engineer.Engineer -> Child E.Division
engineerConfiguration inherited project engineer =
  let
    setting = inheritedSetting inherited
    vm = inheritedVm inherited
    own = Engineer.engineerAllocation engineer
    size part = maybe "" (number . part) own
    installationModel role =
      modelText (fromMaybe (Eng.settingModel setting) (overrideFor role (Eng.settingRoles setting) >>= S.overrideModel))
  in
    E.form
      [classes "panel", A.customAttribute "method" "post", A.action (Common.engineerConfigurationLink project)]
      [ E.p [classes "small"] [E.text "Anything left blank is the installation's. A run keeps what it started with; changes apply to the next one."]
      , E.div [classes "setting-fields"] (roleFields (Engineer.engineerOverrides engineer) installationModel)
      , E.div
          [classes "setting-fields"]
          [ textField F.cpusField "Development VM CPUs" (size allocationCpus) ("Blank: " <> number (allocationCpus vm)) "" []
          , textField F.memoryField "Development VM memory (MiB)" (size allocationMemoryMib) ("Blank: " <> number (allocationMemoryMib vm)) "" []
          , textField F.diskField "Development VM disk (GiB)" (size allocationDiskGib) ("Blank: " <> number (allocationDiskGib vm) <> ". Fill in all three, or none.") "" []
          ]
      , E.div [classes "setting-footer"] [E.button [submitType, classes "primary"] [E.text "Save Engineer configuration"]]
      ]
