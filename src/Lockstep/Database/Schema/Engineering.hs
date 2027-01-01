module Lockstep.Database.Schema.Engineering
  ( runTable
  , runIdField
  , runProjectField
  , runUnitField
  , runFinishedField
  , runStopField
  , runPauseField
  , runStageField
  , runMessageField
  , runCandidateField
  , runAcceptedField
  , runCountersFields
  , runTokensField
  , runStageSinceField
  , runWaitingField
  , invocationAccountField
  , invocationLeaseField
  , invocationFinishedField
  , contractTable
  , contractRunField
  , contractRevisionField
  , contractPendingField
  , invocationTable
  , invocationRunField
  , invocationOfRun
  , invocationStateFields
  , checkResultTable
  , checkRunField
  , artifactTable
  , artifactRunField
  , artifactCandidateField
  , runBindingField
  , providerSettingTable
  , providerWorkspaceField
  , providerModelField
  , providerEffortField
  , providerLimitFields
  , modelField
  ) where

import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr

import Lockstep.Data.Commit (commitIdField)
import Lockstep.Data.Engineering qualified as Engineering
import Lockstep.Data.Fleece (fleeceField)
import Lockstep.Data.Identity (identityField)
import Lockstep.Data.Roles (storedContractSchema)
import Lockstep.Data.Schedule (allocationFieldNamed, roleConfigsField, roleOverridesField)
import Lockstep.Data.Schedule qualified as Schedule
import Lockstep.Data.Text (enumField)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Database.Schema.Conversation (invocationMessageField)
import Lockstep.Database.Schema.Human (humanIdField, workspaceIdField)
import Lockstep.Database.Schema.Project (projectIdField)
import Lockstep.Database.Schema.Schedule (accountIdField)
import Lockstep.Kernel.Engineering (Effort, Model, Stage, stageText)
import Lockstep.Kernel.GitBasis (CommitId)
import Lockstep.Kernel.Identity (ProjectId, ProviderAccountId, RunId, WorkUnitId (..), WorkspaceId)

runTable :: Entity.Table Engineering.Run
runTable =
  O.addTableIndexes [O.nonUniqueIndex (O.fieldName runProjectField :| [O.fieldName Engineering.stageField])]
    . Entity.mkEntityTable "engineering_run" (O.coerceField Entity.entityIdField)
    $ Engineering.Run
      <$> O.marshallField Engineering.runProjectId runProjectField
      <*> O.marshallField Engineering.runUnitId runUnitField
      <*> O.marshallField Engineering.runStartedBy (O.prefixField "started_by" humanIdField)
      <*> O.marshallField Engineering.runStage Engineering.stageField
      <*> O.marshallField Engineering.runStageSince runStageSinceField
      <*> O.marshallField Engineering.runBasis (commitIdField "basis")
      <*> O.marshallField Engineering.runCandidate runCandidateField
      <*> O.marshallField Engineering.runAccepted runAcceptedField
      <*> O.marshallField Engineering.runAttempts attemptsField
      <*> O.marshallField Engineering.runPendingAttempt (O.nullableField (O.integerField "pending_attempt"))
      <*> O.marshallField Engineering.runSupersessions supersessionsField
      <*> O.marshallField Engineering.runUnreadable unreadableField
      <*> O.marshallField Engineering.runLimitAttempts (O.integerField "limit_attempts")
      <*> O.marshallField Engineering.runLimitSupersessions (O.integerField "limit_supersessions")
      <*> O.marshallField Engineering.runLimitUnreadable (O.integerField "limit_unreadable")
      <*> O.marshallField Engineering.runLimitTokens (O.integerField "limit_tokens")
      <*> O.marshallField Engineering.runTokens runTokensField
      <*> O.marshallField Engineering.runAllowanceUsed (O.nullableField (O.integerField "allowance_used"))
      <*> O.marshallField Engineering.runModel modelField
      <*> O.marshallField Engineering.runEffort effortField
      <*> O.marshallField Engineering.runMessage runMessageField
      <*> O.marshallField Engineering.runStopRequested runStopField
      <*> O.marshallField Engineering.runPauseRequested runPauseField
      <*> O.marshallField Engineering.runResumeStage runResumeField
      <*> O.marshallField Engineering.runFeedback (O.unboundedTextField "feedback")
      <*> O.marshallField Engineering.runArtifact (O.nullableField (O.boundedTextField "artifact" 255))
      <*> O.marshallField Engineering.runOutputs (O.unboundedTextField "outputs")
      <*> O.marshallField Engineering.runFinishedAt runFinishedField
      <*> O.marshallField Engineering.runBinding Engineering.bindingField
      <*> O.marshallField Engineering.runPendingRevision (O.nullableField (O.integerField "pending_revision"))
      <*> O.marshallField Engineering.runUsageUnknown (O.setDefaultValue (O.booleanDefault False) (O.booleanField "usage_unknown"))
      <*> O.marshallField Engineering.runContinues (O.nullableField (identityField "continues_run_id"))
      <*> O.marshallField Engineering.runWaiting runWaitingField
      <*> O.marshallField Engineering.runRoles roleConfigsField
      <*> O.marshallField Engineering.runRevalidates (O.nullableField (identityField "revalidates_run_id"))
      <*> O.marshallField Engineering.runAllocation (allocationFieldNamed "allocation")
      <*> O.marshallField Engineering.runAnswerRevision (O.nullableField (O.integerField "answer_revision"))
      <*> O.marshallField Engineering.runBaseline (O.nullableField (identityField "baseline_run_id"))

