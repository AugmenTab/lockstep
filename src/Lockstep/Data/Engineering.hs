{-# LANGUAGE TypeFamilies #-}

{- | The records of engineering: a run of one Work Unit, its Contract
revisions (append-only), every provider invocation and every independent
check, and the installation's provider settings. The rules are in
"Lockstep.Kernel.Engineering"; the Supervisor that writes these is
"Lockstep.Engine".
-}
module Lockstep.Data.Engineering
  ( Run (..)
  , RunId (..)
  , stageField
  , runCounters
  , runPolicy
  , allowanceUsedTokens
  , ContractRevision (..)
  , ContractId (..)
  , Invocation (..)
  , InvocationId (..)
  , invocationExchangeOf
  , InvocationState (..)
  , invocationStateText
  , invocationStateField
  , InvocationOutcome (..)
  , invocationOutcomeText
  , invocationOutcomeField
  , CheckOutcome (..)
  , checkOutcomeText
  , checkOutcomeField
  , roleField
  , invocationUsage
  , UsageReport (..)
  , usageReportText
  , usageReportField
  , usageReportOf
  , usageComplete
  , CheckResult (..)
  , CheckResultId (..)
  , Artifact (..)
  , ArtifactId (..)
  , RunBinding (..)
  , Prerequisite (..)
  , bindingField
  , ProviderSetting (..)
  , ProviderSettingId (..)
  , settingPolicy
  , modelField
  , effortField
  ) where

import Data.List qualified as L
import Data.Maybe (fromMaybe, isJust)
import Data.Text qualified as T
import Data.Time qualified as Time
import Fleece.Core ((#+))
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Text.Show (Show)

import Lockstep.Data.Commit (commitIdSchema)
import Lockstep.Data.Fleece (fleeceField)
import Lockstep.Data.Identity (identitySchema)
import Lockstep.Data.ProjectConfiguration (ProjectConfiguration, configurationSchema)
import Lockstep.Data.Roles (Contract)
import Lockstep.Data.Schedule (RoleConfig, RoleOverride)
import Lockstep.Data.Text (enumField, enumFieldWithin)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Engineering (Counters (..), Effort, Model, Policy (..), Reported (..), Role, Stage, Usage (..), effortText, modelText, parseModel, roleText, stageText)
import Lockstep.Kernel.GitBasis (CommitId)
import Lockstep.Kernel.Identity
  ( ArtifactId (..)
  , CheckResultId (..)
  , ContractId (..)
  , DecisionId (..)
  , HumanId (..)
  , InvocationId (..)
  , MessageId
  , PlanId (..)
  , ProjectId
  , ProviderAccountId
  , ProviderSettingId (..)
  , RepositoryId (..)
  , RunId (..)
  , WorkUnitId (..)
  , WorkspaceId
  )
import Lockstep.Kernel.Provider (Exchange (..), Options, Provider, mainRuntime)
import Lockstep.Kernel.Queue (DependencyKind, dependencyKindText)
import Lockstep.Kernel.Schedule (Allocation)

{- | One run of one Work Unit, from its explicit Start to where it ends. The
limits it runs under and the provider configuration are fixed when it starts.
-}
data Run
  = Run
  { runProjectId :: ProjectId
  , runUnitId :: WorkUnitId
  , runStartedBy :: HumanId
  , runStage :: Stage
  , runStageSince :: Time.UTCTime
  , runBasis :: CommitId
  , runCandidate :: Maybe CommitId
  , runAccepted :: Maybe CommitId
  , runAttempts :: Int32
  , runPendingAttempt :: Maybe Int32
  -- ^ Candidate attempt awaiting verification, including a charged attempt being rechecked after an outage.
  , runSupersessions :: Int32
  , runUnreadable :: Int32
  , runLimitAttempts :: Int32
  , runLimitSupersessions :: Int32
  , runLimitUnreadable :: Int32
  , runLimitTokens :: Int32
  , runTokens :: Int32
  -- ^ Lifetime reported usage, including all cache reads.
  , runAllowanceUsed :: Maybe Int32
  -- ^ Since Start or Resume. Older runs retain their original terms until Resume.
  , runModel :: Model
  , runEffort :: Maybe Effort
  , runMessage :: T.Text
  -- ^ what a person should know: the question, the failure or the result
  , runStopRequested :: Bool
  , runPauseRequested :: Bool
  , runResumeStage :: Maybe Stage
  -- ^ where a run in Needs attention continues once a person answers
  , runFeedback :: T.Text
  -- ^ what the next role is told: the last failure, the revision reason or the person's answer
  , runArtifact :: Maybe T.Text
  -- ^ the file name of the downloadable artifact of the accepted candidate's checks
  , runOutputs :: T.Text
  -- ^ the generated files (ignored by Git) the checks left, one per line
  , runFinishedAt :: Maybe Time.UTCTime
  , runBinding :: Maybe RunBinding
  , runPendingRevision :: Maybe Int32
  -- ^ a Contract revision that changes what was agreed, waiting for a person's approval
  , runUsageUnknown :: Bool
  {- ^ an invocation of the run ended without the provider reporting its whole
  usage, so what remains of the allowance is not known: nothing is dispatched
  until a person authorizes usage again (R2-B6)
  -}
  , runContinues :: Maybe RunId
  {- ^ the run this one continues: it waited (for a person, or paused) while
  its project's development head moved, so its work goes on here, planned
  afresh on the current head, with its question and answer
  -}
  , runWaiting :: T.Text
  -- ^ what an active run waits for now (the provider, a verifier), if anything
  , runRoles :: Maybe [RoleConfig]
  -- ^ each activity's model, effort and account, fixed when the run starts
  , runRevalidates :: Maybe RunId
  {- ^ a revalidation: the unit's accepted run whose Contract is checked again
  on the current head, after a prerequisite was corrected; nothing is
  implemented unless that fails
  -}
  , runAllocation :: Maybe Allocation
  {- ^ its development VM's size, fixed when it was claimed (a change of its
  Engineer's size applies to its next run); none: a run made before R3-B3
  -}
  , runAnswerRevision :: Maybe Int32
  -- ^ Intent revision under which a person authorized this continuation.
  , runBaseline :: Maybe RunId
  {- ^ a revalidation planned afresh (its obligations changed): the unit's
  accepted run, whose bound Contract its new one is a revision of, so dropping
  or weakening what was accepted needs the usual justification and approval
  -}
  }

type instance Entity.EntityKey Run = RunId

stageField :: O.FieldDefinition O.NotNull Stage
stageField =
  enumField stageText "stage"

runCounters :: Run -> Counters
runCounters run =
  Counters
    { countAttempts = fromIntegral (runAttempts run)
    , countSupersessions = fromIntegral (runSupersessions run)
    , countUnreadable = fromIntegral (runUnreadable run)
    }

allowanceUsedTokens :: Run -> Int32
allowanceUsedTokens run = fromMaybe (runTokens run) (runAllowanceUsed run)

runPolicy :: Run -> Policy
runPolicy run =
  Policy
    { policyAttempts = fromIntegral (runLimitAttempts run)
    , policySupersessions = fromIntegral (runLimitSupersessions run)
    , policyUnreadable = fromIntegral (runLimitUnreadable run)
    , policyTokens = fromIntegral (runLimitTokens run)
    }

{- | A Contract revision. Never changed once written: a revision is replaced
by a later one with the reason, and every revision is kept.
-}
data ContractRevision
  = ContractRevision
  { contractRunId :: RunId
  , contractRevision :: Int32
  , contractBody :: Contract
  -- ^ as it binds: the Planner's answer with the project's own checks
  , contractReason :: T.Text
  , contractTestFirst :: T.Text
  -- ^ the behavior checks' results on the basis with the protected tests (each had to fail)
  , contractScrutiny :: T.Text
  -- ^ the refinements of the Contract it replaces, one per line, for the Reviewer
  , contractPending :: Bool
  -- ^ it changes what was agreed and does not bind until a person approves it
  , contractApprovedBy :: Maybe HumanId
  }

type instance Entity.EntityKey ContractRevision = ContractId

{- | Running: dispatched and not yet ended. Unsettled (R2-B6): its end, or
the end of a process it started, could not be confirmed; it is quarantined,
and nothing new is dispatched while any invocation is, until the Supervisor
confirms it ended. Settled: ended, and known to have.
-}
data InvocationState
  = InvocationRunning
  | InvocationUnsettled
  | InvocationSettled
  deriving (Bounded, Enum, Eq)

invocationStateText :: InvocationState -> T.Text
invocationStateText state =
  T.pack $
    case state of
      InvocationRunning -> "running"
      InvocationUnsettled -> "unsettled"
      InvocationSettled -> "settled"

invocationStateField :: O.FieldDefinition O.NotNull InvocationState
invocationStateField =
  enumField invocationStateText "state"

{- | How an invocation ended, as the Supervisor judged it: answered is the
only ending whose answer is used.
-}
data InvocationOutcome
  = OutcomeRunning
  | OutcomeAnswered
  | OutcomeMalformed
  | OutcomeCancelled
  | OutcomeTimedOut
  | OutcomeUncertain
  | OutcomeFailed
  | OutcomeUnsettled
  | {- | The trusted bridge receipt was published under the account lock.
    The separate invocation state still tracks confirmation of termination.
    -}
    OutcomeIntegration
  | OutcomeInterrupted
  | OutcomeOverLimit
  | OutcomeUsageUnknown
  deriving (Bounded, Enum, Eq, Show)

invocationOutcomeText :: InvocationOutcome -> T.Text
invocationOutcomeText outcome =
  T.pack $
    case outcome of
      OutcomeRunning -> "running"
      OutcomeAnswered -> "answered"
      OutcomeMalformed -> "malformed"
      OutcomeCancelled -> "cancelled"
      OutcomeTimedOut -> "timed-out"
      OutcomeUncertain -> "uncertain"
      OutcomeFailed -> "failed"
      OutcomeUnsettled -> "unsettled"
      OutcomeIntegration -> "integration-failed"
      OutcomeInterrupted -> "interrupted"
      OutcomeOverLimit -> "over-limit"
      OutcomeUsageUnknown -> "usage-unknown"

invocationOutcomeField :: O.FieldDefinition O.NotNull InvocationOutcome
invocationOutcomeField =
  enumFieldWithin 64 invocationOutcomeText "outcome"

{- | One check's outcome. After the work: passed or failed. Before it (the
test-first run): passed-first (the behavior is already there), failed-first
(failing as the check states), failed-otherwise (failing some other way).
Either way it can time out, or not run (error).
-}
data CheckOutcome
  = CheckPassed
  | CheckFailed
  | CheckPassedFirst
  | CheckFailedFirst
  | CheckFailedOtherwise
  | CheckTimedOut
  | CheckError
  deriving (Bounded, Enum, Eq, Show)

checkOutcomeText :: CheckOutcome -> T.Text
checkOutcomeText outcome =
  T.pack $
    case outcome of
      CheckPassed -> "passed"
      CheckFailed -> "failed"
      CheckPassedFirst -> "passed-first"
      CheckFailedFirst -> "failed-first"
      CheckFailedOtherwise -> "failed-otherwise"
      CheckTimedOut -> "timed-out"
      CheckError -> "error"

checkOutcomeField :: O.FieldDefinition O.NotNull CheckOutcome
checkOutcomeField =
  enumFieldWithin 64 checkOutcomeText "outcome"

roleField :: O.FieldDefinition O.NotNull Role
roleField =
  enumField roleText "role"

{- | One provider invocation of a role, bound to its run, attempt and Contract
revision, or (the Engineer's conversation, R4) to the reply it answers. Its
usage is what the provider reported; unknown stays unknown.
-}
data Invocation
  = Invocation
  { invocationRunId :: Maybe RunId
  -- ^ the run of an engineering role's invocation; none for a conversation's
  , invocationRole :: Role
  , invocationAttempt :: Int32
  , invocationContract :: Maybe Int32
  , invocationExchange :: T.Text
  -- ^ its directory in the exchange shared with the provider
  , invocationModel :: Model
  , invocationState :: InvocationState
  , invocationOutcome :: InvocationOutcome
  , invocationDetail :: T.Text
  , invocationInputTokens :: Maybe Int32
  , invocationOutputTokens :: Maybe Int32
  , invocationCacheWriteTokens :: Maybe Int32
  , invocationCacheReadTokens :: Maybe Int32
  , invocationAnswer :: Maybe T.Text
  -- ^ the answer as the provider gave it (JSON), kept as evidence
  , invocationFinishedAt :: Maybe Time.UTCTime
  , invocationAccount :: Maybe ProviderAccountId
  -- ^ the account it was sent on (none: before R3, the one account)
  , invocationEffort :: Maybe Effort
  , invocationSlot :: Maybe Int32
  -- ^ the verifier slot a Reviewer worked in
  , invocationLease :: Maybe T.Text
  {- ^ the lease (its token) under which a Reviewer's verifier was started:
  its processes are only ever ended in that start of the slot's VM
  -}
  , invocationReported :: Maybe UsageReport
  {- ^ how much of its usage the provider reported, whatever its outcome;
  none: recorded before this was kept
  -}
  , invocationReserved :: Int32
  -- ^ tokens it reserved of its account's allowance while it ran
  , invocationPlaceStopped :: Maybe Time.UTCTime
  {- ^ when the verifier it worked in (its lease's start) was confirmed
  stopped: no process of it can be left there
  -}
  , invocationMessage :: Maybe MessageId
  -- ^ the conversation reply it answers (none: a run's invocation)
  , invocationRuntime :: Maybe T.Text
  {- ^ the runtime of the account it was sent on (its account's runtime
  name); none: before R5, the main account's
  -}
  , invocationProvider :: Provider
  , invocationOptions :: Maybe Options
  -- ^ the advanced options it was sent with (none: the CLI's defaults)
  , invocationBudgetMicros :: Maybe Int64
  {- ^ a metered invocation's bound on what it may spend (the CLI's own),
  reserved of its account's day while it runs
  -}
  , invocationCostMicros :: Maybe Int64
  -- ^ what the CLI said a metered invocation cost
  , invocationInstructions :: Maybe T.Text
  {- ^ what followed the role's own instructions, exactly as sent: its
  Skills (with their names and revisions) and the person's guidance
  -}
  }

type instance Entity.EntityKey Invocation = InvocationId

-- | Where the invocation is in the exchange: always through the account it was sent on.
invocationExchangeOf :: Invocation -> Exchange
invocationExchangeOf invocation =
  Exchange
    { exchangeRuntime = fromMaybe mainRuntime (invocationRuntime invocation)
    , exchangeProvider = invocationProvider invocation
    , exchangeName = invocationExchange invocation
    }

-- | How much of an invocation's usage the provider reported.
data UsageReport
  = -- | its whole usage: the final result's
    UsageFinal
  | -- | only part of it (the stream so far)
    UsagePartial
  | UsageNone
  deriving (Bounded, Enum, Eq, Show)

usageReportText :: UsageReport -> T.Text
usageReportText report =
  T.pack $
    case report of
      UsageFinal -> "final"
      UsagePartial -> "partial"
      UsageNone -> "none"

usageReportField :: O.FieldDefinition O.Nullable (Maybe UsageReport)
usageReportField =
  O.nullableField (enumFieldWithin 16 usageReportText "usage_report")

-- | What the provider reported, as recorded.
usageReportOf :: Reported -> UsageReport
usageReportOf reported =
  case reported of
    ReportedFinal _ -> UsageFinal
    ReportedPartial _ -> UsagePartial
    ReportedNone -> UsageNone

{- | Whether the invocation's whole usage is known: reported in full; for one
recorded before reports were kept, only an answer (read or not) is known to
have come with its final report. Any other ending of such an invocation (a
failure, a limit, a time-out, a cancel) may have reported only part of what it
used, so its whole usage stays unknown.
-}
usageComplete :: Invocation -> Bool
usageComplete invocation =
  case invocationReported invocation of
    Just report -> report == UsageFinal
    Nothing ->
      isJust (invocationUsage invocation)
        && invocationOutcome invocation `L.elem` [OutcomeAnswered, OutcomeMalformed]

invocationUsage :: Invocation -> Maybe Usage
invocationUsage invocation =
  Usage
    <$> fmap fromIntegral (invocationInputTokens invocation)
    <*> fmap fromIntegral (invocationOutputTokens invocation)
    <*> fmap fromIntegral (invocationCacheWriteTokens invocation)
    <*> fmap fromIntegral (invocationCacheReadTokens invocation)

-- | One independent check of one candidate, run by the Supervisor in the verifier.
data CheckResult
  = CheckResult
  { checkRunId :: RunId
  , checkAttempt :: Int32
  , checkCandidate :: CommitId
  , checkName :: T.Text
  , checkCommand :: T.Text
  , checkOutcome :: CheckOutcome
  , checkExit :: Maybe Int32
  , checkStdout :: T.Text
  , checkStderr :: T.Text
  , checkMillis :: Int32
  }

type instance Entity.EntityKey CheckResult = CheckResultId

{- | The artifact one verification built (R2-B4): the bytes kept under the
state directory are bound to the candidate, Contract revision and attempt
that made them by their SHA-256, and are served only while they still have
it.
-}
data Artifact
  = Artifact
  { artifactRunId :: RunId
  , artifactAttempt :: Int32
  , artifactCandidate :: CommitId
  , artifactContract :: Int32
  , artifactName :: T.Text
  , artifactSha256 :: T.Text
  , artifactSize :: Int64
  }

type instance Entity.EntityKey Artifact = ArtifactId

{- | What a run was started against and must still hold whenever it writes
(R2-B7): the repository (folder, its authorization, its Git directory, who
allowed writing), the project's configuration, the Work Unit as it was, and
each prerequisite with the run that delivered it. Recorded when the run
starts; checked again before every step, every write and every recovery. A
run made before bindings existed has none and is not resumed.
-}
data RunBinding
  = RunBinding
  { bindingRepository :: RepositoryId
  , bindingFolder :: T.Text
  , bindingGrant :: T.Text
  , bindingGitIdentity :: T.Text
  , bindingWriter :: Maybe HumanId
  , bindingConfiguration :: ProjectConfiguration
  , bindingTitle :: T.Text
  , bindingDescription :: T.Text
  , bindingAcceptance :: T.Text
  , bindingPrerequisites :: [Prerequisite]
  , bindingRequirements :: Maybe Int32
  {- ^ the approved requirements revision the work is authorized under (R4),
  which its Planner is given: for a plan's unit, the one its governing plan
  revision was planned from ('bindingPlan'); for other work, the project's
  latest when the run started. A later revision does not change what an
  authorized run works to, so it is not checked again
  -}
  , bindingDecisions :: [DecisionId]
  -- ^ the agreed decisions it is authorized under, likewise
  , bindingPlan :: Maybe PlanId
  -- ^ a plan's unit: the approved plan revision that governs it ('Lockstep.Data.WorkUnit.governingPlan')
  }
  deriving (Eq)

{- | A prerequisite of the run's Work Unit, how it must be satisfied, and the
run that delivered it (its last accepted run, if any).
-}
data Prerequisite
  = Prerequisite
  { prerequisiteUnit :: WorkUnitId
  , prerequisiteKind :: DependencyKind
  , prerequisiteRun :: Maybe RunId
  , prerequisiteResult :: Maybe CommitId
  }
  deriving (Eq)

bindingSchema :: FC.Fleece t => FC.Schema t RunBinding
bindingSchema =
  FC.object $
    FC.constructor binding
      #+ FC.required "repository" bindingRepository identitySchema
      #+ FC.required "folder" bindingFolder FC.text
      #+ FC.required "grant" bindingGrant FC.text
      #+ FC.required "git_identity" bindingGitIdentity FC.text
      #+ FC.optional "writer" bindingWriter identitySchema
      #+ FC.required "configuration" bindingConfiguration configurationSchema
      #+ FC.required "title" bindingTitle FC.text
      #+ FC.required "description" bindingDescription FC.text
      #+ FC.required "acceptance" bindingAcceptance FC.text
      #+ FC.required "prerequisites" bindingPrerequisites (FC.list prerequisiteSchema)
      #+ FC.optional "requirements" bindingRequirements FC.int32
      #+ FC.optional "decisions" (\b -> if L.null (bindingDecisions b) then Nothing else Just (bindingDecisions b)) (FC.list identitySchema)
      #+ FC.optional "plan" bindingPlan identitySchema
 where
  binding repository folder grant git writer configuration title description acceptance prerequisites requirements decisions =
    RunBinding repository folder grant git writer configuration title description acceptance prerequisites requirements (fromMaybe [] decisions)

prerequisiteSchema :: FC.Fleece t => FC.Schema t Prerequisite
prerequisiteSchema =
  FC.object $
    FC.constructor Prerequisite
      #+ FC.required "unit" prerequisiteUnit identitySchema
      #+ FC.required "kind" prerequisiteKind (FC.boundedEnum dependencyKindText)
      #+ FC.optional "run" prerequisiteRun identitySchema
      #+ FC.optional "result" prerequisiteResult commitIdSchema

bindingField :: O.FieldDefinition O.Nullable (Maybe RunBinding)
bindingField =
  O.nullableField (fleeceField bindingSchema "binding")

-- | The installation's provider configuration and engineering limits.
data ProviderSetting
  = ProviderSetting
  { settingWorkspaceId :: WorkspaceId
  , settingModel :: Model
  , settingEffort :: Maybe Effort
  , settingAttempts :: Int32
  , settingSupersessions :: Int32
  , settingUnreadable :: Int32
  , settingTokens :: Int32
  , settingRoles :: Maybe [RoleOverride]
  -- ^ the installation's choice per activity, where it differs from the default
  }

type instance Entity.EntityKey ProviderSetting = ProviderSettingId

settingPolicy :: ProviderSetting -> Policy
settingPolicy setting =
  Policy
    { policyAttempts = fromIntegral (settingAttempts setting)
    , policySupersessions = fromIntegral (settingSupersessions setting)
    , policyUnreadable = fromIntegral (settingUnreadable setting)
    , policyTokens = fromIntegral (settingTokens setting)
    }

-- | A model, stored as its name.
modelField :: String -> O.FieldDefinition O.NotNull Model
modelField name =
  O.convertField
    (O.tryConvertSqlType modelText (\t -> maybe (Left ("not a model name: " <> T.unpack t)) Right (parseModel t)))
    (O.boundedTextField name 64)

-- | An effort level, stored as its name; none is the CLI's default.
effortField :: String -> O.FieldDefinition O.Nullable (Maybe Effort)
effortField name =
  O.nullableField (enumFieldWithin 16 effortText name)
