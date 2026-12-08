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
  , ContractRevision (..)
  , ContractId (..)
  , Invocation (..)
  , InvocationId (..)
  , InvocationState (..)
  , invocationStateText
  , invocationStateField
  , roleField
  , invocationUsage
  , CheckResult (..)
  , CheckResultId (..)
  , ProviderSetting (..)
  , ProviderSettingId (..)
  , settingPolicy
  , modelValid
  , effortValues
  ) where

import Data.Char qualified as Char
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Roles (Contract)
import Lockstep.Data.Text (enumField)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Engineering (Counters (..), Policy (..), Role, Stage, Usage (..), roleText, stageText)
import Lockstep.Kernel.GitBasis (CommitId)
import Lockstep.Kernel.Identity
  ( CheckResultId (..)
  , ContractId (..)
  , HumanId
  , InvocationId (..)
  , ProjectId
  , ProviderSettingId (..)
  , RunId (..)
  , WorkUnitId
  , WorkspaceId
  )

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
  , runSupersessions :: Int32
  , runUnreadable :: Int32
  , runLimitAttempts :: Int32
  , runLimitSupersessions :: Int32
  , runLimitUnreadable :: Int32
  , runLimitTokens :: Int32
  , runTokens :: Int32
  , runModel :: T.Text
  , runEffort :: Maybe T.Text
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
  , contractReason :: T.Text
  }

type instance Entity.EntityKey ContractRevision = ContractId

data InvocationState
  = InvocationRunning
  | InvocationSettled
  deriving (Bounded, Enum, Eq)

invocationStateText :: InvocationState -> T.Text
invocationStateText state =
  T.pack $
    case state of
      InvocationRunning -> "running"
      InvocationSettled -> "settled"

invocationStateField :: O.FieldDefinition O.NotNull InvocationState
invocationStateField =
  enumField invocationStateText "state"

roleField :: O.FieldDefinition O.NotNull Role
roleField =
  enumField roleText "role"

{- | One provider invocation of a role, bound to its run, attempt and Contract
revision. Its usage is what the provider reported; unknown stays unknown.
-}
data Invocation
  = Invocation
  { invocationRunId :: RunId
  , invocationRole :: Role
  , invocationAttempt :: Int32
  , invocationContract :: Maybe Int32
  , invocationExchange :: T.Text
  -- ^ its directory in the exchange shared with the provider
  , invocationModel :: T.Text
  , invocationState :: InvocationState
  , invocationOutcome :: T.Text
  , invocationDetail :: T.Text
  , invocationInputTokens :: Maybe Int32
  , invocationOutputTokens :: Maybe Int32
  , invocationCacheWriteTokens :: Maybe Int32
  , invocationCacheReadTokens :: Maybe Int32
  , invocationAnswer :: Maybe T.Text
  -- ^ the answer as the provider gave it (JSON), kept as evidence
  , invocationFinishedAt :: Maybe Time.UTCTime
  }

type instance Entity.EntityKey Invocation = InvocationId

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
  , checkOutcome :: T.Text
  , checkExit :: Maybe Int32
  , checkStdout :: T.Text
  , checkStderr :: T.Text
  , checkMillis :: Int32
  }

type instance Entity.EntityKey CheckResult = CheckResultId

-- | The installation's provider configuration and engineering limits.
data ProviderSetting
  = ProviderSetting
  { settingWorkspaceId :: WorkspaceId
  , settingModel :: T.Text
  , settingEffort :: Maybe T.Text
  , settingAttempts :: Int32
  , settingSupersessions :: Int32
  , settingUnreadable :: Int32
  , settingTokens :: Int32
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

-- | A model name or alias as the CLI takes it (@sonnet@, @claude-sonnet-5-5@).
modelValid :: T.Text -> Bool
modelValid model =
  not (T.null model)
    && T.length model <= 64
    && T.all (\c -> Char.isAsciiLower c || Char.isDigit c || c == '-' || c == '.') model
    && maybe False (Char.isAsciiLower . fst) (T.uncons model)

-- | The CLI's effort levels.
effortValues :: [T.Text]
effortValues =
  fmap T.pack ["low", "medium", "high", "xhigh", "max"]