runWaitingField :: O.FieldDefinition O.NotNull T.Text
runWaitingField =
  O.setDefaultValue (O.textDefault (T.pack "")) (O.unboundedTextField "waiting")

runIdField :: O.FieldDefinition O.NotNull RunId
runIdField =
  Entity.addForeignKeyConstraintTo runTable

runProjectField :: O.FieldDefinition O.NotNull ProjectId
runProjectField =
  projectIdField

runUnitField :: O.FieldDefinition O.NotNull WorkUnitId
runUnitField =
  identityField "unit_id"

runStageSinceField :: O.FieldDefinition O.NotNull Time.UTCTime
runStageSinceField =
  O.utcTimestampField "stage_since"

runCandidateField :: O.FieldDefinition O.Nullable (Maybe CommitId)
runCandidateField =
  O.nullableField (commitIdField "candidate")

runAcceptedField :: O.FieldDefinition O.Nullable (Maybe CommitId)
runAcceptedField =
  O.nullableField (commitIdField "accepted")

attemptsField :: O.FieldDefinition O.NotNull Int32
attemptsField =
  O.integerField "attempts"

supersessionsField :: O.FieldDefinition O.NotNull Int32
supersessionsField =
  O.integerField "supersessions"

unreadableField :: O.FieldDefinition O.NotNull Int32
unreadableField =
  O.integerField "unreadable"

-- | The attempt, supersession and unreadable-answer counters, in that order.
runCountersFields :: (O.FieldDefinition O.NotNull Int32, O.FieldDefinition O.NotNull Int32, O.FieldDefinition O.NotNull Int32)
runCountersFields =
  (attemptsField, supersessionsField, unreadableField)

runTokensField :: O.FieldDefinition O.NotNull Int32
runTokensField =
  O.integerField "tokens"

runMessageField :: O.FieldDefinition O.NotNull T.Text
runMessageField =
  O.unboundedTextField "message"

runStopField :: O.FieldDefinition O.NotNull Bool
runStopField =
  O.booleanField "stop_requested"

runStageField :: O.FieldDefinition O.NotNull Stage
runStageField =
  Engineering.stageField

runPauseField :: O.FieldDefinition O.NotNull Bool
runPauseField =
  O.booleanField "pause_requested"

runResumeField :: O.FieldDefinition O.Nullable (Maybe Stage)
runResumeField =
  O.nullableField (enumField stageText "resume_stage")

runBindingField :: O.FieldDefinition O.Nullable (Maybe Engineering.RunBinding)
runBindingField =
  Engineering.bindingField

runFinishedField :: O.FieldDefinition O.Nullable (Maybe Time.UTCTime)
runFinishedField =
  O.nullableField (O.utcTimestampField "finished_at")

modelField :: O.FieldDefinition O.NotNull Model
modelField =
  Engineering.modelField "model"

effortField :: O.FieldDefinition O.Nullable (Maybe Effort)
effortField =
  Engineering.effortField "effort"

-- | A run's revisions are numbered 1, 2, … once each.
contractTable :: Entity.Table Engineering.ContractRevision
contractTable =
  O.addTableConstraints [O.uniqueConstraint (O.fieldName contractRunField :| [O.fieldName contractRevisionField])]
    . Entity.mkEntityTable "contract" (O.coerceField Entity.entityIdField)
    $ Engineering.ContractRevision
      <$> O.marshallField Engineering.contractRunId contractRunField
      <*> O.marshallField Engineering.contractRevision contractRevisionField
      <*> O.marshallField Engineering.contractBody (fleeceField storedContractSchema "body")
      <*> O.marshallField Engineering.contractReason (O.unboundedTextField "reason")
      <*> O.marshallField Engineering.contractTestFirst (textWithDefault "test_first")
      <*> O.marshallField Engineering.contractScrutiny (textWithDefault "scrutiny")
      <*> O.marshallField Engineering.contractPending contractPendingField
      <*> O.marshallField Engineering.contractApprovedBy (O.nullableField (O.prefixField "approved_by" humanIdField))
 where
  textWithDefault name = O.setDefaultValue (O.textDefault (T.pack "")) (O.unboundedTextField name)

contractPendingField :: O.FieldDefinition O.NotNull Bool
contractPendingField =
  O.setDefaultValue (O.booleanDefault False) (O.booleanField "pending")

contractRunField :: O.FieldDefinition O.NotNull RunId
contractRunField =
  runIdField

contractRevisionField :: O.FieldDefinition O.NotNull Int32
contractRevisionField =
  O.integerField "revision"

invocationTable :: Entity.Table Engineering.Invocation
invocationTable =
  O.addTableIndexes [O.nonUniqueIndex (O.fieldName invocationRunField :| [])]
    . Entity.mkEntityTable "invocation" (O.coerceField Entity.entityIdField)
    $ Engineering.Invocation
      <$> O.marshallField Engineering.invocationRunId invocationRunField
      <*> O.marshallField Engineering.invocationRole Engineering.roleField
      <*> O.marshallField Engineering.invocationAttempt (O.integerField "attempt")
      <*> O.marshallField Engineering.invocationContract (O.nullableField (O.integerField "contract_revision"))
      <*> O.marshallField Engineering.invocationExchange (O.addUniqueConstraint (O.boundedTextField "exchange" 64))
      <*> O.marshallField Engineering.invocationModel modelField
      <*> O.marshallField Engineering.invocationState Engineering.invocationStateField
      <*> O.marshallField Engineering.invocationOutcome Engineering.invocationOutcomeField
      <*> O.marshallField Engineering.invocationDetail detailField
      <*> O.marshallField Engineering.invocationInputTokens (tokens "input_tokens")
      <*> O.marshallField Engineering.invocationOutputTokens (tokens "output_tokens")
      <*> O.marshallField Engineering.invocationCacheWriteTokens (tokens "cache_write_tokens")
      <*> O.marshallField Engineering.invocationCacheReadTokens (tokens "cache_read_tokens")
      <*> O.marshallField Engineering.invocationAnswer (O.nullableField (O.unboundedTextField "answer"))
      <*> O.marshallField Engineering.invocationFinishedAt finishedField
      <*> O.marshallField Engineering.invocationAccount invocationAccountField
      <*> O.marshallField Engineering.invocationEffort (Engineering.effortField "effort")
      <*> O.marshallField Engineering.invocationSlot (O.nullableField (O.integerField "verifier_slot"))
      <*> O.marshallField Engineering.invocationLease invocationLeaseField
      <*> O.marshallField Engineering.invocationReported Engineering.usageReportField
      <*> O.marshallField Engineering.invocationReserved (O.setDefaultValue (O.integerDefault 0) (O.integerField "reserved_tokens"))
      <*> O.marshallField Engineering.invocationPlaceStopped (O.nullableField (O.utcTimestampField "place_stopped_at"))
      <*> O.marshallField Engineering.invocationMessage invocationMessageField
      <*> O.marshallField Engineering.invocationRuntime (O.nullableField (O.boundedTextField "runtime" 32))
      <*> O.marshallField Engineering.invocationProvider Schedule.providerField
      <*> O.marshallField Engineering.invocationOptions (Schedule.optionsField "options")
      <*> O.marshallField Engineering.invocationBudgetMicros (O.nullableField (O.bigIntegerField "budget_micros"))
      <*> O.marshallField Engineering.invocationCostMicros (O.nullableField (O.bigIntegerField "cost_micros"))
      <*> O.marshallField Engineering.invocationInstructions (O.nullableField (O.unboundedTextField "instructions"))
 where
  tokens name = O.nullableField (O.integerField name)

invocationAccountField :: O.FieldDefinition O.Nullable (Maybe ProviderAccountId)
invocationAccountField =
  O.nullableField accountIdField

invocationLeaseField :: O.FieldDefinition O.Nullable (Maybe T.Text)
invocationLeaseField =
  O.nullableField (O.boundedTextField "verifier_lease" 64)

invocationFinishedField :: O.FieldDefinition O.Nullable (Maybe Time.UTCTime)
invocationFinishedField =
  finishedField

{- | Nullable since R4: a conversation's invocation belongs to no run (it is
bound to its reply instead, 'invocationMessageField').
-}
invocationRunField :: O.FieldDefinition O.Nullable (Maybe RunId)
invocationRunField =
  O.nullableField runIdField

-- | The invocations of the run.
invocationOfRun :: RunId -> Expr.BooleanExpr
invocationOfRun run =
  O.fieldEquals invocationRunField (Just run)

detailField :: O.FieldDefinition O.NotNull T.Text
detailField =
  O.unboundedTextField "detail"

finishedField :: O.FieldDefinition O.Nullable (Maybe Time.UTCTime)
finishedField =
  O.nullableField (O.utcTimestampField "finished_at")

-- | The fields an invocation settles: state, outcome, detail, finish.
invocationStateFields ::
  ( O.FieldDefinition O.NotNull Engineering.InvocationState
  , O.FieldDefinition O.NotNull Engineering.InvocationOutcome
  , O.FieldDefinition O.NotNull T.Text
  , O.FieldDefinition O.Nullable (Maybe Time.UTCTime)
  )
invocationStateFields =
  (Engineering.invocationStateField, Engineering.invocationOutcomeField, detailField, finishedField)

checkResultTable :: Entity.Table Engineering.CheckResult
checkResultTable =
  O.addTableIndexes [O.nonUniqueIndex (O.fieldName checkRunField :| [])]
    . Entity.mkEntityTable "check_result" (O.coerceField Entity.entityIdField)
    $ Engineering.CheckResult
      <$> O.marshallField Engineering.checkRunId checkRunField
      <*> O.marshallField Engineering.checkAttempt (O.integerField "attempt")
      <*> O.marshallField Engineering.checkCandidate (commitIdField "candidate")
      <*> O.marshallField Engineering.checkName (O.boundedTextField "name" 64)
      <*> O.marshallField Engineering.checkCommand (O.unboundedTextField "command")
      <*> O.marshallField Engineering.checkOutcome Engineering.checkOutcomeField
      <*> O.marshallField Engineering.checkExit (O.nullableField (O.integerField "exit_status"))
      <*> O.marshallField Engineering.checkStdout (O.unboundedTextField "stdout")
      <*> O.marshallField Engineering.checkStderr (O.unboundedTextField "stderr")
      <*> O.marshallField Engineering.checkMillis (O.integerField "millis")

checkRunField :: O.FieldDefinition O.NotNull RunId
checkRunField =
  runIdField

artifactTable :: Entity.Table Engineering.Artifact
artifactTable =
  O.addTableIndexes [O.nonUniqueIndex (O.fieldName artifactRunField :| [])]
    . Entity.mkEntityTable "artifact" (O.coerceField Entity.entityIdField)
    $ Engineering.Artifact
      <$> O.marshallField Engineering.artifactRunId artifactRunField
      <*> O.marshallField Engineering.artifactAttempt (O.integerField "attempt")
      <*> O.marshallField Engineering.artifactCandidate artifactCandidateField
      <*> O.marshallField Engineering.artifactContract (O.integerField "contract_revision")
      <*> O.marshallField Engineering.artifactName (O.boundedTextField "name" 255)
      <*> O.marshallField Engineering.artifactSha256 (O.boundedTextField "sha256" 64)
      <*> O.marshallField Engineering.artifactSize (O.bigIntegerField "size")

artifactRunField :: O.FieldDefinition O.NotNull RunId
artifactRunField =
  runIdField

artifactCandidateField :: O.FieldDefinition O.NotNull CommitId
artifactCandidateField =
  commitIdField "candidate"

providerSettingTable :: Entity.Table Engineering.ProviderSetting
providerSettingTable =
  Entity.mkEntityTable "provider_setting" (O.coerceField Entity.entityIdField) $
    Engineering.ProviderSetting
      <$> O.marshallField Engineering.settingWorkspaceId providerWorkspaceField
      <*> O.marshallField Engineering.settingModel providerModelField
      <*> O.marshallField Engineering.settingEffort providerEffortField
      <*> O.marshallField Engineering.settingAttempts limitAttempts
      <*> O.marshallField Engineering.settingSupersessions limitSupersessions
      <*> O.marshallField Engineering.settingUnreadable limitUnreadable
      <*> O.marshallField Engineering.settingTokens limitTokens
      <*> O.marshallField Engineering.settingRoles (roleOverridesField "roles")

-- | One setting per workspace.
providerWorkspaceField :: O.FieldDefinition O.NotNull WorkspaceId
providerWorkspaceField =
  O.addUniqueConstraint workspaceIdField

providerModelField :: O.FieldDefinition O.NotNull Model
providerModelField =
  modelField

providerEffortField :: O.FieldDefinition O.Nullable (Maybe Effort)
providerEffortField =
  effortField

limitAttempts :: O.FieldDefinition O.NotNull Int32
limitAttempts =
  O.integerField "limit_attempts"

limitSupersessions :: O.FieldDefinition O.NotNull Int32
limitSupersessions =
  O.integerField "limit_supersessions"

limitUnreadable :: O.FieldDefinition O.NotNull Int32
limitUnreadable =
  O.integerField "limit_unreadable"

limitTokens :: O.FieldDefinition O.NotNull Int32
limitTokens =
  O.integerField "limit_tokens"

-- | Attempts, supersessions, unreadable answers, tokens.
providerLimitFields ::
  ( O.FieldDefinition O.NotNull Int32
  , O.FieldDefinition O.NotNull Int32
  , O.FieldDefinition O.NotNull Int32
  , O.FieldDefinition O.NotNull Int32
  )
providerLimitFields =
  (limitAttempts, limitSupersessions, limitUnreadable, limitTokens)
