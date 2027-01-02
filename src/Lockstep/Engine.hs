{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RoleAnnotations #-}

{- | The Supervisor: it takes a started Work Unit through its run, one step at
a time, and records every transition before acting on it.

A run is a row ("Lockstep.Data.Engineering") whose stage says what happens
next. A worker thread drives each active run ('runEngine'); a step reads the
run as it is now, does its work (a role's invocation, a collection, the
checks, the acceptance) and writes the next stage with the run's row locked,
so a person's Stop or Pause (flags on the same row) is never lost and is
honoured between steps (and, during an invocation, at once). The rules for
what comes next are the kernel's ("Lockstep.Kernel.Engineering").

What it does outside the database goes through a 'Machinery', the live one
or a test's.

Before every step, every invocation of the run not known to have ended is
ended and confirmed (or the run waits, R2-B6), and the run's binding (the
repository, its authorization, the configuration, the Work Unit and its
prerequisites as the run started on them, R2-B7) is checked again.

* Planning: the Planner reads exactly the run's basis (the project as
  accepted so far) in the project's development VM and answers a Contract.
  It binds once the Supervisor accepts it: every Work Unit criterion
  fulfilled, cases and checks that can fail, the project's own build and test
  added as binding checks, the behavior checks failing on the basis with the
  protected tests in place (test first), and a revision's changes justified;
  one that changes what was agreed waits for a person (R2-B5).
* Implementing: the Implementer works in the development VM, the protected
  tests in place; the Supervisor collects the workspace itself and commits it
  as the candidate, on top of the basis, unless it changes a protected test, a
  file outside the Contract's scope or a file Lockstep does not commit.
* Verifying: in a verifier newly made from the clean image, holding exactly
  the candidate (protected from the checks), the Supervisor runs every check,
  records its real exit status and confirms after each that the candidate is
  unchanged, then fetches the artifact and binds it to this verification.
* Reviewing: the Reviewer, who can only read, judges the candidate there.
* Accepting: the intent (the candidate) is recorded first; then, in one
  transaction with folders and the project locked, the binding and admission
  are checked again and the development branch is moved from the basis to the
  candidate only if it is still at the basis (compare-and-swap). A crash
  between the move and its record is finished from the branch itself.

Anything the Supervisor may not decide (a question, a limit reached, a
provider failure, an end it cannot confirm) moves the run to Needs attention,
with where to resume.
-}
module Lockstep.Engine
  ( Engine (..)
  , runEngine
  , recoverRuns
  , settleOpen
  , chooseAccount
  , withUsage
  , trySync
  , driveRun
  , effectiveSetting
  , defaultModel
  , saveSetting
  , startRun
  , continueRun
  , startEngineer
  , pauseEngineer
  , stopEngineer
  , controlEngineer
  , pauseAll
  , resumeAll
  , movePriority
  , cancelUnit
  , retryUnit
  , setIntent
  , lockEngineer
  , requestStop
  , stopQuestion
  , requestPause
  , resumeRun
  , approveRevision
  , UsageConsent (..)
  , Decided (..)
  , lastAccepted
  , acceptWork
  , acceptGroup
  , correctWork
  , attentionRunOf
  , runKeyField
  ) where

import Control.Applicative ((<|>))
import Control.Concurrent (ThreadId, forkIO, killThread, threadDelay)
import Control.Concurrent.MVar (MVar, modifyMVar_, readMVar)
import Control.Exception (SomeAsyncException, SomeException, bracket, finally, fromException, throwIO, try)
import Control.Monad (unless, (<=<))
import Crypto.Random (getRandomBytes)
import Data.Aeson qualified as Aeson
import Data.Bifunctor (first)
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (for_)
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe, isJust, isNothing, listToMaybe)
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Time qualified as Time
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Data.Traversable (for)
import Fleece.Aeson qualified as FA
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql
import System.Directory (createDirectory, createDirectoryIfMissing, getTemporaryDirectory, removeDirectoryRecursive, removeFile, renameFile)
import System.FilePath (takeFileName)
import System.IO (FilePath, hClose, openBinaryTempFile)
import System.IO.Error (catchIOError, isDoesNotExistError)
import System.Posix.Files (readSymbolicLink)
import Text.Show (show)

import Lockstep.Admission (Admitted (..), admit, admitMoved)
import Lockstep.Capacity
  ( Authority (..)
  , EngineerState (..)
  , ScheduleView (..)
  , accountNeedsPerson
  , accountOf
  , activeStages
  , admitInvocation
  , claimLease
  , claimRefusal
  , clearProviderLimit
  , configurationProblems
  , continuationSize
  , costOverrun
  , developmentHeld
  , developmentReleased
  , effectiveAllocation
  , effectiveRoles
  , effectiveSetting
  , engineerOf
  , engineeringRoles
  , engineersInOrder
  , extendReservation
  , holdingDevelopment
  , leases
  , loadSchedule
  , lockAccount
  , lockInstallationLimit
  , lockRouteAccounts
  , mainAccount
  , openInvocations
  , providerAccounts
  , recordIntegrationIncident
  , recordProviderLimit
  , recordRefusal
  , recordSignInNeeded
  , releaseLease
  , saveInstallationLimit
  , storedOutcome
  , toVmAllocation
  )
import Lockstep.Data.Dependency qualified as Dependency
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.HostPath (hostPathToFilePath)
import Lockstep.Data.JsonSchema (jsonSchema)
import Lockstep.Data.Notice (NoticeKind (..))
import Lockstep.Data.Planning qualified as Planning
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.ProjectConfiguration (ProjectConfiguration (..))
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.Roles
  ( Contract (..)
  , Finding (..)
  , ImplementerAnswer (..)
  , ReviewerAnswer (..)
  , Severity (..)
  , contractObligations
  , contractSchema
  , implementerSchema
  , reviewerSchema
  , severityText
  )
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.GitSupervisor
  ( CommitMeta (..)
  , advanceBranch
  , blobId
  , branchHead
  , commitChanges
  , treeEntries
  , writeSnapshot
  )
import Lockstep.Effects.Process (RunResult (..))
import Lockstep.Effects.Provider (Ending (..), RoleRequest (..), instructionsAdded, invocationEnding)
import Lockstep.Effects.Vm (ArtifactFailure (..))
import Lockstep.Engine.Binding (currentBinding, runBindingProblem)
import Lockstep.Engine.Machinery (Checkpoint (..), Ended (..), Machinery (..), Place (..), RoleEnding (..), RoleResult (..), Settle (..))
import Lockstep.Engine.Prompts
  ( UnitBrief (..)
  , implementerPrompt
  , implementerSystem
  , plannerPrompt
  , plannerSystem
  , reviewerPrompt
  , reviewerSystem
  )
import Lockstep.Kernel.Candidate (Frame (..), ProtectedFile (..), encodeFrames, frameLimits, parseFrames, protectedIntact, treeConflicts)
import Lockstep.Kernel.Candidate qualified as Candidate
import Lockstep.Kernel.Engineering
  ( ContractCheck (..)
  , ContractTest (..)
  , Counters (..)
  , Effort
  , Model
  , Next (..)
  , Obligations (..)
  , ReviewVerdict (..)
  , Revision (..)
  , Role (..)
  , Scrutiny (..)
  , Stage (..)
  , Usage (..)
  , activityLabel
  , afterCandidateRefused
  , afterChecks
  , afterImplementer
  , afterReview
  , afterUnreadable
  , behaviorChecks
  , checkFailure
  , commandPrograms
  , contractRefusal
  , declaredOutputs
  , defaultModel
  , failsAsStated
  , inScope
  , projectChecks
  , reportedComplete
  , reportedUsage
  , revisionOf
  , roleLabel
  , roleTools
  , runCharge
  , scrutinyOf
  , stageActive
  , stageLabel
  , toolchainPrograms
  , unitObligations
  , usageTotal
  )
import Lockstep.Kernel.GitBasis (Change (..), CommitId, TreeEntry (..), TreeMode (..), commitIdFromText, commitIdText, developmentBranch, treeModeText)
import Lockstep.Kernel.Identity (HumanId, ProjectId, ProviderAccountId, RunId, WorkUnitId, WorkspaceId, identityText)
import Lockstep.Kernel.Provider (AuthKind (..), Provider (..), mainRuntime, modelProblem, noOptions)
import Lockstep.Kernel.Queue (Column (..), prerequisiteVerdicts, skippedAhead, unsatisfiedPrerequisites)
import Lockstep.Kernel.Runner (RunOutcome (..))
import Lockstep.Kernel.Schedule (Allocation, Decision (..), Work (..), consecutiveFailuresBeforePerson, rateLimited, signInRequired)
import Lockstep.Kernel.Schedule qualified as Schedule
import Lockstep.Notices (Receipt (..), recordAttention, recordProviderWarning, recordReview, recordStarted, recordWhenFinished, resolveRun)
import Lockstep.Projects (askAboutFolderAgain, lockFolders)
import Lockstep.Runs (artifactDirectory, artifactPath, changeDiff, plainName)
import Lockstep.Skills (withSkills)
import Lockstep.WorkQueue (Queue (..), engineeringMove, loadQueue, nextEligible, queueCards, queueEdges)

data Engine
  = Engine
  { enginePool :: O.ConnectionPool
  , engineState :: FilePath
  -- ^ the service's state directory (artifacts are kept under it)
  , engineMachinery :: Machinery
  , engineLog :: T.Text -> IO ()
  , engineDriving :: MVar (Map.Map RunId ThreadId)
  -- ^ the runs a thread is driving now
  , engineVm :: Allocation
  -- ^ the installation's VM size: every verifier's, and each development VM's unless its Engineer has its own
  , engineDispatching :: MVar (Set.Set ProjectId)
  -- ^ the projects whose next run is being claimed now
  }

db :: Engine -> O.Orville a -> IO a
db engine =
  O.runOrville (enginePool engine)

-- The worker -----------------------------------------------------------------------

{- | Drives every active run on a thread of its own, checking for newly
started runs every second. Every second it also schedules
('Lockstep.Capacity.loadSchedule'): each Engineer the kernel lets dispatch
has its next run claimed on a thread of its own (a paused or answered run
continued, or its project's first eligible Ready Work Unit started), and the
development VM of each Engineer that neither works nor dispatches is
released. Every 15 seconds it also tries again to confirm the end of any
invocation left unsettled by a run no longer active (one stopped by a person
while waiting), and the stop of a verifier slot whose stop was not
confirmed, so the installation is free again once it is. When the engine is
stopped, so is every thread it started: a run is never driven by a service
that has stopped.
-}
runEngine :: Engine -> IO ()
runEngine engine =
  loop (0 :: Int) `finally` stopAll
 where
  loop tick = do
    found <- trySync (db engine (O.findEntitiesBy DB.runTable (O.where_ activeStages)))
    case found of
      Left e -> engineLog engine ("engine: " <> T.pack (show e))
      Right runs -> for_ runs (drive . DB.entityKey)
    scheduled <- trySync (scheduleOnce engine)
    case scheduled of
      Left e -> engineLog engine ("engine: scheduling: " <> T.pack (show e))
      Right () -> pure ()
    published <- trySync (publishRuntimes engine)
    case published of
      Left e -> engineLog engine ("engine: provider runtimes: " <> T.pack (show e))
      Right () -> pure ()
    when (tick `mod` 15 == 14) $ do
      settled <- trySync (settleAbandoned engine >> settleLeases engine)
      case settled of
        Left e -> engineLog engine ("engine: " <> T.pack (show e))
        Right () -> pure ()
    threadDelay 1000000
    loop (tick + 1)
  drive key =
    modifyMVar_ (engineDriving engine) $ \driving ->
      if Map.member key driving
        then pure driving
        else do
          thread <- forkIO (driveRun engine key `finally` modifyMVar_ (engineDriving engine) (pure . Map.delete key))
          pure (Map.insert key thread driving)
  stopAll = do
    driving <- readMVar (engineDriving engine)
    for_ (Map.elems driving) killThread

{- | Asks the launcher for the runtime of every account that is connected or
has an invocation not known to have ended (whichever account it was, even
one disconnected since): a runtime whose process may still run is never
stopped.
-}
publishRuntimes :: Engine -> IO ()
publishRuntimes engine = do
  accounts <- db engine providerAccounts
  open <- db engine (O.findEntitiesBy DB.invocationTable (O.where_ openInvocations))
  let
    -- An invocation recorded before R3 names no account: it was the main account's.
    using a = L.any ((\i -> E.invocationAccount i == Just (DB.entityKey a) || (isNothing (E.invocationAccount i) && S.accountName (DB.entity a) == mainRuntime)) . DB.entity) open
    running = [S.accountRuntime (DB.entityKey a) (DB.entity a) | a <- accounts, using a]
    connected = [S.accountRuntime (DB.entityKey a) (DB.entity a) | a <- accounts, S.accountConnected (DB.entity a)]
  wantRuntimes (engineMachinery engine) (L.nub (connected <> running))

{- | One round of scheduling: every Engineer's decision now, in priority
order. A dispatch is claimed on its own thread (the claim asks the launcher
about the project's folder first, which can take a moment), once at a time
per project; the claim itself decides everything again with the rows it
decides on locked, under the Engineer's authorization as it was when this
round proposed it (its intent's revision: a Pause or Stop since refuses it),
so a decision made here is never more than a proposal. A refused claim is
recorded on its Engineer and not tried again for 15 seconds
('recordRefusal'); meanwhile others may take the capacity. The development
VM of an Engineer that neither works nor dispatches is released, also on a
thread of its own and once at a time per project (no claim of the project is
made meanwhile): it holds what it was started with until the launcher
confirms it stopped.
-}
scheduleOnce :: Engine -> IO ()
scheduleOnce engine = do
  found <- db engine (loadSchedule (engineState engine) (engineVm engine))
  for_ (maybe [] viewEngineers found) $ \s -> do
    let
      project = DB.entityKey (stateProject s)
      engineer = DB.entity (stateEngineer s)
    case stateDecision s of
      Dispatch work -> once project (claim project work (Engineer.engineerIntentBy engineer) (Engineer.engineerIntentRevision engineer))
      _ | not (stateWriting s) && isJust (Engineer.engineerHeld engineer) -> once project (release project)
      _ -> pure ()
 where
  once project action =
    modifyMVar_ (engineDispatching engine) $ \claiming ->
      if Set.member project claiming
        then pure claiming
        else do
          _ <- forkIO (action `finally` modifyMVar_ (engineDispatching engine) (pure . Set.delete project))
          pure (Set.insert project claiming)
  release project = do
    result <- trySync (releaseHeldDevelopment engine project)
    case result of
      Left e -> engineLog engine ("engine: releasing the development VM of project " <> identityText project <> ": " <> T.pack (show e))
      Right (Left reason) -> engineLog engine ("engine: the development VM of project " <> identityText project <> " is still held: " <> reason)
      Right (Right ()) -> pure ()
  claim project work by revision = do
    result <-
      trySync $ case (work, by) of
        (ContinueRun key, _) -> db engine (continueRun (engineState engine) (engineVm engine) (Scheduled revision) key)
        (StartUnit unit, Just human) -> do
          workspace <- db engine (fmap (Project.projectWorkspaceId . DB.entity) <$> O.findEntity DB.projectTable project)
          maybe (pure (Left "The project is gone.")) (\w -> db engine (startRun (engineState engine) (engineVm engine) (Scheduled revision) human w project unit)) workspace
        (StartUnit _, Nothing) -> pure (Left "No person started this Engineer.")
    case result of
      Left e -> engineLog engine ("engine: claim for project " <> identityText project <> ": " <> T.pack (show e))
      Right (Left reason) -> do
        engineLog engine ("engine: project " <> identityText project <> " waits: " <> reason)
        db engine (recordRefusal project (Just reason))
      Right (Right _) -> db engine (recordRefusal project Nothing)

{- | The project's development VM is stopped; once the launcher confirms it
is not running, it holds nothing any more. Until then it stays reserved.
-}
releaseHeldDevelopment :: Engine -> ProjectId -> IO (Either T.Text ())
releaseHeldDevelopment engine project = do
  stopped <- releaseDevelopment (engineMachinery engine) project
  for_ stopped (const (db engine (developmentReleased project)))
  pure stopped

{- | Every verifier slot left held or unconfirmed by a run no longer holding
it (the service stopped while it verified, or its stop was not confirmed):
its VM, as started for that lease, is stopped, confirmed, and only then is
the slot free.
-}
settleLeases :: Engine -> IO ()
settleLeases engine = do
  rows <- db engine leases
  driving <- readMVar (engineDriving engine)
  for_ rows $ \row -> do
    let
      lease = DB.entity row
      holderDriven = maybe False (`Map.member` driving) (S.leaseRun lease)
    case (S.leaseState lease, S.leaseToken lease) of
      (S.LeaseFree, _) -> pure ()
      (_, Just token) | not holderDriven || S.leaseState lease == S.LeaseUnconfirmed -> do
        -- Unconfirmed first, only if it is still this lease: a slot its holder just gave back (and another run may hold now) is left alone.
        ours <- db engine (releaseLease (S.leaseSlot lease) token (Left "Its holder no longer uses it; its VM is being stopped."))
        when ours $ do
          stopped <- releaseVerifier (engineMachinery engine) (fromIntegral (S.leaseSlot lease)) token
          void (db engine (releaseLease (S.leaseSlot lease) token stopped))
      _ -> pure ()

{- | After the service stopped (crashed, restarted, a new folder request):
every invocation it left running is cancelled in the provider, which must
confirm it ended, and every process of its role in the VM is ended (or the VM
confirmed stopped); one whose end cannot be confirmed stays unsettled and
blocks every new dispatch (R2-B6). Every verifier slot a run held is stopped,
confirmed, before it is free again. Every development VM recorded as held
stays reserved until the launcher (which stopped every VM as the service
started) confirms it stopped: the scheduler releases it as soon as its
Engineer is not working. Every active run but one accepting its
result stops where it was: a run of an Engineer its person left running, all
of whose invocations were confirmed ended, is paused, and the scheduler
continues it from there (its intent was authorized before the stop; nothing
of it is replayed: its step starts again from its recorded stage); every
other one waits for a person, to resume where it was. An accepting run is
finished by its driver from the branch itself.
-}
recoverRuns :: Engine -> IO ()
recoverRuns engine = do
  open <- db engine (O.findEntitiesBy DB.invocationTable (O.where_ openInvocations))
  for_ open (settleOpen engine)
  settleLeases engine
  runs <- db engine (O.findEntitiesBy DB.runTable (O.where_ activeStages))
  for_ runs $ \r -> do
    let
      key = DB.entityKey r
      run = DB.entity r
      stage = E.runStage run
      stopped = "Lockstep stopped while this run was in " <> stageLabel stage <> ". Nothing was accepted."
    unless (stage == Accepting) $ do
      engineer <- db engine (engineerOf (E.runProjectId run))
      unsettled <- db engine (O.findFirstEntityBy DB.invocationTable (O.where_ (O.andExpr (DB.invocationOfRun key) openInvocations)))
      if fmap (Engineer.engineerIntent . DB.entity) engineer == Just Schedule.Running && isNothing unsettled
        then toPaused engine key stage (stopped <> " Its Engineer is running, so it continues from there.")
        else toAttention engine key stage (stopped <> " Resume to continue from there.")

-- | Tries again to settle the invocations of runs that are no longer active.
settleAbandoned :: Engine -> IO ()
settleAbandoned engine = do
  open <- db engine (O.findEntitiesBy DB.invocationTable (O.where_ openInvocations))
  for_ open $ \i -> do
    run <- maybe (pure Nothing) (db engine . O.findEntity DB.runTable) (E.invocationRunId (DB.entity i))
    -- A conversation's is retried by its own worker ('Lockstep.Conversation').
    unless (isNothing (E.invocationRunId (DB.entity i)) || maybe False (stageActive . E.runStage . DB.entity) run) $
      void (settleOpen engine i)

{- | Ends one invocation not known to have ended and records what is known:
settled, with the usage its stream reported (added to its run's, beyond what
was recorded already), once the provider and the VM confirm it ended;
otherwise unsettled. Whether it is settled.
-}
settleOpen :: Engine -> DB.Entity E.Invocation -> IO Bool
settleOpen engine i = do
  let
    invocation = DB.entity i
  -- A conversation's invocation has no run: it ran nowhere but at the provider.
  owner <- maybe (pure Nothing) (db engine . O.findEntity DB.runTable) (E.invocationRunId invocation)
  case (E.invocationRunId invocation, owner) of
    (Just _, Nothing) -> pure False
    _ -> do
      ended <- confirmEnded (engineMachinery engine) (maybe SettleProvider (\r -> settleOf (E.runProjectId (DB.entity r)) invocation) owner) (E.invocationExchangeOf invocation)
      receipt <- invocationEnding (E.invocationExchangeOf invocation)
      -- The input may predate another recovery or an acknowledgement. Decide
      -- consumption and usage deltas only from the current locked invocation.
      db engine . O.withTransaction $ do
        for_ (E.invocationAccount invocation) lockAccount
        found <-
          O.findFirstEntityBy DB.invocationTable $
            O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) (DB.entityKey i))
              <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)
        case DB.entity <$> found of
          Nothing -> pure False
          Just current | E.invocationState current == E.InvocationSettled -> pure True
          Just current -> do
            now <- liftIO Time.getCurrentTime
            let
              confirmed = endedConfirmed ended
              recorded = E.invocationUsage current
              complete = reportedComplete (endedUsage ended)
              usage = laterUsage recorded (reportedUsage (endedUsage ended))
              report
                | complete = E.UsageFinal
                | isJust usage = E.UsagePartial
                | otherwise = E.UsageNone
              added = maybe 0 usageTotal usage - maybe 0 usageTotal recorded
              charge = maybe 0 runCharge usage - maybe 0 runCharge recorded
              usageNote
                | complete = ""
                | isNothing usage = " Its usage is unknown: the provider reported none."
                | otherwise = " Its whole usage is unknown: the provider reported only part of it."
              settledWhere =
                case (E.invocationPlaceStopped current, E.invocationLease current) of
                  (Just stopped, _) -> " (by the provider; the verifier it worked in was confirmed stopped at " <> T.pack (Time.formatTime Time.defaultTimeLocale "%H:%M:%S UTC" stopped) <> ")"
                  (Nothing, Just _) -> " (by the provider, and in the verifier as started for its lease)"
                  _ -> ""
              published = E.invocationOutcome current == E.OutcomeIntegration
              incident = case receipt of
                Just (EndedIntegration reason) | not published -> Just reason
                _ -> Nothing
              outcome
                | published || isJust incident = E.OutcomeIntegration
                | not confirmed = E.OutcomeUnsettled
                | E.invocationState current == E.InvocationRunning = E.OutcomeInterrupted
                | otherwise = E.invocationOutcome current
              note
                | confirmed = "\nLockstep cancelled it and confirmed it ended" <> settledWhere <> "." <> usageNote
                | E.invocationState current == E.InvocationRunning = "\nLockstep could not confirm that this invocation, and every process it started, ended. Nothing new runs until it can."
                | otherwise = ""
              counted run =
                run
                  { E.runTokens = E.runTokens run + fromIntegral (max 0 added)
                  , E.runAllowanceUsed = (+ fromIntegral (max 0 charge)) <$> E.runAllowanceUsed run
                  , E.runUsageUnknown = E.runUsageUnknown run || not complete
                  }
            O.updateEntity DB.invocationTable (DB.entityKey i) $
              (withUsage usage current)
                { E.invocationState = if confirmed then E.InvocationSettled else E.InvocationUnsettled
                , E.invocationOutcome = outcome
                , E.invocationDetail = E.invocationDetail current <> maybe "" ("\n" <>) incident <> note
                , E.invocationFinishedAt = if confirmed then Just now else Nothing
                , E.invocationReported = Just report
                , E.invocationCostMicros = endedCostMicros ended <|> E.invocationCostMicros current
                }
            for_ owner $ \r -> do
              withRun (DB.entityKey r) counted
              unless confirmed (recordProviderWarning (DB.entityKey r) unconfirmedEnd)
            for_ incident $ \reason ->
              recordIntegrationIncident (E.invocationAccount current) (RoleIntegration reason Nothing)
            pure confirmed

-- | The usage known now: the later report, never less than what was recorded.
laterUsage :: Maybe Usage -> Maybe Usage -> Maybe Usage
laterUsage recorded reported =
  case (recorded, reported) of
    (Just a, Just b) -> Just (if usageTotal b >= usageTotal a then b else a)
    (a, Nothing) -> a
    (Nothing, b) -> b

withUsage :: Maybe Usage -> E.Invocation -> E.Invocation
withUsage usage invocation =
  invocation
    { E.invocationInputTokens = fmap (fromIntegral . usageInput) usage
    , E.invocationOutputTokens = fmap (fromIntegral . usageOutput) usage
    , E.invocationCacheWriteTokens = fmap (fromIntegral . usageCacheWrite) usage
    , E.invocationCacheReadTokens = fmap (fromIntegral . usageCacheRead) usage
    }

{- | Where an invocation's processes may still be: a Reviewer's only in its
verifier slot as started for its lease, and nowhere once that start was
confirmed stopped (recorded with the invocation when its lease ended); every
other role's in the project's development VM. A Reviewer recorded before
leases were kept is bound to no lease's start: its slot's VM must be
confirmed stopped.
-}
settleOf :: ProjectId -> E.Invocation -> Settle
settleOf project invocation =
  case (E.invocationRole invocation, E.invocationPlaceStopped invocation, E.invocationSlot invocation) of
    (Reviewer, Just _, _) -> SettleProvider
    (Reviewer, Nothing, slot) -> SettleVerifier (maybe 1 fromIntegral slot) (fromMaybe "" (E.invocationLease invocation))
    _ -> SettleDevelopment project

{- | Drives one run until it is no longer active: one step at a time, a
person's Stop or Pause honoured between steps (never during acceptance). A
step that fails unexpectedly moves the run to Needs attention.
-}
driveRun :: Engine -> RunId -> IO ()
driveRun engine key = do
  found <- db engine (O.findEntity DB.runTable key)
  case found of
    Nothing -> pure ()
    Just r -> do
      let
        run = DB.entity r
        stage = E.runStage run
      -- Its development VM is released by the scheduler, unless its Engineer goes on at once.
      if not (stageActive stage)
        then pure ()
        else do
          result <- trySync (stepChecked engine r)
          case result of
            Left e -> do
              engineLog engine ("engine: run " <> identityText key <> ": " <> T.pack (show e))
              toAttention engine key stage ("Lockstep hit an unexpected problem: " <> T.take 400 (T.pack (show e)))
            Right () -> pure ()
          driveRun engine key

{- | The action's failure, but never the service stopping the thread (an
asynchronous exception): that goes on, so a stopped engine stops, and what a
step left is recovered at the next start.
-}
trySync :: IO a -> IO (Either SomeException a)
trySync action = do
  result <- try action
  case result of
    Left e | isJust (fromException e :: Maybe SomeAsyncException) -> throwIO e
    _ -> pure result

{- | Before a step: the run's invocations are all known to have ended, a
person's Stop or Pause is honoured, and the run is still bound to what it
started on (otherwise it ends, or during acceptance a person decides).
-}
stepChecked :: Engine -> DB.Entity E.Run -> IO ()
stepChecked engine r = do
  let
    key = DB.entityKey r
    run = DB.entity r
    stage = E.runStage run
  open <- db engine (O.findEntitiesBy DB.invocationTable (O.where_ (O.andExpr (DB.invocationOfRun key) openInvocations)))
  settled <- traverse (settleOpen engine) open
  case () of
    _
      | not (L.and settled) ->
          toAttention engine key stage "An invocation of this run could not be confirmed ended (the provider, or a process it started in the VM). Nothing new runs until it is; Resume to try again."
      | stage /= Accepting && E.runStopRequested run -> finish engine key Stopped Ready "Stopped by you. Nothing from this run was accepted."
      | stage /= Accepting && E.runPauseRequested run -> toPaused engine key stage "Paused by you. Continue the Engineer to go on from here."
      | stage == Accepting -> acceptingStep engine r
      | otherwise -> do
          problem <- db engine (runBindingProblem run)
          case problem of
            Just reason -> finish engine key Failed Ready reason
            Nothing -> step engine r

step :: Engine -> DB.Entity E.Run -> IO ()
step engine r =
  case E.runStage (DB.entity r) of
    Planning -> planningStep engine r
    Implementing -> implementingStep engine r
    Verifying -> verifyingStep engine r
    Reviewing -> transition engine (DB.entityKey r) (\run -> run {E.runStage = Verifying})
    _ -> pure ()

-- Planning ---------------------------------------------------------------------------

{- | The Planner, given exactly the run's basis (R2-B3): the workspace is
restored to it on every planning entry, so it sees the project as accepted so
far (what earlier units added and what was there before) and nothing an
unaccepted attempt left. A revision is also given the Contract in force, why
it must change (the Implementer's evidence or a person's answer).
-}
planningStep :: Engine -> DB.Entity E.Run -> IO ()
planningStep engine r = do
  let
    key = DB.entityKey r
    run = DB.entity r
    project = E.runProjectId run
  previousRevision <- latestContract engine key
  case (E.runBinding run, E.runRevalidates run, previousRevision) of
    (Nothing, _, _) -> pure ()
    (Just _, Just accepted, Nothing) -> revalidationStep engine r accepted
    (Just binding, _, _) -> do
      prepared <- prepareDevelopment engine run (Just [])
      ready <- either (pure . Left) (const (readiness engine project binding)) prepared
      case ready of
        Left reason -> toAttention engine key Planning reason
        Right programs -> do
          own <- latestContract engine key
          {- A run with no Contract of its own yet revises the one its
          baseline was bound by ('E.runBaseline'): the Contract a revalidation
          planned afresh was accepted under, or the one an earlier run it
          continues was bound by. One that cannot be found is not treated as
          absent: nothing is planned. -}
          baseline <-
            case (own, E.runBaseline run) of
              (Nothing, Just authority) -> maybe (Left authority) (Right . Just) . listToMaybe . L.reverse <$> boundContracts engine authority
              _ -> pure (Right Nothing)
          case baseline of
            Left authority -> toAttention engine key Planning ("The Contract this run must revise (the one run " <> identityText authority <> " was bound by) could not be found, so a new Contract could not be checked against it. Nothing was sent to the model.")
            Right revised -> do
              brief <- unitBrief engine run binding
              let
                previous = maybe revised (Just . DB.entity) own
              heard <-
                askRole
                  engine
                  r
                  Planner
                  (DevelopmentOf project)
                  (fmap (E.contractRevision . DB.entity) own)
                  (jsonSchema contractSchema)
                  plannerSystem
                  (plannerPrompt brief programs (fmap E.contractBody previous) (E.runFeedback run))
                  1800
                  contractSchema
              for_ heard (settleContract engine r binding previous)

{- | A revalidation (after work it stands on was corrected and accepted
again): no Planner. The Contract the unit's accepted run was last bound by is
bound again, unchanged and recorded as such, and the current head itself is
the candidate, so verification runs every one of its checks on it. If they
pass, the result is accepted with no change; if not, the Implementer makes
them pass ('verifyHeld'). It is only the same obligations while they are
exactly as they were: its protected tests in the current head byte for byte
as the Contract has them, and the project's own build and test commands (its
mandatory checks) as they were. Otherwise the unit is planned afresh, the
Planner told why: a new Contract, bound by the usual rules against the
accepted one, is the governed way to change them. When the accepted run's
Contract cannot be found, nothing is planned: the run waits for a person.
Once a revision binds, the run is no longer a revalidation ('settleContract').
-}
revalidationStep :: Engine -> DB.Entity E.Run -> RunId -> IO ()
revalidationStep engine r accepted = do
  let
    key = DB.entityKey r
    run = DB.entity r
  bound <- boundContracts engine accepted
  previous <- db engine (O.findEntity DB.runTable accepted)
  repository <- repositoryPathOf engine (E.runProjectId run)
  now <- Time.getCurrentTime
  let
    configurationOf = fmap (\b -> (configBuildCommand (E.bindingConfiguration b), configTestCommand (E.bindingConfiguration b))) . E.runBinding
    commandsChanged = (configurationOf . DB.entity =<< previous) /= configurationOf run
    afresh reason =
      transition engine key $ \current ->
        current
          { E.runRevalidates = Nothing
          , E.runBaseline = Just accepted
          , E.runMessage = reason <> " It is planned afresh, as a revision of the Contract it was accepted under."
          , E.runFeedback = reason <> " Plan this Work Unit afresh on the project as it is now, revising the Contract it was accepted under: what it must do has not changed, and any obligation you drop or weaken must be justified."
          }
  case L.reverse bound of
    -- Its accepted Contract is the authority for what it must do: missing, nothing is planned as if there were none.
    [] -> toAttention engine key Planning ("The Contract the accepted run " <> identityText accepted <> " was bound by could not be found, so its work cannot be revalidated or revised against it. Nothing was sent to the model. Stop this run; its Work Unit waits in Ready.")
    contract : _
      | commandsChanged -> afresh "The project's build or test command changed since this work was accepted, so its accepted Contract's mandatory checks are not the project's any more."
      | otherwise -> do
          frames <- maybe (pure (Left "the project's repository is missing")) (\path -> first framesProblemText <$> commitFrames path (E.runBasis run) []) repository
          let
            protected = [ProtectedFile (testPath t) (TE.encodeUtf8 (testContent t)) | t <- contractTests (E.contractBody contract)]
          case frames of
            Left reason -> toAttention engine key Planning ("The current development head could not be read to revalidate the accepted work: " <> reason)
            Right files
              | broken <- protectedIntact protected files
              , not (L.null broken) ->
                  afresh ("Protected tests of its accepted Contract changed or were removed in the current development head (" <> T.intercalate ", " broken <> "), so its obligations are not the ones it was accepted under.")
              | otherwise -> bindAgain contract now
 where
  bindAgain contract now = do
    let
      key = DB.entityKey r
      run = DB.entity r
    db engine . O.withTransaction $ do
      void . O.insertEntity DB.contractTable $
        E.ContractRevision
          { E.contractRunId = key
          , E.contractRevision = 1
          , E.contractBody = E.contractBody contract
          , E.contractReason = "Revalidation: the Contract of the accepted run " <> identityText accepted <> " (revision " <> T.pack (show (E.contractRevision contract)) <> "), unchanged (its protected tests and the project's build and test commands as they were), checked again on the current development head after work it stands on was corrected."
          , E.contractTestFirst = E.contractTestFirst contract
          , E.contractScrutiny = ""
          , E.contractPending = False
          , E.contractApprovedBy = E.contractApprovedBy contract
          }
      withRun key $ \current ->
        current
          { E.runStage = Verifying
          , E.runStageSince = now
          , E.runCandidate = Just (E.runBasis run)
          , E.runMessage = "Revalidating the accepted work on the current development head."
          }

{- | Whether the project's VM has every program its build and test commands
run, checked before any model call: a missing one asks a person, saying how
to provide it (through Docker, or the VMs' image). And
which of the usual toolchains it has, for the Planner.
-}
readiness :: Engine -> ProjectId -> E.RunBinding -> IO (Either T.Text [(T.Text, Bool)])
readiness engine project binding = do
  let
    config = E.bindingConfiguration binding
    needed = L.nub (commandPrograms (configBuildCommand config) <> commandPrograms (configTestCommand config))
  found <- programsAt (engineMachinery engine) (DevelopmentOf project) (L.nub (needed <> toolchainPrograms))
  pure $ case found of
    Left reason -> Left ("Lockstep could not check that the project's VM has the programs its commands run: " <> reason)
    Right answer ->
      case [p | p <- needed, L.lookup p answer /= Just True] of
        [] -> Right answer
        missing ->
          Left
            ( "The project's VM does not have "
                <> T.intercalate ", " missing
                <> ", which its build or test command runs directly in the VM. Run the command through Docker instead (the VMs have Docker and reach package registries), or add the Ubuntu packages that provide it to the VMs' image (on the computer running Lockstep: ./lockstep vm-image PACKAGE...) and Resume; or Stop this run, change the project's build or test command, and Start again. Nothing was sent to the model."
            )

{- | Whether the Planner's Contract binds (R2-B5): it must pass the kernel's
rules against the Work Unit's criteria as the run started on them; the
project's own build and test become binding checks; a revision's changes
must be justified; the behavior checks must fail on the basis with the
protected tests (test first). Then it binds, or, when it changes what was
agreed, waits for a person's approval.
-}
settleContract :: Engine -> DB.Entity E.Run -> E.RunBinding -> Maybe E.ContractRevision -> Contract -> IO ()
settleContract engine r binding previous answer = do
  let
    key = DB.entityKey r
    run = DB.entity r
    config = E.bindingConfiguration binding
    criteria = fmap fst (unitObligations (E.bindingTitle binding) (E.bindingAcceptance binding))
    effective = answer {contractChecks = contractChecks answer <> projectChecks (configBuildCommand config) (configTestCommand config)}
    revision =
      case previous of
        Nothing -> Right Additive
        Just old -> revisionOf (contractObligations (E.contractBody old)) (contractObligations effective) (contractSupersessions answer)
  case (contractRefusal criteria (contractObligations answer), revision) of
    (Just reason, _) -> unreadable engine key Planner ("The Supervisor refused the Contract: " <> reason)
    (Nothing, Left reason) -> unreadable engine key Planner ("The Supervisor refused the revision: " <> reason)
    (Nothing, Right how) -> do
      red <- testFirst engine r effective
      case red of
        Left (TestFirstRefused reason) -> unreadable engine key Planner ("The Supervisor refused the Contract: " <> reason)
        Left (TestFirstUnavailable reason) -> toAttention engine key Planning ("The protected tests could not be run on the project before the work: " <> reason)
        Left TestFirstInterrupted -> pure ()
        Right evidence -> do
          let
            (scrutiny, pending) =
              case how of
                Additive -> ([], False)
                Refined changes -> (changes, False)
                NeedsPerson changes -> (changes, True)
          numbered <- nextRevisionNumber engine key
          now <- Time.getCurrentTime
          db engine . O.withTransaction $ do
            void . O.insertEntity DB.contractTable $
              E.ContractRevision
                { E.contractRunId = key
                , E.contractRevision = numbered
                , E.contractBody = effective
                , E.contractReason = if isJust previous then E.runFeedback run else "The first Contract."
                , E.contractTestFirst = evidence
                , E.contractScrutiny = T.unlines scrutiny
                , E.contractPending = pending
                , E.contractApprovedBy = Nothing
                }
            withRun key $ \current ->
              if pending
                then current {E.runPendingRevision = Just numbered}
                else
                  current
                    { E.runStage = Implementing
                    , E.runStageSince = now
                    , E.runAttempts = 0
                    , E.runFeedback = ""
                    , E.runMessage = contractSummary effective
                    , E.runPendingRevision = Nothing
                    , -- A revalidation whose Contract is revised is not one any more ('E.runRevalidates'): its new obligations are verified and reviewed, here or in a run that continues it.
                      E.runRevalidates = Nothing
                    }
          when pending $
            toAttention engine key Planning $
              "Contract revision "
                <> T.pack (show numbered)
                <> " changes what was agreed, so it binds only once you approve it: "
                <> T.intercalate "; " scrutiny
                <> ". Approve it, or answer to have it revised again."

data TestFirstProblem
  = -- | the Contract does not show the behavior is missing: the Planner is told
    TestFirstRefused T.Text
  | -- | the verifier could not run them: a person is asked
    TestFirstUnavailable T.Text
  | {- | the run's person stopped or paused it while it waited for a verifier
    slot: the Contract is not recorded, and the Planner is asked again when it goes on
    -}
    TestFirstInterrupted

{- | Test first (R2-B5): in a fresh verifier holding the basis with the
protected tests added (protected from the checks, as for a candidate), every
check that shows a behavior change must fail by its own verdict (a nonzero
exit, not a timeout): one that passes there shows nothing about the work.
The results are recorded as the run's checks of attempt 0 on the basis, and
summarized for the Reviewer.
-}
testFirst :: Engine -> DB.Entity E.Run -> Contract -> IO (Either TestFirstProblem T.Text)
testFirst engine r contract = do
  let
    run = DB.entity r
    machinery = engineMachinery engine
  repository <- repositoryPathOf engine (E.runProjectId run)
  -- Every Contract's protected tests must fit the project's files, whether or not any check runs now.
  frames <- maybe (pure (Left (FramesUnreadable "the project's repository is missing"))) (\path -> commitFrames path (E.runBasis run) (protectedFiles contract)) repository
  case (frames, behaviorChecks (contractObligations contract)) of
    (Left (FramesConflict paths), _) ->
      pure (Left (TestFirstRefused ("the protected tests cannot be put in place: " <> conflictText paths <> ". Give each protected test a path of its own, beneath directories of the project, never beneath a file or link.")))
    (Left (FramesUnreadable reason), _) -> pure (Left (TestFirstUnavailable reason))
    (Right _, []) -> pure (Right "")
    (Right basis, checks) -> do
      held <-
        -- A Pause waits until the Contract is bound: the Planner's answer, already paid for, would be lost.
        retryVerifier engine (DB.entityKey r) E.runStopRequested $ \slot -> do
          restored <- restoreIn machinery (Verifier slot) (encodeFrames basis)
          case restored of
            Left reason -> pure (Left reason)
            Right () -> do
              ran <- isolatedChecks engine slot (declaredOutputs (contractObligations contract)) (recordCheck engine slot (DB.entityKey r) 0 (E.runBasis run) BeforeWork) checks
              pure $ do
                results <- ran
                case [line | Recorded verdict _ line <- results, verdict `L.elem` [E.CheckError, E.CheckTimedOut]] of
                  problem : _ -> Left problem
                  [] -> Right (L.zip checks results)
      pure $ case held of
        VerifierUnavailable reason -> Left (TestFirstUnavailable reason)
        VerifierInterrupted -> Left TestFirstInterrupted
        Verified results ->
          let
            passing = [checkName c | (c, Recorded E.CheckPassedFirst _ _) <- results]
            otherwise' = [checkName c <> " (it was to fail with: " <> fromMaybe "" (checkFailsWith c) <> ")" | (c, Recorded E.CheckFailedOtherwise _ _) <- results]
            inconclusive = [checkName c | (c, Recorded outcome _ _) <- results, outcome `L.notElem` [E.CheckPassedFirst, E.CheckFailedFirst, E.CheckFailedOtherwise]]
            summary = T.unlines [line | (_, Recorded _ _ line) <- results]
          in
            case () of
              _
                | not (L.null passing) ->
                    Left (TestFirstRefused ("these behavior checks already pass on the project before the work, so they do not show the behavior is missing: " <> T.intercalate ", " passing <> ". Make the protected tests encode the new behavior."))
                | not (L.null otherwise') ->
                    Left (TestFirstRefused ("these behavior checks failed on the project before the work, but not with the failure they state, so the failure does not show the behavior is missing (it may not build, a tool may be missing, or a test may error before it asserts): " <> T.intercalate ", " otherwise' <> ". Make each fail only for the missing behavior, or state the failure it shows. What the checks printed:\n" <> summary))
                | not (L.null inconclusive) ->
                    Left (TestFirstRefused ("these behavior checks did not fail by their own verdict on the project before the work (they timed out or could not run): " <> T.intercalate ", " inconclusive <> "."))
                | otherwise -> Right summary

nextRevisionNumber :: Engine -> RunId -> IO Int32
nextRevisionNumber engine key = do
  latest <-
    db engine $
      O.findFirstEntityBy DB.contractTable $
        O.where_ (O.fieldEquals DB.contractRunField key)
          <> O.orderBy (O.orderByField DB.contractRevisionField O.descendingOrder)
  pure (maybe 1 ((+ 1) . E.contractRevision . DB.entity) latest)

protectedFiles :: Contract -> [(T.Text, BS.ByteString)]
protectedFiles contract =
  [(testPath t, TE.encodeUtf8 (testContent t)) | t <- contractTests contract]

-- Implementing -----------------------------------------------------------------------

implementingStep :: Engine -> DB.Entity E.Run -> IO ()
implementingStep engine r = do
  let
    key = DB.entityKey r
    run = DB.entity r
    project = E.runProjectId run
  found <- latestContract engine key
  case (found, E.runBinding run) of
    (Just c, Just binding) -> do
      let
        contract = E.contractBody (DB.entity c)
        attempt = fromIntegral (E.runAttempts run) + 1
      -- A first attempt of a Contract starts from the basis with the protected tests in place.
      prepared <- prepareDevelopment engine run (if E.runAttempts run == 0 then Just (protectedFiles contract) else Nothing)
      case prepared of
        Left reason -> toAttention engine key Implementing reason
        Right () -> do
          brief <- unitBrief engine run binding
          heard <-
            askRole
              engine
              r
              Implementer
              (DevelopmentOf project)
              (Just (E.contractRevision (DB.entity c)))
              (jsonSchema implementerSchema)
              implementerSystem
              (implementerPrompt brief contract attempt (E.runFeedback run))
              3600
              implementerSchema
          for_ heard $ \answer -> do
            let
              counters = (E.runCounters run) {countAttempts = attempt}
              policy = E.runPolicy run
              (next, after) = afterImplementer policy counters (implementerOutcome answer) (implementerDetail answer)
              summary = implementerSummary answer
            case next of
              Verify -> do
                candidate <- makeCandidate engine run contract attempt
                case candidate of
                  Right commit -> do
                    now <- Time.getCurrentTime
                    transition engine key $ \current ->
                      current
                        { E.runStage = Verifying
                        , E.runPendingAttempt = Just (fromIntegral attempt)
                        , E.runStageSince = now
                        , E.runCandidate = Just commit
                        , E.runMessage = summary
                        }
                  Left (CandidateRefused reason) -> decide engine key Implementing (afterCandidateRefused policy after reason) summary
                  Left (NotWritable reason) -> toAttention engine key Implementing reason
                  Left (Unbound reason) -> finish engine key Failed Ready reason
              _ -> decide engine key Implementing (next, after) summary
    _ -> transition engine key (\current -> current {E.runStage = Planning})

data CandidateProblem
  = -- | the Implementer's work is refused, with the reason it is told
    CandidateRefused T.Text
  | -- | the repository may not be written now (a person is asked)
    NotWritable T.Text
  | -- | what the run was started on changed: it ends
    Unbound T.Text

{- | The candidate: the development workspace as the guest collects it, checked
(protected tests intact, only files in the Contract's scope or its protected
tests, only files Lockstep commits, within limits) and committed on top of the
basis, at the write boundary ('atWriteBoundary'). Nothing the VM says is
trusted beyond the bytes it sends.
-}
makeCandidate :: Engine -> E.Run -> Contract -> Int -> IO (Either CandidateProblem CommitId)
makeCandidate engine run contract attempt = do
  collected <- collectFrom (engineMachinery engine) (DevelopmentOf (E.runProjectId run))
  repository <- repositoryPathOf engine (E.runProjectId run)
  case (collected >>= parseFrames frameLimits, repository) of
    (Left reason, _) -> pure (Left (CandidateRefused ("the workspace could not be collected (" <> reason <> ")")))
    (_, Nothing) -> pure (Left (NotWritable "The project's repository is missing."))
    (Right frames, Just path) -> do
      let
        protected = [ProtectedFile (testPath t) (TE.encodeUtf8 (testContent t)) | t <- contractTests contract]
        broken = protectedIntact protected frames
      if not (L.null broken)
        then pure (Left (CandidateRefused ("it changed or removed protected tests: " <> T.intercalate ", " broken)))
        else do
          listed <- treeEntries path (commitIdText (E.runBasis run))
          case listed of
            Left code -> pure (Left (NotWritable ("Git could not read the basis (" <> code <> ").")))
            Right (entries, _) ->
              case Candidate.classify 2000 (32 * 1048576) entries [(f, blobId (frameBytes f)) | f <- frames] of
                Left code -> pure (Left (CandidateRefused (candidateRefusal code)))
                Right [] -> pure (Left (CandidateRefused "it changes nothing"))
                Right changes -> do
                  let
                    allowed p = inScope (contractScope contract) p || p `L.elem` fmap testPath (contractTests contract)
                    outside = [changePath c | c <- changes, not (allowed (changePath c))]
                  if not (L.null outside)
                    then pure (Left (CandidateRefused ("it changes files outside the Contract's scope: " <> T.intercalate ", " (L.take 20 outside))))
                    else do
                      now <- Time.getCurrentTime
                      title <- unitTitle engine (E.runUnitId run)
                      askedAgain engine (E.runProjectId run)
                      written <-
                        atWriteBoundary engine run (E.runBasis run) $
                          commitChanges
                            path
                            (commitIdText (E.runBasis run))
                            changes
                            CommitMeta
                              { metaMessage = title <> "\n\nCandidate of Lockstep attempt " <> T.pack (show attempt) <> ".\n"
                              , metaEpoch = floor (utcTimeToPOSIXSeconds now)
                              }
                      pure $ case written of
                        Left problem -> Left problem
                        Right committed ->
                          case committed >>= maybe (Left "commit-invalid") Right . commitIdFromText of
                            Left code -> Left (NotWritable ("Git could not commit the candidate (" <> code <> ")."))
                            Right commit -> Right commit

candidateRefusal :: T.Text -> T.Text
candidateRefusal code
  | code == "special-file" = "it adds or changes a symbolic link, which Lockstep does not commit"
  | code == "changes-too-many" = "it changes more than 2000 files"
  | code == "changes-too-large" = "its changes are larger than 32 MiB"
  | otherwise = "it was refused (" <> code <> ")"

{- | The write boundary (R2-B7): in one transaction with folders and the
project locked (so no folder change, configuration change, correction or
other run can come between), the run's binding is checked again and the
repository admitted with its development branch at the expected commit; only
then is the write done.
-}
atWriteBoundary :: Engine -> E.Run -> CommitId -> IO a -> IO (Either CandidateProblem a)
atWriteBoundary engine run expected write =
  db engine . O.withTransaction $ do
    lockFolders
    lockProjectRow (E.runProjectId run)
    problem <- runBindingProblem run
    case problem of
      Just reason -> pure (Left (Unbound reason))
      Nothing -> do
        admitted <- admit (engineState engine) (E.runProjectId run)
        case admitted of
          Left reason -> pure (Left (NotWritable ("The repository may not be written now: " <> reason)))
          Right a
            | admittedHead a /= expected -> pure (Left (Unbound movedBranch))
            | otherwise -> Right <$> liftIO write

movedBranch :: T.Text
movedBranch =
  "The project's development branch moved while this run worked, so its result no longer fits and was not accepted. Start the Work Unit again."

-- Verifying and reviewing ---------------------------------------------------------------

{- | In a verifier made fresh for this candidate: restore exactly the
candidate, run every check (confirming after each that the candidate is
unchanged), fetch the artifact, list what the checks generated; then the
review, in the same verifier. The verifier is stopped (its disk discarded)
afterwards, whatever happened.
-}
verifyingStep :: Engine -> DB.Entity E.Run -> IO ()
verifyingStep engine r = do
  let
    key = DB.entityKey r
    run = DB.entity r
  found <- latestContract engine key
  case (found, E.runCandidate run) of
    (Just c, Just candidate) -> do
      held <- retryVerifier engine key (\current -> E.runStopRequested current || E.runPauseRequested current) (\slot -> verifyHeld engine r slot (DB.entity c) candidate)
      case held of
        VerifierUnavailable reason -> toAttention engine key Verifying ("Candidate preserved. " <> reason)
        VerifierInterrupted -> pure () -- a person's Stop or Pause: the driver honours it next
        Verified () -> pure ()
    _ -> transition engine key (\current -> current {E.runStage = Implementing})

type role Verification representational

-- Each retry releases the lease first. No model call, workspace or
-- writable container state crosses this boundary.
retryVerifier :: Engine -> RunId -> (E.Run -> Bool) -> (Int -> IO (Either T.Text a)) -> IO (Verification a)
retryVerifier engine key interrupted action =
  tryAgain [2000000, 8000000]
 where
  tryAgain delays = do
    result <- withVerifier engine key interrupted action
    case result of
      VerifierInterrupted -> pure VerifierInterrupted
      Verified (Right value) -> pure (Verified value)
      Verified (Left reason) -> failed delays reason
      VerifierUnavailable reason -> failed delays ("Verifier startup — " <> reason)
  failed delays reason =
    case delays of
      [] -> pure (VerifierUnavailable (reason <> "\nVerification could not finish after three tries. No implementation attempt charged. Check the reported resource or registry. Resume when it is available to retry the same input."))
      delay : rest -> do
        setWaiting engine key ("Retrying independent verification. " <> reason)
        threadDelay delay
        tryAgain rest

-- | What came of waiting for a verifier slot.
data Verification a
  = Verified a
  | -- | a slot was leased, but its VM could not be made fresh
    VerifierUnavailable T.Text
  | -- | the run's person stopped or paused it while it waited for a slot
    VerifierInterrupted

{- | A verifier slot for this run alone: it waits (visibly, the run saying
so, and only while the run is not interrupted) until one of the
installation's slots is free, leases it
('claimLease'), has its VM newly started for the lease and confirmed fresh,
and stops it (confirmed) afterwards whatever happened. Only this lease is
released, and the slot is free again only once its stop was confirmed;
otherwise it stays unconfirmed, and no run uses it until it is.
-}
withVerifier :: Engine -> RunId -> (E.Run -> Bool) -> (Int -> IO a) -> IO (Verification a)
withVerifier engine key interrupted action =
  wait
 where
  machinery = engineMachinery engine
  wait = do
    found <- db engine (O.findEntity DB.runTable key)
    case found of
      Just f | not (interrupted (DB.entity f)) -> do
        lease <- db engine (claimLease key)
        case lease of
          Nothing -> do
            setWaiting engine key "Waiting for a verifier slot: every one is in use."
            threadDelay 2000000
            wait
          Just (slot, token) -> do
            setWaiting engine key ""
            held <- acquireVerifier machinery (fromIntegral slot) token
            case held of
              Left reason -> do
                release slot token
                pure (VerifierUnavailable reason)
              Right () -> (Verified <$> action (fromIntegral slot)) `finally` release slot token
      _ -> VerifierInterrupted <$ setWaiting engine key ""
  release slot token = do
    stopped <- releaseVerifier machinery (fromIntegral slot) token
    case stopped of
      Left reason -> engineLog engine ("engine: run " <> identityText key <> ": verifier slot " <> T.pack (show slot) <> " could not be confirmed stopped: " <> reason)
      Right () -> pure ()
    void (db engine (releaseLease slot token stopped))

-- | What the run waits for now (nothing: empty), recorded only when it changes.
setWaiting :: Engine -> RunId -> T.Text -> IO ()
setWaiting engine key waiting = do
  found <- db engine (O.findEntity DB.runTable key)
  when (fmap (E.runWaiting . DB.entity) found /= Just waiting && isJust found) $
    transition engine key (\current -> current {E.runWaiting = waiting})

verifyHeld :: Engine -> DB.Entity E.Run -> Int -> E.ContractRevision -> CommitId -> IO (Either T.Text ())
verifyHeld engine r slot revision candidate = do
  let
    key = DB.entityKey r
    run = DB.entity r
    machinery = engineMachinery engine
    contract = E.contractBody revision
    attempt = fromMaybe (E.runAttempts run) (E.runPendingAttempt run)
  repository <- repositoryPathOf engine (E.runProjectId run)
  frames <- maybe (pure (Left "the project's repository is missing")) (\path -> first framesProblemText <$> commitFrames path candidate []) repository
  restored <- either (pure . Left) (restoreIn machinery (Verifier slot) . encodeFrames) frames
  case restored of
    Left reason -> pure (Left ("Verifier preparation — " <> reason))
    Right () -> do
      results <- runChecks engine slot key attempt candidate (declaredOutputs (contractObligations contract)) (contractChecks contract)
      let
        rejected = [line | Recorded E.CheckFailed _ line <- results]
        unavailable = [line | Recorded outcome _ line <- results, outcome `L.elem` [E.CheckError, E.CheckTimedOut]]
        failed = rejected <> unavailable
      case (rejected, unavailable) of
        ([], reason : _) -> pure (Left reason)
        _ -> do
          artifact <-
            case (failed, contractArtifact contract) of
              ([], Just path) -> fetchArtifact engine slot key attempt candidate (E.contractRevision revision) path
              _ -> pure (Right Nothing)
          let
            operation = "Artifact collection — " <> fromMaybe "" (contractArtifact contract) <> ": "
          case artifact of
            Left (TransferFailed reason) -> pure (Left (operation <> reason))
            Left ArtifactTooLarge -> do
              toAttention engine key Verifying (operation <> "exceeds the 2 GiB transfer policy. Candidate preserved. No implementation attempt charged. Review the installation limit before resuming verification.")
              pure (Right ())
            _ -> do
              outputs <- generatedIn machinery (Verifier slot)
              let
                failure =
                  case (failed, artifact) of
                    ([], Right _) -> Nothing
                    ([], Left UnreadableArtifact) -> Just (operation <> "the check account cannot read the output. Make the file readable by that account and its parent directories searchable.")
                    ([], Left _) -> Just ("The check did not produce the required workspace file " <> fromMaybe "" (contractArtifact contract) <> ".")
                    _ -> Just (T.intercalate "\n\n" failed)
                (next, after) = afterChecks (E.runPolicy run) ((E.runCounters run) {countAttempts = fromIntegral attempt}) failure
                checks = T.unlines [line | Recorded _ _ line <- results]
              now <- Time.getCurrentTime
              case next of
                {- A revalidation whose candidate is the current head itself changes no
                code: the accepted work passed every check of its Contract again on
                top of what changed beneath it, and there is nothing new to review. -}
                Review | isJust (E.runRevalidates run) && candidate == E.runBasis run ->
                  transition engine key . accepting $ \current ->
                    (setCounters after current)
                      { E.runStage = Accepting
                      , E.runStageSince = now
                      , E.runArtifact = fromRight Nothing artifact
                      , E.runOutputs = T.unlines outputs
                      , E.runMessage = "Revalidated: every check of its accepted Contract passes on the current development head; no change was needed."
                      }
                Review -> do
                  transition engine key $ \current ->
                    (setCounters after current)
                      { E.runStage = Reviewing
                      , E.runStageSince = now
                      , E.runArtifact = fromRight Nothing artifact
                      , E.runOutputs = T.unlines outputs
                      }
                  reviewWhileHeld engine slot key revision candidate checks (T.unlines outputs)
                _
                  | isJust (E.runRevalidates run) && candidate == E.runBasis run ->
                      -- The accepted work no longer holds on the current head: the Implementer makes it hold, under the same Contract.
                      decide engine key Implementing (next, after) "Revalidation failed: the accepted work no longer passes its checks on the current development head."
                  | otherwise -> decide engine key Implementing (next, after) "Independent verification failed."
              pure (Right ())

{- | The checks in order, each followed by confirming that the candidate's
files are as restored (R2-B4): a check that changed them (or whose effect
cannot be confirmed) ends verification, so no later check and no review sees
anything but the exact candidate. Outputs the checks leave beside it (files
the candidate does not have) are allowed and listed.
-}
runChecks :: Engine -> Int -> RunId -> Int32 -> CommitId -> [T.Text] -> [ContractCheck] -> IO [Recorded]
runChecks engine slot key attempt candidate keep =
  go []
 where
  go done checks =
    case checks of
      [] -> pure (L.reverse done)
      check : rest -> do
        cleaned <- leftBefore engine slot keep (L.null done) check
        case cleaned of
          Left reason -> pure (L.reverse (Recorded E.CheckError Nothing reason : done))
          Right () -> do
            recorded <- recordCheck engine slot key attempt candidate OnCandidate check
            intact <- intactIn (engineMachinery engine) (Verifier slot)
            case intact of
              Right [] -> go (recorded : done) rest
              Right changed ->
                let
                  reason = "The check " <> checkName check <> " changed the candidate's own files (" <> T.intercalate ", " (L.take 20 changed) <> "), so the candidate was not verified as it is. Checks may only add files beside it."
                in
                  pure (L.reverse (Recorded E.CheckFailed Nothing reason : recorded : done))
              Left reason ->
                let
                  message = "Whether the check " <> checkName check <> " changed the candidate could not be confirmed: " <> reason
                in
                  pure (L.reverse (Recorded E.CheckError Nothing message : recorded : done))

{- | The checks in order, as 'runChecks' runs them, each starting from the
workspace as restored and the declared outputs: what it gives for each check,
or why one could not run so.
-}
isolatedChecks :: Engine -> Int -> [T.Text] -> (ContractCheck -> IO a) -> [ContractCheck] -> IO (Either T.Text [a])
isolatedChecks engine slot keep each =
  go []
 where
  go done checks =
    case checks of
      [] -> pure (Right (L.reverse done))
      check : rest -> do
        cleaned <- leftBefore engine slot keep (L.null done) check
        case cleaned of
          Left reason -> pure (Left reason)
          Right () -> each check >>= \result -> go (result : done) rest

{- | Before every check but the first, what the earlier checks left beside
the workspace's files is removed, but the declared outputs (R2-B4), so no
check's leftovers become another's inputs.
-}
leftBefore :: Engine -> Int -> [T.Text] -> Bool -> ContractCheck -> IO (Either T.Text ())
leftBefore engine slot keep isFirst check
  | isFirst = pure (Right ())
  | otherwise = do
      cleaned <- cleanIn (engineMachinery engine) (Verifier slot) keep
      pure $ case cleaned of
        Right _ -> Right ()
        Left reason -> Left ("What the checks before " <> checkName check <> " left could not be removed, so it was not run: " <> reason)

-- | A check as recorded: its outcome, exit status and a summary line for the next role.
data Recorded
  = Recorded E.CheckOutcome (Maybe Int) T.Text

-- | Whether a check runs on the basis before the work (test first) or on a candidate.
data CheckPhase
  = BeforeWork
  | OnCandidate
  deriving (Eq)

{- | One check, recorded with the exit status SSH reported for it. On a
candidate the outcome is passed, failed, timed-out or error; in the
test-first run on the basis it is failed-first (failed, with the failure the
check states, as required), failed-otherwise (failed some other way),
passed-first, or as above.
-}
recordCheck :: Engine -> Int -> RunId -> Int32 -> CommitId -> CheckPhase -> ContractCheck -> IO Recorded
recordCheck engine slot key attempt commit phase check = do
  result <- checkIn (engineMachinery engine) slot (checkCommand check) 1200
  let
    beforeWork = phase == BeforeWork
    (raw, exitStatus, out, err, millis) =
      case result of
        Left reason -> (E.CheckError, Nothing, "", reason, 0)
        Right res ->
          case resultOutcome res of
            Exited 0 -> (if beforeWork then E.CheckPassedFirst else E.CheckPassed, Just 0, decoded (resultStdout res), decoded (resultStderr res), resultMillis res)
            Exited n | n == 124 || n == 137 -> (E.CheckTimedOut, Just n, decoded (resultStdout res), decoded (resultStderr res), resultMillis res)
            Exited n
              | not beforeWork -> (E.CheckFailed, Just n, decoded (resultStdout res), decoded (resultStderr res), resultMillis res)
              -- Before the work, a failure counts only as the one the check states (R2-B5).
              | failsAsStated check (decoded (resultStdout res) <> "\n" <> decoded (resultStderr res)) -> (E.CheckFailedFirst, Just n, decoded (resultStdout res), decoded (resultStderr res), resultMillis res)
              | otherwise -> (E.CheckFailedOtherwise, Just n, decoded (resultStdout res), decoded (resultStderr res), resultMillis res)
            other -> (E.CheckError, Nothing, decoded (resultStdout res), T.pack (show other), resultMillis res)
    (infrastructure, diagnostic) = checkFailure (out <> "\n" <> err)
    operation
      | T.length (checkCommand check) <= 96 && not (T.any (== '\n') (checkCommand check)) = checkName check <> " (" <> checkCommand check <> ")"
      | otherwise = checkName check
    outcome
      | raw `L.elem` [E.CheckFailed, E.CheckFailedOtherwise, E.CheckFailedFirst] && infrastructure = E.CheckError
      | otherwise = raw
    summary = case outcome of
      E.CheckPassed -> ""
      E.CheckFailedFirst -> ""
      E.CheckTimedOut -> "Execution deadline or process kill. " <> diagnostic
      E.CheckFailed | T.null (T.strip (out <> err)) -> "Check failed without diagnostic output."
      E.CheckError | T.null (T.strip (out <> err)) -> "Inconclusive check — no diagnostic was emitted. Inspect the command and its environment."
      E.CheckError | raw == E.CheckError -> "Execution environment — " <> T.takeEnd 500 err
      _ -> diagnostic
  db engine . void . O.insertEntity DB.checkResultTable $
    E.CheckResult
      { E.checkRunId = key
      , E.checkAttempt = attempt
      , E.checkCandidate = commit
      , E.checkName = checkName check
      , E.checkCommand = checkCommand check
      , E.checkOutcome = outcome
      , E.checkExit = fmap fromIntegral exitStatus
      , E.checkStdout = out
      , E.checkStderr = err
      , E.checkMillis = fromIntegral millis
      }
  pure . Recorded outcome exitStatus $
    T.unlines
      [ summary
      , "Check " <> operation <> " — " <> E.checkOutcomeText outcome <> maybe "" (\n -> ", exit status " <> T.pack (show n)) exitStatus
      ]
 where
  decoded = TE.decodeUtf8With lenientDecode

{- | The Contract's artifact, fetched from the verifier, kept under the state
directory by its SHA-256 and recorded with the attempt, candidate and
Contract revision whose verification built it (R2-B4): its file name, or why
there is none.
-}
fetchArtifact :: Engine -> Int -> RunId -> Int32 -> CommitId -> Int32 -> T.Text -> IO (Either ArtifactFailure (Maybe T.Text))
fetchArtifact engine slot key attempt candidate revision path =
  case plainName (T.pack (takeFileName (T.unpack path))) of
    Nothing -> pure (Left MissingArtifact)
    Just name -> do
      result <- trySync $ do
        createDirectoryIfMissing True directory
        bracket (openBinaryTempFile directory ".transfer") cleanup $ \(temporary, output) -> do
          fetched <- fetchFrom (engineMachinery engine) slot path output
          case fetched of
            Left reason -> pure (Left reason)
            Right (size, digest) ->
              case artifactPath (engineState engine) key digest of
                Nothing -> pure (Left (TransferFailed "invalid SHA-256 from verifier"))
                Just file -> do
                  hClose output
                  renameFile temporary file
                  db engine . void . O.insertEntity DB.artifactTable $
                    E.Artifact
                      { E.artifactRunId = key
                      , E.artifactAttempt = attempt
                      , E.artifactCandidate = candidate
                      , E.artifactContract = revision
                      , E.artifactName = name
                      , E.artifactSha256 = digest
                      , E.artifactSize = size
                      }
                  pure (Right (Just name))
      pure $ case result of
        Left err -> Left (TransferFailed ("transfer or storage failed: " <> T.take 400 (T.pack (show err))))
        Right stored -> stored
 where
  directory = artifactDirectory (engineState engine) key
  cleanup (temporary, output) =
    hClose output `finally` catchIOError (removeFile temporary) (\err -> unless (isDoesNotExistError err) (throwIO err))

{- | The Reviewer, in the verifier that holds the candidate, until the run
leaves review (an unreadable answer asks it again, while the policy allows).
It is given every refinement of the Contract to scrutinize and the test-first
evidence.
-}
reviewWhileHeld :: Engine -> Int -> RunId -> E.ContractRevision -> CommitId -> T.Text -> T.Text -> IO ()
reviewWhileHeld engine slot key revision candidate checks outputs = do
  found <- db engine (O.findEntity DB.runTable key)
  for_ found $ \r -> do
    let
      run = DB.entity r
      contract = E.contractBody revision
    when (E.runStage run == Reviewing && not (E.runStopRequested run) && not (E.runPauseRequested run)) $ do
      repository <- repositoryPathOf engine (E.runProjectId run)
      diff <- maybe (pure "") (\path -> changeDiff path (E.runBasis run) candidate) repository
      bound <- boundContracts engine key
      case E.runBinding run of
        Nothing -> pure ()
        Just binding -> do
          brief <- unitBrief engine run binding
          let
            -- What a person approved is theirs to decide; the Reviewer rules on the rest.
            refinements = [line | c <- bound, isNothing (E.contractApprovedBy c), line <- T.lines (E.contractScrutiny c), not (T.null line)]
          heard <-
            askRole
              engine
              r
              Reviewer
              (Verifier slot)
              (Just (E.contractRevision revision))
              (jsonSchema reviewerSchema)
              reviewerSystem
              (reviewerPrompt brief contract refinements (E.contractTestFirst revision) diff checks outputs)
              1800
              reviewerSchema
          case fmap (\answer -> (answer, scrutinyOf (L.genericLength refinements) (fromMaybe [] (reviewerRulings answer)))) heard of
            Nothing -> reviewWhileHeld engine slot key revision candidate checks outputs
            -- The refinements bind only when the Reviewer upheld each one (R2-B5).
            Just (_, ScrutinyUnanswered missing) -> do
              unreadable engine key Reviewer ("the review did not rule on every refinement of the Contract (not ruled on: " <> T.intercalate ", " (fmap (T.pack . show) missing) <> "). Rule on each by its number, upheld or not, with a reason.")
              reviewWhileHeld engine slot key revision candidate checks outputs
            Just (_, ScrutinyRejected rejected) ->
              toAttention
                engine
                key
                Reviewing
                ( "The Reviewer found that the Contract's refinements do not keep the Work Unit's intent: "
                    <> T.intercalate "; " [T.pack (show n) <> ". " <> fromMaybe "" (L.lookup n (L.zip [1 ..] refinements)) <> " (" <> reason <> ")" | (n, reason) <- rejected]
                    <> ". A person decides: Stop the run, or Resume to verify and review again."
                )
            Just (answer, ScrutinyMet) -> do
              let
                blocking = [f | f <- reviewerFindings answer, findingSeverity f == Blocking]
                verdict = if L.null blocking then reviewerVerdict answer else ReviewChanges
                findings =
                  T.unlines
                    [ "- [" <> severityText (findingSeverity f) <> "] " <> maybe "" (<> ": ") (findingPath f) <> findingDetail f
                    | f <- reviewerFindings answer
                    ]
                (next, after) = afterReview (E.runPolicy run) (E.runCounters run) verdict (reviewerSummary answer <> "\n" <> findings)
              case next of
                Accept -> do
                  now <- Time.getCurrentTime
                  transition engine key . accepting $ \current ->
                    current {E.runStage = Accepting, E.runStageSince = now, E.runMessage = reviewerSummary answer}
                _ -> decide engine key Implementing (next, after) (reviewerSummary answer)

-- Accepting ----------------------------------------------------------------------------

{- | The candidate is the recorded intent. If the branch already holds it, a
previous service moved it and stopped before recording that: the acceptance
is recorded once the run's binding and the repository (the same folder and
Git directory, the branch exactly where that move left it) are confirmed
again; otherwise a person decides. If not, then in one transaction the binding
and admission are checked and the branch is moved from the basis to the
candidate only if it is still at the basis. Either way the launcher is first
asked about the folder again ('askedAgain'), so the Git directory there is the
one recognized, measured now.
-}
acceptingStep :: Engine -> DB.Entity E.Run -> IO ()
acceptingStep engine r = do
  let
    key = DB.entityKey r
    run = DB.entity r
  repository <- repositoryPathOf engine (E.runProjectId run)
  case (E.runCandidate run, repository) of
    (Just candidate, Just path) -> do
      changed <- changedPaths path (E.runBasis run) candidate
      current <- branchHead path developmentBranch
      decision <-
        if current == Right (Just (commitIdText candidate))
          then do
            askedAgain engine (E.runProjectId run)
            db engine . O.withTransaction $ do
              lockFolders
              lockProjectRow (E.runProjectId run)
              problem <- runBindingProblem run
              moved <- admitMoved (engineState engine) (E.runProjectId run) (E.runBasis run) candidate
              case (problem, moved) of
                (Just reason, _) -> pure (Waits ("The development branch holds this run's result, but " <> reason <> " A person must decide: restore the branch to the commit before it and stop this run, or resume once what changed is restored."))
                (_, Left reason) -> pure (Waits ("The development branch holds this run's result, but the repository could not be confirmed as the one it was accepted into: " <> reason))
                (Nothing, Right _) -> AcceptedNow <$ recordAcceptance key candidate changed
          else do
            askedAgain engine (E.runProjectId run)
            db engine . O.withTransaction $ do
              lockFolders
              lockProjectRow (E.runProjectId run)
              problem <- runBindingProblem run
              admitted <- admit (engineState engine) (E.runProjectId run)
              case (problem, admitted) of
                (Just reason, _) -> pure (Ends reason)
                (_, Left reason) -> pure (Waits ("The work was not accepted: " <> reason))
                (Nothing, Right a)
                  | admittedHead a /= E.runBasis run -> pure (Ends movedBranch)
                  | otherwise -> do
                      liftIO (reached (engineMachinery engine) BeforeBranchMove)
                      moved <- liftIO (advanceBranch path developmentBranch (commitIdText (E.runBasis run)) (commitIdText candidate))
                      case moved of
                        Right () -> do
                          liftIO (reached (engineMachinery engine) AfterBranchMove)
                          AcceptedNow <$ recordAcceptance key candidate changed
                        Left code
                          | code == "branch-moved" -> pure (Ends movedBranch)
                          | otherwise -> pure (Waits ("Git could not move the development branch (" <> code <> ")."))
      case decision of
        AcceptedNow -> pure ()
        Waits reason -> toAttention engine key Accepting reason
        Ends reason -> finish engine key Failed Ready reason
    _ -> toAttention engine key Accepting "The run has no candidate to accept."

data AcceptanceDecision
  = AcceptedNow
  | Waits T.Text
  | Ends T.Text

{- | Before a write (R2-B7): a new answer about the project's folder is asked
for ('recheckProjectFolder'), so the Git directory there is measured afresh by
the launcher, and that answer is waited for (up to a minute; the launcher's
watcher looks every second). The decision is then made at the write boundary,
where admission refuses without that answer, or with one that names another
Git directory.
-}
askedAgain :: Engine -> ProjectId -> IO ()
askedAgain engine project =
  db engine (askAboutFolderAgain (engineState engine) project)

{- | The branch holds the candidate: the run is technically accepted, the
repository's development head is the candidate, and the Work Unit waits in
In review for the person. In the caller's transaction.

A Work Unit accepted again with a change (a correction, or a revalidation the
Implementer had to change) replaces a result that later work was accepted on
top of: the development branch is cumulative, so every result accepted after
its earlier one stands on it, declared prerequisite or not. Each such Work
Unit In review or Done goes back to Ready, unchanged, to be revalidated on
the new head ('revalidationStep': its own Contract checked again, no model
call while it holds). Graph dependents were reopened when it was corrected
('correctWork'); those of every result reopened now are too
('invalidateDependents'), so nothing is dispatched or stands on one until it
is valid again. A revalidation that changes nothing reopens nothing.
-}
recordAcceptance :: O.MonadOrville m => RunId -> CommitId -> Maybe [T.Text] -> m ()
recordAcceptance key candidate changed = do
  now <- liftIO Time.getCurrentTime
  found <- lockRun key
  for_ found $ \r -> do
    let
      run = DB.entity r
    previous <- lastAccepted (E.runUnitId run)
    let
      accepted = run {E.runStage = Accepted, E.runStageSince = now, E.runAccepted = Just candidate, E.runFinishedAt = Just now}
    O.updateEntity DB.runTable key accepted
    repository <- repositoryOf (E.runProjectId run)
    for_ repository $ \rep ->
      O.updateEntity DB.repositoryTable (DB.entityKey rep) (DB.entity rep) {Repository.repositoryDevelopmentHead = Just candidate}
    engineeringMove (E.runUnitId run) InReview
    recordReview key accepted
    recordWhenFinished accepted
    for_ previous $ \p ->
      when (candidate /= E.runBasis run) $ do
        later <- reopenLaterResults (E.runProjectId run) (E.runUnitId run) (E.runStageSince (DB.entity p))
        affected <- reopenAffected (E.runProjectId run) (E.runUnitId run) changed
        -- What depends on a reopened result no longer stands on a valid one, as when it is corrected ('correctWork').
        for_ (L.nub (later <> affected)) (invalidateDependents <=< dependentsOf (E.runProjectId run))

{- | The paths that differ between two commits (added, removed, or with other
content or mode), or Nothing when either tree could not be read.
-}
changedPaths :: FilePath -> CommitId -> CommitId -> IO (Maybe [T.Text])
changedPaths repository from to = do
  before <- treeEntries repository (commitIdText from)
  after <- treeEntries repository (commitIdText to)
  pure $ case (before, after) of
    (Right (b, bModules), Right (a, aModules)) ->
      let
        keyed entries = Map.fromList [(entryPath e, (treeModeText (entryMode e), entryBlob e)) | e <- entries]
        was = keyed b
        is = keyed a
      in
        Just
          ( [path | path <- Set.toList (Set.union (Map.keysSet was) (Map.keysSet is)), Map.lookup path was /= Map.lookup path is]
              <> [m | m <- L.nub (bModules <> aModules), (m `L.elem` bModules) /= (m `L.elem` aModules)]
          )
    _ -> Nothing

{- | A result accepted again with a change replaces files that other accepted
results may rely on, whenever they were accepted and whether or not they
declared it: every other Work Unit In review or Done whose current result's
Contract has a changed path in its scope, or among its protected tests, goes
back to Ready, to be revalidated on the new head (its obligations checked
again; planned afresh if its protected tests changed), and work that depends
on it waits until it is valid again. A result none of whose files changed is
kept. When the change could not be read, every accepted result is reopened.
The units reopened.
-}
reopenAffected :: O.MonadOrville m => ProjectId -> WorkUnitId -> Maybe [T.Text] -> m [WorkUnitId]
reopenAffected project unit changed = do
  units <- O.findEntitiesBy DB.workUnitTable (O.where_ (O.fieldEquals DB.workUnitProjectField project))
  fmap catMaybes . for units $ \u ->
    if DB.entityKey u == unit || WorkUnit.workUnitColumn (DB.entity u) `L.notElem` [InReview, Done]
      then pure Nothing
      else do
        current <- lastAccepted (DB.entityKey u)
        bound <-
          maybe
            (pure Nothing)
            ( \r ->
                O.findFirstEntityBy DB.contractTable $
                  O.where_ (O.andExpr (O.fieldEquals DB.contractRunField (DB.entityKey r)) (O.fieldEquals DB.contractPendingField False))
                    <> O.orderBy (O.orderByField DB.contractRevisionField O.descendingOrder)
            )
            current
        let
          affected =
            case (changed, fmap (contractObligations . E.contractBody . DB.entity) bound) of
              (Nothing, _) -> True
              (_, Nothing) -> False
              (Just paths, Just obligations) ->
                L.any (\path -> inScope (obligationScope obligations) path || path `L.elem` fmap testPath (obligationTests obligations)) paths
        if affected
          then Just (DB.entityKey u) <$ engineeringMove (DB.entityKey u) Ready
          else pure Nothing

{- | Every other Work Unit of the project whose current result was accepted
after this moment, In review or Done, goes back to Ready to be revalidated.
The units reopened.
-}
reopenLaterResults :: O.MonadOrville m => ProjectId -> WorkUnitId -> Time.UTCTime -> m [WorkUnitId]
reopenLaterResults project unit since = do
  later <-
    O.findEntitiesBy DB.runTable . O.where_ $
      O.andExpr
        (O.andExpr (O.fieldEquals DB.runProjectField project) (O.fieldEquals DB.runStageField Accepted))
        (O.fieldGreaterThan DB.runStageSinceField since)
  let
    units = L.nub [E.runUnitId (DB.entity l) | l <- later, E.runUnitId (DB.entity l) /= unit]
  fmap catMaybes . for units $ \u -> do
    current <- lastAccepted u
    column <- fmap (WorkUnit.workUnitColumn . DB.entity) <$> O.findEntity DB.workUnitTable u
    if maybe False ((> since) . E.runStageSince . DB.entity) current && maybe False (`L.elem` [InReview, Done]) column
      then Just u <$ engineeringMove u Ready
      else pure Nothing

-- Roles --------------------------------------------------------------------------------

{- | One invocation of a role, recorded before it starts and settled with what
the provider reported (usage, answer, how it ended) before anything acts on
it. The answer, decoded with the role's schema; Nothing when the run was
moved on instead (a question, a limit, a provider failure, an end not
confirmed) or the role is to be asked again. Nothing is dispatched once the
run's token allowance is used; an answer whose usage the provider did not
report is not used either (what remains cannot be known, R2-B6).
-}
askRole ::
  Engine ->
  DB.Entity E.Run ->
  Role ->
  Place ->
  Maybe Int32 ->
  Aeson.Value ->
  T.Text ->
  T.Text ->
  Int ->
  FC.Schema FA.Decoder a ->
  IO (Maybe a)
askRole engine r role place revision schema system prompt timeout decoder = do
  let
    key = DB.entityKey r
  fresh <- db engine (O.findEntity DB.runTable key)
  case fresh of
    Nothing -> pure Nothing
    Just current
      | E.runUsageUnknown (DB.entity current) ->
          Nothing <$ toAttention engine key (E.runStage (DB.entity current)) ("An invocation of this run ended without the provider reporting its whole usage, so what remains of the allowance is not known. " <> renewUsage)
      | E.allowanceUsedTokens (DB.entity current) >= E.runLimitTokens (DB.entity current) ->
          Nothing <$ toAttention engine key (E.runStage (DB.entity current)) (allowanceUsed (DB.entity current))
      | otherwise -> dispatchRole engine current role place revision schema system prompt timeout decoder

allowanceUsed :: E.Run -> T.Text
allowanceUsed run =
  "The run used its token allowance (" <> T.pack (show (E.runLimitTokens run)) <> " tokens). Resume to give it a new allowance from Settings."

renewUsage :: T.Text
renewUsage =
  "Nothing is sent to the model until you authorize usage again: resume with \"Authorize a new allowance although some usage is unknown\" ticked."

dispatchRole ::
  Engine ->
  DB.Entity E.Run ->
  Role ->
  Place ->
  Maybe Int32 ->
  Aeson.Value ->
  T.Text ->
  T.Text ->
  Int ->
  FC.Schema FA.Decoder a ->
  IO (Maybe a)
dispatchRole engine r role place revision schema system prompt timeout decoder = do
  let
    key = DB.entityKey r
    run = DB.entity r
    config = L.find ((== role) . S.configRole) (fromMaybe [] (E.runRoles run))
    model = maybe (E.runModel run) S.configModel config
    effort = maybe (E.runEffort run) S.configEffort config
    options = config >>= S.configOptions
    -- The Skills fixed with the run (none for a run started before R5).
    skills = fromMaybe "" (config >>= S.configInstructions)
    nonEmpty t = if T.null t then Nothing else Just t
  account <- maybe (fmap DB.entityKey <$> db engine mainAccount) (pure . Just . S.configAccount) config
  exchange <- TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 16 :: IO BS.ByteString)
  -- A Reviewer works in the verifier as started for the lease its run holds: its processes are only ever ended there.
  lease <-
    case place of
      Verifier slot -> do
        held <- fmap DB.entity <$> db engine leases
        pure (listToMaybe [token | row <- held, S.leaseSlot row == fromIntegral slot, S.leaseRun row == Just key, Just token <- [S.leaseToken row]])
      DevelopmentOf _ -> pure Nothing
  let
    record =
      E.Invocation
        { E.invocationRunId = Just key
        , E.invocationRole = role
        , -- The Implementer makes the next attempt; the Reviewer reviews the one just recorded.
          E.invocationAttempt = E.runAttempts run + (if role == Implementer then 1 else 0)
        , E.invocationContract = revision
        , E.invocationExchange = exchange
        , E.invocationModel = model
        , E.invocationState = E.InvocationRunning
        , E.invocationOutcome = E.OutcomeRunning
        , E.invocationDetail = ""
        , E.invocationInputTokens = Nothing
        , E.invocationOutputTokens = Nothing
        , E.invocationCacheWriteTokens = Nothing
        , E.invocationCacheReadTokens = Nothing
        , E.invocationAnswer = Nothing
        , E.invocationFinishedAt = Nothing
        , E.invocationAccount = account
        , E.invocationEffort = effort
        , E.invocationSlot =
            case place of
              Verifier slot -> Just (fromIntegral slot)
              DevelopmentOf _ -> Nothing
        , E.invocationLease = lease
        , E.invocationReported = Just E.UsageNone
        , E.invocationReserved = 0
        , E.invocationPlaceStopped = Nothing
        , E.invocationMessage = Nothing
        , E.invocationRuntime = Nothing
        , E.invocationProvider = ClaudeCode
        , E.invocationOptions = options
        , E.invocationBudgetMicros = Nothing
        , E.invocationCostMicros = Nothing
        , E.invocationInstructions = nonEmpty (instructionsAdded skills (fromMaybe noOptions options))
        }
    {- The account admits it (its runtime running, the shared provider's state,
    its hold, concurrency, cooldown and allowance, its row locked) or the run
    waits, saying why, until it does or its person stops or pauses it. Only an
    activity's explicitly chosen, compatible subscription fallback is ever used
    instead, and only while the account itself cannot take the work. -}
    admitted = do
      flags <- db engine (O.findEntity DB.runTable key)
      case (flags, account) of
        (Just f, _) | E.runStopRequested (DB.entity f) || E.runPauseRequested (DB.entity f) -> Nothing <$ setWaiting engine key ""
        (Nothing, _) -> pure Nothing
        (_, Nothing) -> claim Nothing
        (_, Just a) -> do
          chosen <- chooseAccount engine a (config >>= S.configFallback) model
          case chosen of
            Left reason -> waitOn a reason
            Right route -> claim (Just route)
    -- Account selection can wait. Decide again under the account locks,
    -- then the run (as at settlement), then the limits (as at continuation).
    -- A folder drain must let an existing writer finish.
    claim route = do
      result <- db engine . O.withTransaction $ do
        for_ route $ \(selected, _) -> lockRouteAccounts selected record
        current <- lockRun key
        case DB.entity <$> current of
          Just active | not (E.runStopRequested active || E.runPauseRequested active) -> do
            limits <- lockInstallationLimit
            if maybe True (S.limitPausedAll . DB.entity) limits
              then do
                -- Pause all can have committed the limit before flagging this run.
                O.updateEntity DB.runTable key active {E.runPauseRequested = True}
                pure (Right Nothing)
              else case route of
                Nothing -> Right . Just <$> O.insertAndReturnEntity DB.invocationTable record
                Just (selected, note) -> do
                  let
                    remaining = fromIntegral (E.runLimitTokens active - E.allowanceUsedTokens active)
                  decision <- admitInvocation selected remaining record {E.invocationDetail = note}
                  pure (either (Left . (,) selected) (Right . Just) decision)
          _ -> pure (Right Nothing)
      case result of
        Right inserted -> inserted <$ setWaiting engine key ""
        Left (selected, reason) -> waitOn selected reason
    -- Waits, saying why; a wait only a person can end (sign in, connect, release, spending) is a provider warning too.
    waitOn account' reason = do
      setWaiting engine key reason
      person <- db engine (accountNeedsPerson account')
      when person $
        db engine (recordProviderWarning key reason)
      threadDelay 2000000
      admitted
  found <- admitted
  case found of
    Nothing -> pure Nothing
    Just invocation -> invokeAdmitted engine r role place revision schema system prompt timeout decoder (model, effort, E.invocationAccount (DB.entity invocation)) invocation

{- | The account an invocation is to be admitted on: the configured one, unless
it cannot take work by its own state (disconnected, signed out, held, resting,
its runtime not running) and the activity names a fallback that can: a
connected subscription account of the same provider that offers the same
model (never a metered one, never another provider's). With a note saying
why, recorded with the invocation. Otherwise the configured account: its
admission says why it waits (or, its runtime not running, that).
-}
chooseAccount :: Engine -> ProviderAccountId -> Maybe ProviderAccountId -> Model -> IO (Either T.Text (ProviderAccountId, T.Text))
chooseAccount engine primary fallback model = do
  now <- Time.getCurrentTime
  found <- db engine (accountOf primary)
  case found of
    -- Admission says it no longer exists.
    Nothing -> pure (Right (primary, ""))
    Just p | Just reason <- S.accountIncident (DB.entity p) -> pure (Left reason)
    Just p -> do
      ready <- runtimeReady (engineMachinery engine) (S.accountRuntime (DB.entityKey p) (DB.entity p))
      let
        unavailable = S.accountUnavailable now (DB.entity p) <|> either (const (Just ("the runtime of the account " <> S.accountLabel (DB.entity p) <> " is not running"))) (const Nothing) ready
        own = (primary, "") <$ ready
      case (unavailable, fallback) of
        (Nothing, _) -> pure (Right (primary, ""))
        (Just _, Nothing) -> pure own
        (Just why, Just other) -> do
          candidate <- db engine (accountOf other)
          case candidate of
            Just o
              | DB.entityKey o /= primary
              , S.accountProvider (DB.entity o) == S.accountProvider (DB.entity p)
              , S.accountAuth (DB.entity o) == Subscription
              , isNothing (modelProblem (S.accountProvider (DB.entity o)) model) -> do
                  readyOther <- runtimeReady (engineMachinery engine) (S.accountRuntime (DB.entityKey o) (DB.entity o))
                  case (S.accountUnavailable now (DB.entity o), readyOther) of
                    (Nothing, Right ()) -> pure (Right (other, "Sent on the fallback account " <> S.accountLabel (DB.entity o) <> " because " <> why <> "."))
                    _ -> pure own
            _ -> pure own

invokeAdmitted ::
  Engine ->
  DB.Entity E.Run ->
  Role ->
  Place ->
  Maybe Int32 ->
  Aeson.Value ->
  T.Text ->
  T.Text ->
  Int ->
  FC.Schema FA.Decoder a ->
  (Model, Maybe Effort, Maybe ProviderAccountId) ->
  DB.Entity E.Invocation ->
  IO (Maybe a)
invokeAdmitted engine r role place _ schema system prompt timeout decoder (model, effort, account) invocation = do
  -- Polls often repeat the same usage. Only lock the account when the
  -- full report exceeds the reservation already secured by this call.
  covered <- newIORef (E.invocationReserved (DB.entity invocation))
  let
    key = DB.entityKey r
    run = DB.entity r
    request =
      RoleRequest
        { -- Its account's exchange, as admission recorded it.
          requestExchange = E.invocationExchangeOf (DB.entity invocation)
        , requestModel = model
        , requestEffort = effort
        , requestOptions = fromMaybe noOptions (E.invocationOptions (DB.entity invocation))
        , requestBudgetMicros = E.invocationBudgetMicros (DB.entity invocation)
        , requestTools = roleTools role
        , requestSchema = schema
        , requestSystem = system
        , -- The Skills fixed with the run for this activity.
          requestInstructions = fromMaybe "" (L.find ((== role) . S.configRole) (fromMaybe [] (E.runRoles run)) >>= S.configInstructions)
        , requestPrompt = prompt
        , requestTimeoutSeconds = timeout
        }
    charge = if isJust (E.runAllowanceUsed run) then runCharge else usageTotal
    spent usage = fromIntegral (E.allowanceUsedTokens run) + maybe 0 charge usage
    reservation usage = do
      held <- readIORef covered
      case account of
        Just provider
          | isJust (E.runAllowanceUsed run)
          , held > 0
          , total > fromIntegral held -> do
              updated <- db engine (extendReservation provider invocation total)
              writeIORef covered updated
              pure updated
        _ -> pure held
     where
      total = maybe 0 usageTotal usage
    overReserved reserved usage = reserved > 0 && maybe 0 usageTotal usage > fromIntegral reserved
    shouldCancel usage = do
      now <- db engine (O.findEntity DB.runTable key)
      case now of
        Just f | not (E.runStopRequested (DB.entity f)) && spent usage <= fromIntegral (E.runLimitTokens run) -> do
          held <- reservation usage
          pure (overReserved held usage)
        _ -> pure True
  result <- invoke (engineMachinery engine) place request shouldCancel
  let
    usage = reportedUsage (roleUsage result)
  reserved <- reservation usage
  let
    -- Only a final result reports the whole usage; otherwise what remains of the allowance is unknown.
    complete = reportedComplete (roleUsage result)
    overLimit = spent usage > fromIntegral (E.runLimitTokens run)
    overAccount = overReserved reserved usage
    overSpent = costOverrun (DB.entity invocation) (roleCostMicros result)
    decoded =
      case roleEnding result of
        RoleAnswered value -> Just (FA.decode decoder (Aeson.encode value))
        _ -> Nothing
    (outcome, detail) =
      case (roleEnding result, decoded) of
        (RoleIntegration diagnostic (Just d), _) -> (E.OutcomeUnsettled, diagnostic <> "\n" <> d)
        (RoleUnsettled d, _) -> (E.OutcomeUnsettled, d)
        (_, _) | Just d <- overSpent -> (E.OutcomeOverLimit, d)
        (_, _) | overLimit -> (E.OutcomeOverLimit, "The run's token allowance was reached.")
        (_, _)
          | overAccount ->
              ( E.OutcomeOverLimit
              , "It reported more usage ("
                  <> T.pack (show (maybe 0 usageTotal usage))
                  <> " tokens) than the "
                  <> T.pack (show reserved)
                  <> " it reserved of the account's allowance, so it was cancelled; what it used past that is recorded as reported."
              )
        (RoleAnswered _, _) | not complete -> (E.OutcomeUsageUnknown, "The provider did not report the invocation's whole usage, so what remains of the run's allowance is unknown; the answer was not used.")
        (RoleAnswered _, Just (Right _)) -> (E.OutcomeAnswered, "")
        (RoleAnswered _, Just (Left problem)) -> (E.OutcomeMalformed, "The answer does not have the required shape: " <> T.pack problem)
        (RoleAnswered _, Nothing) -> (E.OutcomeMalformed, "The answer does not have the required shape.")
        (RoleMalformed d, _) -> (E.OutcomeMalformed, d)
        (RoleCancelled, _) -> (E.OutcomeCancelled, "")
        (RoleTimedOut, _) -> (E.OutcomeTimedOut, "The role did not finish within " <> T.pack (show (timeout `div` 60)) <> " minutes.")
        (RoleUncertain d, _) -> (E.OutcomeUncertain, d)
        (RoleIntegration d Nothing, _) -> (E.OutcomeFailed, d)
        (RoleFailed d, _) -> (E.OutcomeFailed, d)
    answerText =
      case roleEnding result of
        RoleAnswered value -> Just (TE.decodeUtf8With lenientDecode (LBS.toStrict (Aeson.encode value)))
        _ -> Nothing
  now <- Time.getCurrentTime
  let
    label = roleLabel role
    limited = outcome == E.OutcomeFailed && rateLimited detail
    signedOut = outcome == E.OutcomeFailed && isJust account && signInRequired detail
  -- Settled under its account's lock, with the account's policy, as admission reads them ('lockAccount').
  db engine . O.withTransaction $ do
    for_ (E.invocationAccount (DB.entity invocation)) lockAccount
    O.updateEntity DB.invocationTable (DB.entityKey invocation) $
      (withUsage usage (DB.entity invocation))
        { E.invocationState = if outcome == E.OutcomeUnsettled then E.InvocationUnsettled else E.InvocationSettled
        , E.invocationReserved = reserved
        , E.invocationOutcome = storedOutcome (roleEnding result) outcome
        , E.invocationDetail = T.unlines (L.filter (not . T.null) [E.invocationDetail (DB.entity invocation)] <> (detail : "" : "Activity:" : roleActivity result))
        , E.invocationAnswer = answerText
        , E.invocationFinishedAt = if outcome == E.OutcomeUnsettled then Nothing else Just now
        , E.invocationReported = Just (E.usageReportOf (roleUsage result))
        , E.invocationCostMicros = roleCostMicros result
        }
    when (outcome == E.OutcomeUnsettled) $
      recordProviderWarning key unconfirmedEnd
    withRun key $ \current ->
      current
        { E.runTokens = E.runTokens current + maybe 0 (fromIntegral . usageTotal) usage
        , E.runAllowanceUsed = (+ maybe 0 (fromIntegral . runCharge) usage) <$> E.runAllowanceUsed current
        , E.runUsageUnknown = E.runUsageUnknown current || not complete
        }
    -- The account's limits in a row: one more, or none once an invocation ends otherwise.
    recordIntegrationIncident account (roleEnding result)
    case roleEnding result of
      RoleIntegration diagnostic _ -> recordProviderWarning key diagnostic
      _ -> pure ()
    when signedOut $
      for_ account recordSignInNeeded
    case account of
      Just _ | signedOut -> pure ()
      Just a | limited -> void (recordProviderLimit a detail)
      Just a | outcome `L.elem` [E.OutcomeAnswered, E.OutcomeMalformed] -> clearProviderLimit a
      _ -> pure ()
  case (outcome, decoded) of
    (E.OutcomeUnsettled, _) ->
      Nothing <$ toAttention engine key (E.runStage run) ("The " <> label <> "'s invocation could not be confirmed ended: " <> detail <> " Nothing new runs until it is; Resume to try again.")
    {- A rate or usage limit of the account is not the work's failure: the
    account rests and the role is asked again after it (admission waits),
    without a person. When the limit keeps coming back, from whichever runs,
    the account is held: every run on it waits, saying so, until a person
    releases it in Settings ('recordProviderLimit'). -}
    _
      | signedOut -> pure Nothing -- as after a limit: the role is asked again once the account is signed in
      | limited -> pure Nothing
    (E.OutcomeOverLimit, _)
      | isJust overSpent -> Nothing <$ toAttention engine key (E.runStage run) ("The " <> label <> "'s invocation: " <> detail <> " Then Resume.")
      | overAccount -> Nothing <$ toAttention engine key (E.runStage run) ("The " <> label <> "'s invocation: " <> detail <> " Raise or renew the account's allowance in Settings, AI providers, then Resume.")
      | otherwise -> Nothing <$ toAttention engine key (E.runStage run) (allowanceUsed run)
    (E.OutcomeUsageUnknown, _) -> Nothing <$ toAttention engine key (E.runStage run) (detail <> " " <> renewUsage)
    (E.OutcomeAnswered, Just (Right answer)) -> pure (Just answer)
    (E.OutcomeMalformed, _) -> Nothing <$ unreadable engine key role detail
    (E.OutcomeCancelled, _) -> pure Nothing -- a person's Stop or Pause: the driver honours it next
    (E.OutcomeTimedOut, _) -> Nothing <$ toAttention engine key (E.runStage run) ("The " <> label <> " " <> detail)
    (E.OutcomeUncertain, _) -> Nothing <$ toAttention engine key (E.runStage run) (detail <> " Resume to ask the " <> label <> " again.")
    _ -> Nothing <$ toAttention engine key (E.runStage run) ("The provider could not run the " <> label <> ". " <> detail)

{- | An answer that cannot be used: the same role is asked again (told why)
while the policy allows, then a person is asked.
-}
unreadable :: Engine -> RunId -> Role -> T.Text -> IO ()
unreadable engine key role reason = do
  found <- db engine (O.findEntity DB.runTable key)
  for_ found $ \r -> do
    let
      run = DB.entity r
    case afterUnreadable (E.runPolicy run) (E.runCounters run) role of
      (Just _, after) ->
        -- What the role was told before (a revision's reason, a failure) still holds.
        transition engine key $ \current ->
          (setCounters after current)
            { E.runFeedback =
                (if T.null (E.runFeedback current) then "" else E.runFeedback current <> "\n\n")
                  <> "Your previous answer could not be used: "
                  <> reason
            }
      (Nothing, _) ->
        toAttention engine key (E.runStage run) ("The " <> roleLabel role <> "'s answers could not be used, too many times. The last problem: " <> reason)

{- | Applies the kernel's decision after an Implementer attempt, a candidate
refusal, failed checks or a review asking for changes.
-}
decide :: Engine -> RunId -> Stage -> (Next, Counters) -> T.Text -> IO ()
decide engine key stage (next, after) summary = do
  now <- Time.getCurrentTime
  case next of
    Retry feedback ->
      transition engine key $ \current ->
        (setCounters after current) {E.runStage = Implementing, E.runStageSince = now, E.runFeedback = feedback, E.runMessage = summary}
    Revise reason ->
      transition engine key $ \current ->
        (setCounters after current) {E.runStage = Planning, E.runStageSince = now, E.runFeedback = reason, E.runMessage = "The Contract is being revised: " <> reason}
    Ask question -> do
      transition engine key (setCounters after)
      toAttention engine key stage question
    Verify -> transition engine key (\current -> (setCounters after current) {E.runStage = Verifying, E.runStageSince = now})
    Review -> transition engine key (\current -> (setCounters after current) {E.runStage = Verifying, E.runStageSince = now})
    Accept -> transition engine key (accepting (\current -> (setCounters after current) {E.runStage = Accepting, E.runStageSince = now}))

{- | Into acceptance, unless a person's Stop (or a cancel of its Work Unit)
came first: then the run stays where it is and its driver ends it at its next
step. The run's row is locked for the change, as a Stop locks it, so exactly
one of them wins; once a run is accepting, nothing preempts it (a cancel is
refused, 'cancelUnit').
-}
accepting :: (E.Run -> E.Run) -> E.Run -> E.Run
accepting change current =
  if E.runStopRequested current then current else change current

setCounters :: Counters -> E.Run -> E.Run
setCounters counters run =
  run
    { E.runPendingAttempt = Nothing
    , E.runAttempts = fromIntegral (countAttempts counters)
    , E.runSupersessions = fromIntegral (countSupersessions counters)
    , E.runUnreadable = fromIntegral (countUnreadable counters)
    }

-- Transitions ---------------------------------------------------------------------------

lockRun :: O.MonadOrville m => RunId -> m (Maybe (DB.Entity E.Run))
lockRun key =
  O.findFirstEntityBy DB.runTable $
    O.where_ (O.fieldEquals runKeyField key)
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

runKeyField :: O.FieldDefinition O.NotNull RunId
runKeyField =
  O.coerceField DB.entityIdField

-- | Changes the run as it is now, its row locked (a person's flags are kept).
withRun :: O.MonadOrville m => RunId -> (E.Run -> E.Run) -> m ()
withRun key change = do
  found <- lockRun key
  for_ found $ \r -> O.updateEntity DB.runTable key (change (DB.entity r))

transition :: Engine -> RunId -> (E.Run -> E.Run) -> IO ()
transition engine key change =
  db engine (O.withTransaction (withRun key change))

{- | A run a person stopped (or whose Work Unit they cancelled) whose step then
ended otherwise (it failed past its retries, asks a person, or would pause):
the Stop stands. The run is Stopped, its Work Unit returned as a Stop returns
it (a cancelled one stays in Backlog), with what its step came to kept in its
message; an invocation not confirmed ended stays recorded so, and holds every
dispatch until it is ('gateNow').
-}
stoppedInstead :: O.MonadOrville m => RunId -> E.Run -> Time.UTCTime -> T.Text -> m ()
stoppedInstead key run now message = do
  O.updateEntity DB.runTable key $
    run
      { E.runStage = Stopped
      , E.runStageSince = now
      , E.runMessage = "Stopped by you. Nothing from this run was accepted. Its last step had come to: " <> message
      , E.runFinishedAt = Just now
      , E.runPauseRequested = False
      , E.runWaiting = ""
      }
  returnUnit (E.runUnitId run) Ready

-- | Needs attention: the question, where to resume, and the Work Unit in Needs attention (unless a person stopped the run).
toAttention :: Engine -> RunId -> Stage -> T.Text -> IO ()
toAttention engine key stage message = do
  now <- Time.getCurrentTime
  db engine . O.withTransaction $ do
    found <- lockRun key
    for_ found $ \r -> do
      let
        run = DB.entity r
      when (stageActive (E.runStage run)) . unlessStopped key run now message $ do
        let
          waiting =
            run
              { E.runStage = Attention
              , E.runStageSince = now
              , E.runResumeStage = Just (if stage == Reviewing then Verifying else stage)
              , -- A verifier outage can follow a paused review. Recheck the
                -- already charged attempt, even though entering review cleared it.
                E.runPendingAttempt =
                  if stage == Verifying
                    then Just (fromMaybe (E.runAttempts run) (E.runPendingAttempt run))
                    else E.runPendingAttempt run
              , E.runMessage = message
              , E.runPauseRequested = False
              , E.runWaiting = ""
              }
        O.updateEntity DB.runTable key waiting
        engineeringMove (E.runUnitId run) NeedsAttention
        recordAttention key waiting

-- | The change, unless a person stopped the run: then 'stoppedInstead'.
unlessStopped :: O.MonadOrville m => RunId -> E.Run -> Time.UTCTime -> T.Text -> m () -> m ()
unlessStopped key run now message change =
  if E.runStopRequested run then stoppedInstead key run now message else change

{- | Paused: the run waits only to go on, from where it was (its invocations
are all confirmed ended), and its Work Unit stays In progress; the scheduler
continues it when its Engineer is not paused and capacity allows. It holds no
writer while paused (a run a person stopped is Stopped instead).
-}
toPaused :: Engine -> RunId -> Stage -> T.Text -> IO ()
toPaused engine key stage message = do
  now <- Time.getCurrentTime
  db engine . O.withTransaction $ do
    found <- lockRun key
    for_ found $ \r -> do
      let
        run = DB.entity r
      when (stageActive (E.runStage run)) . unlessStopped key run now message $
        O.updateEntity DB.runTable key $
          run
            { E.runStage = Paused
            , E.runStageSince = now
            , E.runResumeStage = Just (if stage == Reviewing then Verifying else stage)
            , E.runMessage = message
            , E.runPauseRequested = False
            , E.runWaiting = ""
            }

-- | Ends a run (Stopped or Failed) and returns its Work Unit to the column given.
finish :: Engine -> RunId -> Stage -> Column -> T.Text -> IO ()
finish engine key stage column message = do
  now <- Time.getCurrentTime
  db engine . O.withTransaction $ do
    found <- lockRun key
    for_ found $ \r -> do
      let
        run = DB.entity r
      O.updateEntity DB.runTable key run {E.runStage = stage, E.runStageSince = now, E.runMessage = message, E.runFinishedAt = Just now, E.runWaiting = ""}
      returnUnit (E.runUnitId run) column

{- | A run ended: its Work Unit goes to the column given, unless a person
cancelled it (it stays in Backlog), and a unit whose last runs all failed
('consecutiveFailuresBeforePerson') waits in Needs attention instead of
Ready, so a failing unit is not taken again and again.
-}
returnUnit :: O.MonadOrville m => WorkUnitId -> Column -> m ()
returnUnit unit column = do
  found <- O.findEntity DB.workUnitTable unit
  recent <-
    O.findEntitiesBy DB.runTable $
      O.where_ (O.fieldEquals DB.runUnitField unit)
        <> O.orderBy (O.orderByField DB.insertedAtField O.descendingOrder)
        <> O.limit consecutiveFailuresBeforePerson
  let
    failing = L.length recent == consecutiveFailuresBeforePerson && L.all ((== Failed) . E.runStage . DB.entity) recent
  case fmap (WorkUnit.workUnitColumn . DB.entity) found of
    Just Backlog -> pure ()
    _ | column == Ready && failing -> engineeringMove unit NeedsAttention
    _ -> engineeringMove unit column

-- Workspaces ----------------------------------------------------------------------------

{- | The project's development VM, started; when files are given, its workspace
replaced by the basis with those files added (none: exactly the basis; a
Contract's protected tests).
-}
prepareDevelopment :: Engine -> E.Run -> Maybe [(T.Text, BS.ByteString)] -> IO (Either T.Text ())
prepareDevelopment engine run restore = do
  let
    machinery = engineMachinery engine
    project = E.runProjectId run
  engineer <- db engine (engineerOf project)
  let
    -- The size fixed for the run as it was claimed (one recorded before sizes were kept: its Engineer's now).
    size = fromMaybe (maybe (engineVm engine) (effectiveAllocation (engineVm engine) . DB.entity) engineer) (E.runAllocation run)
  holding <- db engine (developmentHeld project)
  {- A VM of another size still held (a run before this one was given
  another) is stopped first, confirmed, and only then given back; the new
  size is reserved before it is started, and stays so until its stop is
  confirmed. -}
  resized <-
    case holding of
      Just other | other /= size -> releaseHeldDevelopment engine project
      _ -> pure (Right ())
  held <-
    case resized of
      Left reason -> pure (Left ("its VM of another size could not be stopped: " <> reason))
      Right () -> do
        db engine (holdingDevelopment project size)
        holdDevelopment machinery project (toVmAllocation size)
  case (held, restore) of
    (Left reason, _) -> pure (Left ("The project's development VM is not available: " <> reason))
    (Right (), Nothing) -> pure (Right ())
    (Right (), Just extra) -> do
      repository <- repositoryPathOf engine project
      frames <- maybe (pure (Left "the project's repository is missing")) (\path -> first framesProblemText <$> commitFrames path (E.runBasis run) extra) repository
      restored <- either (pure . Left) (restoreIn machinery (DevelopmentOf project) . encodeFrames) frames
      pure (either (\reason -> Left ("The development workspace could not be prepared: " <> reason)) Right restored)

-- | Why a workspace's frames could not be made.
data FramesProblem
  = -- | the commit could not be read
    FramesUnreadable T.Text
  | -- | the files given do not fit the commit's tree: these paths ('treeConflicts')
    FramesConflict [T.Text]

framesProblemText :: FramesProblem -> T.Text
framesProblemText problem =
  case problem of
    FramesUnreadable reason -> reason
    FramesConflict paths -> conflictText paths

conflictText :: [T.Text] -> T.Text
conflictText paths =
  "these paths do not fit the project's files (a file or link of the project is where a directory is needed, or a path is not plain): "
    <> T.intercalate ", " (L.take 20 paths)

{- | The commit's files as frames (written out by 'writeSnapshot', which never
follows a link), with the given files put in place of or beside them; refused
unless they make one tree ('treeConflicts'), so no file is written through a
link of the project or in place of another.
-}
commitFrames :: FilePath -> CommitId -> [(T.Text, BS.ByteString)] -> IO (Either FramesProblem [Frame])
commitFrames repository commit extra = do
  tmp <- getTemporaryDirectory
  suffix <- TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 12 :: IO BS.ByteString)
  let
    scratch = tmp <> "/lockstep-frames-" <> T.unpack suffix
  let
    destination = scratch <> "/tree"
    collect = do
      createDirectory scratch
      createDirectory destination
      written <- writeSnapshot repository (commitIdText commit) destination
      case written of
        Left code -> pure (Left (FramesUnreadable ("the commit could not be read (" <> code <> ")")))
        Right entries -> do
          frames <- traverse (entryFrame destination) entries
          let
            replaced = Set.fromList (fmap fst extra)
            kept = [f | f <- frames, not (Set.member (framePath f) replaced)]
            combined = kept <> [Frame path ModeFile bytes | (path, bytes) <- extra]
          pure $ case treeConflicts combined of
            [] -> Right combined
            paths -> Left (FramesConflict paths)
  collect `finally` removeDirectoryRecursive scratch
 where
  entryFrame destination entry = do
    let
      file = destination <> "/" <> T.unpack (entryPath entry)
    bytes <-
      case entryMode entry of
        ModeSymlink -> TE.encodeUtf8 . T.pack <$> readSymbolicLink file
        _ -> BS.readFile file
    pure (Frame (entryPath entry) (entryMode entry) bytes)

-- Reading ------------------------------------------------------------------------------

-- | The Contract in force: the latest revision that binds (not one waiting for approval).
latestContract :: Engine -> RunId -> IO (Maybe (DB.Entity E.ContractRevision))
latestContract engine key =
  db engine $
    O.findFirstEntityBy DB.contractTable $
      O.where_ (O.andExpr (O.fieldEquals DB.contractRunField key) (O.fieldEquals DB.contractPendingField False))
        <> O.orderBy (O.orderByField DB.contractRevisionField O.descendingOrder)

-- | Every revision that binds or bound, in order.
boundContracts :: Engine -> RunId -> IO [E.ContractRevision]
boundContracts engine key =
  fmap DB.entity
    <$> db
      engine
      ( O.findEntitiesBy DB.contractTable $
          O.where_ (O.andExpr (O.fieldEquals DB.contractRunField key) (O.fieldEquals DB.contractPendingField False))
            <> O.orderBy (O.orderByField DB.contractRevisionField O.ascendingOrder)
      )

repositoryOf :: O.MonadOrville m => ProjectId -> m (Maybe (DB.Entity Repository.Repository))
repositoryOf project = do
  engineer <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project))
  case engineer of
    Nothing -> pure Nothing
    Just e -> O.findFirstEntityBy DB.repositoryTable (O.where_ (O.fieldEquals DB.repositoryEngineerField (DB.entityKey e)))

repositoryPathOf :: Engine -> ProjectId -> IO (Maybe FilePath)
repositoryPathOf engine project =
  fmap (hostPathToFilePath . Repository.repositoryPath . DB.entity) <$> db engine (repositoryOf project)

unitTitle :: Engine -> WorkUnitId -> IO T.Text
unitTitle engine unit =
  maybe "Work Unit" (WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity) <$> db engine (O.findEntity DB.workUnitTable unit)

{- | The Work Unit and the project's settings as the run was started on them,
with the approved requirements revision and the agreed decisions it started
under (R4); the project's name as it is.
-}
unitBrief :: Engine -> E.Run -> E.RunBinding -> IO UnitBrief
unitBrief engine run binding = do
  project <- db engine (O.findEntity DB.projectTable (E.runProjectId run))
  requirements <-
    case E.bindingRequirements binding of
      Nothing -> pure Nothing
      Just number ->
        db engine . O.findFirstEntityBy DB.requirementsTable . O.where_ $
          O.andExpr (O.fieldEquals DB.requirementsProjectField (E.runProjectId run)) (O.fieldEquals DB.requirementsNumberField (Just number))
  decisions <- catMaybes <$> traverse (db engine . O.findEntity DB.decisionTable) (E.bindingDecisions binding)
  let
    p = fmap DB.entity project
    config = E.bindingConfiguration binding
  pure
    UnitBrief
      { briefProject = maybe "" (Project.projectNameToText . Project.projectName) p
      , briefProjectDescription = maybe "" Project.projectDescription p
      , briefConstraints = configConstraints config
      , briefBuild = configBuildCommand config
      , briefTest = configTestCommand config
      , briefTitle = E.bindingTitle binding
      , briefDescription = E.bindingDescription binding
      , briefCriteria = unitObligations (E.bindingTitle binding) (E.bindingAcceptance binding)
      , briefRequirements = (\r -> (fromMaybe 0 (Planning.requirementsNumber r), Planning.requirementsBody r)) . DB.entity <$> requirements
      , briefDecisions = [(Planning.decisionTitle d, Planning.decisionBody d) | d <- fmap DB.entity decisions]
      }

-- Settings -----------------------------------------------------------------------------

saveSetting :: O.MonadOrville m => E.ProviderSetting -> m ()
saveSetting setting = do
  found <- O.findFirstEntityBy DB.providerSettingTable (O.where_ (O.fieldEquals DB.providerWorkspaceField (E.settingWorkspaceId setting)))
  case found of
    Just s -> O.updateEntity DB.providerSettingTable (DB.entityKey s) setting
    Nothing -> O.insertEntity DB.providerSettingTable setting

-- A person's actions --------------------------------------------------------------------

{- | The project's run waiting for a person: the one named, or, when none is
named, the only one there is.
-}
attentionRunOf :: O.MonadOrville m => ProjectId -> Maybe RunId -> m (Maybe (DB.Entity E.Run))
attentionRunOf project named = do
  waiting <-
    O.findEntitiesBy DB.runTable . O.where_ $
      O.andExpr (O.fieldEquals DB.runProjectField project) (O.fieldEquals DB.runStageField Attention)
  pure $ case (named, waiting) of
    (Just key, _) -> L.find ((== key) . DB.entityKey) waiting
    (Nothing, [only]) -> Just only
    _ -> Nothing

{- | Starts the Engineer on a Work Unit: only the project's first eligible
Ready unit, only while no run of the project writes in its repository (one
writer per repository; a run waiting for a person or paused holds none), only
while the installation's shared capacity admits it ('claimRefusal': the gate,
the Engineers allowed at once and the budget, the verifier slots reserved),
and only once the repository is admitted. All of it is checked in one
transaction with folders, the project and the installation's limits locked,
so two claims never both take the last of anything. The run's limits, each
activity's model, effort and account, and its binding (what it works on,
'currentBinding') are fixed now. A unit whose accepted result was reopened
because a prerequisite was corrected, and that did not change itself, is
revalidated ('revalidationStep') rather than engineered again.
-}
startRun :: O.MonadOrville m => FilePath -> Allocation -> Authority -> HumanId -> WorkspaceId -> ProjectId -> WorkUnitId -> m (Either T.Text RunId)
startRun stateDirectory vm authority human workspace project unit = do
  -- The first write (the development branch) is bound to the folder as the launcher measures it now.
  askAboutFolderAgain stateDirectory project
  O.withTransaction $ do
    lockFolders
    lockProjectRow project
    queue <- loadQueue project
    refusal <- claimRefusal stateDirectory vm project authority (StartUnit unit)
    case (refusal, nextEligible queue) of
      (_, Just eligible)
        | eligible /= unit -> pure (Left "Only the first Ready Work Unit whose prerequisites are met can be started. Move this one to the top of Ready, or finish what it depends on.")
      (_, Nothing) -> pure (Left "This Work Unit cannot be started: it is not Ready, or what it depends on is not finished.")
      (Just reason, _) -> pure (Left reason)
      _ -> do
        -- Everything that may refuse comes before admission, which makes the branch on a first run.
        binding <- currentBinding project unit
        roles <- rolesFor workspace project
        admitted <- either (pure . Left) (const (either (pure . Left) (const (admit stateDirectory project)) roles)) binding
        case (admitted, binding, roles) of
          (Left reason, _, _) -> pure (Left reason)
          (_, Left reason, _) -> pure (Left reason)
          (_, _, Left reason) -> pure (Left reason)
          (Right a, Right bound, Right configured) -> do
            setting <- effectiveSetting workspace
            accepted <- lastAccepted unit
            let
              revalidates =
                [ DB.entityKey r
                | Just r <- [accepted]
                , Just was <- [E.runBinding (DB.entity r)]
                , E.bindingTitle was == E.bindingTitle bound
                , E.bindingDescription was == E.bindingDescription bound
                , E.bindingAcceptance was == E.bindingAcceptance bound
                ]
            size <- runSize vm project
            run <- O.insertAndReturnEntity DB.runTable =<< newRun human setting configured size project unit (admittedHead a) bound (listToMaybe revalidates)
            engineeringMove unit InProgress
            recordClaim authority (StartUnit unit) queue (DB.entityKey run) (DB.entity run)
            pure (Right (DB.entityKey run))

{- | Record the committed choice against the locked, pre-move queue.
The run retains the full binding. A restarted continuation has two IDs.
-}
recordClaim :: O.MonadOrville m => Authority -> Work -> Queue -> RunId -> E.Run -> m ()
recordClaim authority work queue key run = do
  engineer <- engineerOf (E.runProjectId run)
  let
    unit = E.runUnitId run
    Project.QueueRevision revision = queueRevision queue
    cards = queueCards queue
    edges = queueEdges queue
    verdicts = prerequisiteVerdicts cards edges unit
    revisionNumber (WorkUnit.Revision n) = n
    unitRevision = revisionNumber . WorkUnit.workUnitRevision . DB.entity <$> L.find ((== unit) . DB.entityKey) (queueUnits queue)
    source = case authority of
      Scheduled n -> "Scheduled at intent revision " <> T.pack (show n)
      Manual -> "Manual at intent revision " <> maybe "unknown" (T.pack . show . Engineer.engineerIntentRevision . DB.entity) engineer
    evidence =
      T.intercalate
        ". "
        [ source <> " dispatched " <> T.pack (show work)
        , "Run " <> identityText key <> " on unit " <> identityText unit
        , "Unit revision " <> maybe "unknown" (T.pack . show) unitRevision
        , "Basis " <> commitIdText (E.runBasis run)
        , "Queue revision " <> T.pack (show revision)
        , if L.null verdicts then "No prerequisites recorded" else "Prerequisites " <> T.pack (show verdicts)
        , "Blocked before first eligible " <> T.pack (show [(blocked, prerequisiteVerdicts cards edges blocked) | (blocked, _) <- skippedAhead cards edges])
        ]
  recordStarted key run evidence

{- | The size the project's run is given now and keeps ('E.runAllocation'):
its Engineer's own, if it has one, else the installation's.
-}
runSize :: O.MonadOrville m => Allocation -> ProjectId -> m Allocation
runSize vm project = maybe vm (effectiveAllocation vm . DB.entity) <$> engineerOf project

{- | A new run, at Planning on the basis, its limits, its development VM's
size and each activity's configuration fixed now.
-}
newRun :: O.MonadOrville m => HumanId -> E.ProviderSetting -> [S.RoleConfig] -> Allocation -> ProjectId -> WorkUnitId -> CommitId -> E.RunBinding -> Maybe RunId -> m E.Run
newRun human setting configured size project unit basis bound revalidates = do
  now <- liftIO Time.getCurrentTime
  pure
    E.Run
      { E.runProjectId = project
      , E.runUnitId = unit
      , E.runStartedBy = human
      , E.runStage = Planning
      , E.runStageSince = now
      , E.runBasis = basis
      , E.runCandidate = Nothing
      , E.runAccepted = Nothing
      , E.runAttempts = 0
      , E.runPendingAttempt = Nothing
      , E.runSupersessions = 0
      , E.runUnreadable = 0
      , E.runLimitAttempts = E.settingAttempts setting
      , E.runLimitSupersessions = E.settingSupersessions setting
      , E.runLimitUnreadable = E.settingUnreadable setting
      , E.runLimitTokens = E.settingTokens setting
      , E.runTokens = 0
      , E.runAllowanceUsed = Just 0
      , E.runModel = E.settingModel setting
      , E.runEffort = E.settingEffort setting
      , E.runMessage = if isJust revalidates then "Started: revalidating its accepted work, as a prerequisite was corrected." else "Started."
      , E.runStopRequested = False
      , E.runPauseRequested = False
      , E.runResumeStage = Nothing
      , E.runFeedback = ""
      , E.runArtifact = Nothing
      , E.runOutputs = ""
      , E.runFinishedAt = Nothing
      , E.runBinding = Just bound
      , E.runPendingRevision = Nothing
      , E.runUsageUnknown = False
      , E.runContinues = Nothing
      , E.runWaiting = ""
      , E.runRoles = Just configured
      , E.runRevalidates = revalidates
      , E.runAllocation = Just size
      , E.runAnswerRevision = Nothing
      , E.runBaseline = Nothing
      }

{- | Each activity's configuration for a new run of the project's Engineer
('effectiveRoles'), or why it cannot run: an account chosen for an activity
that is not connected, or a model or option its provider does not offer
(checked again at the claim, whatever was saved: nothing is moved to another
account or model by itself).
-}
rolesFor :: O.MonadOrville m => WorkspaceId -> ProjectId -> m (Either T.Text [S.RoleConfig])
rolesFor workspace project = do
  setting <- effectiveSetting workspace
  engineer <- engineerOf project
  main <- mainAccount
  accounts <- providerAccounts
  case (engineer, main) of
    (Just e, Just m) -> do
      -- Each activity's Skills as they are now, fixed with the run.
      configured <- withSkills project (effectiveRoles setting accounts (Just (DB.entity e)) (DB.entityKey m))
      pure $ case L.concatMap (configProblems accounts) (engineeringRoles configured) of
        [] -> Right configured
        problems -> Left (T.unwords problems <> " Change it in Settings → Model configuration, or connect the account.")
    _ -> pure (Left "The installation's provider account is not set up yet; try again in a moment.")

-- | Why an activity's configuration cannot be sent as it is: its account, model or options.
configProblems :: [DB.Entity S.ProviderAccount] -> S.RoleConfig -> [T.Text]
configProblems accounts config =
  case L.find ((== S.configAccount config) . DB.entityKey) accounts of
    Just a
      | Just reason <- S.accountIncident (DB.entity a) -> [reason]
      | not (S.accountConnected (DB.entity a)) -> [activityLabel (S.configRole config) <> ": the account " <> S.accountLabel (DB.entity a) <> " is not connected."]
    _ -> configurationProblems accounts config

{- | Continues a paused run (paused by its person, answered, or interrupted
by a stop of the service and settled) once capacity admits it, as
'startRun' claims: with folders, the project and the installation's limits
locked. When its basis is still the development head and its binding holds,
it goes on from where it was. Otherwise the head or its prerequisites moved
while it waited: nothing of it is replayed. Its work goes on in a linked fresh
run planned on the current head and binding, told the question, the answer
and what changed (this run ends, its evidence kept); or, when the Work Unit
can no longer be engineered as it stands (a prerequisite reopened), it ends
and the unit waits in Ready. An interrupted acceptance goes on from the
branch, whatever moved.
-}
continueRun :: O.MonadOrville m => FilePath -> Allocation -> Authority -> RunId -> m (Either T.Text RunId)
continueRun stateDirectory vm authority key = do
  before <- O.findEntity DB.runTable key
  for_ before (askAboutFolderAgain stateDirectory . E.runProjectId . DB.entity)
  O.withTransaction $ do
    lockFolders
    found <- lockRun key
    case found of
      Just r | E.runStage (DB.entity r) == Paused -> do
        let
          run = DB.entity r
          project = E.runProjectId run
        lockProjectRow project
        refusal <- claimRefusal stateDirectory vm project authority (ContinueRun key)
        queue <- loadQueue project
        problem <- runBindingProblem run
        admitted <- admit stateDirectory project
        now <- liftIO Time.getCurrentTime
        let
          resumeAt = fromMaybe Planning (E.runResumeStage run)
          moved = either (const False) ((/= E.runBasis run) . admittedHead) admitted
        case (refusal, admitted) of
          (Just reason, _) -> pure (Left reason)
          (_, Left reason) -> pure (Left reason)
          (Nothing, Right a)
            | resumeAt == Accepting || (not moved && isNothing problem) -> do
                let
                  resumed = run {E.runStage = resumeAt, E.runStageSince = now, E.runResumeStage = Nothing, E.runWaiting = ""}
                O.updateEntity DB.runTable key resumed
                recordClaim authority (ContinueRun key) queue key resumed
                engineeringMove (E.runUnitId run) InProgress
                pure (Right key)
            | otherwise -> do
                binding <- currentBinding project (E.runUnitId run)
                workspace <- fmap (Project.projectWorkspaceId . DB.entity) <$> O.findEntity DB.projectTable project
                roles <- maybe (pure (Left "The project is gone.")) (`rolesFor` project) workspace
                setting <- maybe (pure Nothing) (fmap Just . effectiveSetting) workspace
                eligible <- nextEligibleOrHeld project (E.runUnitId run)
                let
                  why = fromMaybe "the project's development head moved (other work was accepted)" problem
                case (binding, roles, setting) of
                  (Right bound, Right configured, Just s) | eligible -> do
                    -- It goes on at the size admitted for the continuation ('continuationSize').
                    size <- maybe vm (\e -> continuationSize vm (DB.entity e) run) <$> engineerOf project
                    {- What it is planned against goes on with it: the Contract
                    the earlier run was bound by, if one was (a revision waiting
                    for approval never is), else the one that run was to revise;
                    and a revalidation stays one only while its accepted
                    Contract is unchanged: once a revision bound, the earlier
                    run is no longer one ('settleContract'), so this run is
                    planned against that latest revision, not the older
                    accepted Contract. -}
                    own <-
                      O.findFirstEntityBy DB.contractTable $
                        O.where_ (O.andExpr (O.fieldEquals DB.contractRunField key) (O.fieldEquals DB.contractPendingField False))
                    fresh <- newRun (E.runStartedBy run) s configured size project (E.runUnitId run) (admittedHead a) bound (E.runRevalidates run)
                    let
                      baseline = if isJust own then Just key else E.runBaseline run
                    created <-
                      O.insertAndReturnEntity
                        DB.runTable
                        fresh
                          { E.runContinues = Just key
                          , E.runBaseline = baseline
                          , E.runFeedback =
                              T.unlines
                                ( ["This continues an earlier run of this Work Unit, which waited while " <> why <> ". Plan it afresh on the project as it is now" <> (if isJust baseline then ", revising the Contract shown: any obligation you drop or weaken must be justified." else ".")]
                                    <> ["What the earlier run was told: " <> E.runFeedback run | not (T.null (E.runFeedback run))]
                                )
                          , E.runMessage = "Continues run " <> identityText key <> " on the current development head."
                          }
                    O.updateEntity DB.runTable key run {E.runStage = Stopped, E.runStageSince = now, E.runFinishedAt = Just now, E.runWaiting = "", E.runMessage = "Continued in a fresh run on the current development head (" <> identityText (DB.entityKey created) <> "), since " <> why <> "."}
                    engineeringMove (E.runUnitId run) InProgress
                    recordClaim authority (ContinueRun key) queue (DB.entityKey created) (DB.entity created)
                    pure (Right (DB.entityKey created))
                  _ -> do
                    O.updateEntity DB.runTable key run {E.runStage = Stopped, E.runStageSince = now, E.runFinishedAt = Just now, E.runWaiting = "", E.runMessage = "It cannot go on: " <> why <> ", and the Work Unit cannot be engineered as it stands now. It waits in Ready until it can."}
                    returnUnit (E.runUnitId run) Ready
                    pure (Left "The paused run could not go on; its Work Unit waits in Ready.")
      _ -> pure (Left "This run is not paused.")

{- | Whether the unit, now In progress or Needs attention under a paused
run, could be taken as it stands: every prerequisite satisfied.
-}
nextEligibleOrHeld :: O.MonadOrville m => ProjectId -> WorkUnitId -> m Bool
nextEligibleOrHeld project unit = do
  queue <- loadQueue project
  pure (L.null (unsatisfiedPrerequisites (queueCards queue) (queueEdges queue) unit))

lockProjectRow :: O.MonadOrville m => ProjectId -> m ()
lockProjectRow project =
  void . O.findFirstEntityBy DB.projectTable $
    O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) project)
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

{- | A question's Stop applies only to that displayed episode. Recheck
under the same lock as Answer so a delayed Stop cannot take its successor.
-}
stopQuestion :: O.MonadOrville m => ProjectId -> RunId -> Time.UTCTime -> m (Either T.Text ())
stopQuestion project key episode =
  O.withTransaction $ do
    found <- lockRun key
    case DB.entity <$> found of
      Just run | E.runProjectId run == project && E.runStage run == Attention && E.runStageSince run == episode -> Right <$> requestStop key
      _ -> pure (Left "That question has changed. Review the run and try again.")

{- | Stop: an active run stops at its next step (an invocation is cancelled
at once); a run waiting for a person, or paused, stops now. Either way
nothing of it is accepted, its evidence is kept, and its Work Unit returns to
Ready (or stays in Backlog, when its person cancelled it). A run already
accepting its result is not stopped: its acceptance finishes, and its result
waits In review for its person ('accepting').
-}
requestStop :: O.MonadOrville m => RunId -> m ()
requestStop key =
  O.withTransaction $ do
    found <- lockRun key
    for_ found $ \r -> do
      let
        run = DB.entity r
      now <- liftIO Time.getCurrentTime
      case E.runStage run of
        stage | stage `L.elem` [Attention, Paused] -> do
          O.updateEntity DB.runTable key run {E.runStage = Stopped, E.runStageSince = now, E.runMessage = "Stopped by you. Nothing from this run was accepted.", E.runFinishedAt = Just now, E.runWaiting = ""}
          returnUnit (E.runUnitId run) Ready
        Accepting -> pure ()
        stage | stageActive stage -> O.updateEntity DB.runTable key run {E.runStopRequested = True}
        _ -> pure ()

{- | Pause: the run's Engineer is paused (nothing new starts for it, and
nothing of it goes on), and the run reaches its next safe boundary and waits
there, Paused: an invocation under way finishes first (so nothing it did is
lost and its usage stays known), as does an acceptance. Stop ends it at once.
-}
requestPause :: O.MonadOrville m => HumanId -> RunId -> m ()
requestPause human key =
  O.withTransaction $ do
    found <- lockRun key
    for_ found $ \r -> do
      setIntent human (E.runProjectId (DB.entity r)) Schedule.Paused
      when (stageActive (E.runStage (DB.entity r)) && E.runStage (DB.entity r) /= Accepting) $
        O.updateEntity DB.runTable key (DB.entity r) {E.runPauseRequested = True}

{- | Records what the person authorized the project's Engineer to do, and who,
as a new revision of its authorization: a claim the scheduler proposed under
an earlier one is refused ('claimRefusal'), wherever it waits (for the
folder's answer, or a lock), so a Pause or Stop is never outlived by it.
-}
setIntent :: O.MonadOrville m => HumanId -> ProjectId -> Schedule.Intent -> m ()
setIntent human project intent = do
  found <- lockEngineer project
  for_ found (writeIntent human intent)

lockEngineer :: O.MonadOrville m => ProjectId -> m (Maybe (DB.Entity Engineer.Engineer))
lockEngineer project =
  -- Read under its lock, as every writer of the row does, so nothing changed meanwhile (its reservation, its priority) is written back over.
  O.findFirstEntityBy DB.engineerTable $
    O.where_ (O.fieldEquals DB.engineerProjectField project)
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

writeIntent :: O.MonadOrville m => HumanId -> Schedule.Intent -> DB.Entity Engineer.Engineer -> m ()
writeIntent human intent e =
  O.updateEntity
    DB.engineerTable
    (DB.entityKey e)
    (DB.entity e)
      { Engineer.engineerIntent = intent
      , Engineer.engineerIntentBy = Just human
      , Engineer.engineerIntentRevision = Engineer.engineerIntentRevision (DB.entity e) + 1
      , Engineer.engineerRefusal = ""
      , Engineer.engineerRefusedUntil = Nothing
      }

{- | Resume a run waiting for a person. Retrying verification preserves
the candidate's attempt and allowance. Other answers renew the allowance
of attempts, unreadable answers and tokens. The run waits in Paused until
its Engineer is running and capacity admits it ('continueRun', which also
decides whether it goes on itself or, its basis or prerequisites having moved
meanwhile, in a linked fresh run). Other work goes on meanwhile. A Contract
revision waiting for approval is set aside: the Planner revises again, told
the person's answer.

The answer is to one question: the run must still wait since the moment the
person's page (the project's or the Inbox) showed (@episode@, its stage's
start); a later question of the same run is not answered by it (R4).
-}
resumeRun :: O.MonadOrville m => WorkspaceId -> HumanId -> RunId -> Int32 -> Time.UTCTime -> T.Text -> UsageConsent -> m (Either T.Text ())
resumeRun workspace human key intentRevision episode answer consent =
  resumeWithEffect workspace key intentRevision episode consent (\run -> resolveRun (receiptOf key run) human (answeredText <> consentText consent run)) $ \run ->
    let
      said = T.strip answer
    in
      Right
        run
          { E.runStage = if isJust (E.runPendingRevision run) then Planning else fromMaybe Planning (E.runResumeStage run)
          , E.runPendingRevision = Nothing
          , E.runFeedback =
              T.unlines
                ( ["Lockstep asked a person: " <> E.runMessage run]
                    <> ["Their answer: " <> said | not (T.null said)]
                    <> ["Earlier feedback: " <> E.runFeedback run | not (T.null (E.runFeedback run))]
                )
          , E.runMessage = "Resumed by you."
          }
 where
  answeredText =
    if T.null (T.strip answer) then "Resumed without an answer." else "Answered: " <> T.strip answer

{- | The Inbox's receipt of a person's decision on the run as it waits: the
question or approval of exactly this moment, and the revision waiting then.
-}
receiptOf :: RunId -> E.Run -> Receipt
receiptOf key run =
  Receipt
    { receiptRun = key
    , receiptKinds = [NoticeQuestion, NoticeApproval]
    , receiptEpisode = E.runStageSince run
    , receiptRevision = E.runPendingRevision run
    }

-- | What the receipt says of a new allowance authorized although some of the run's usage was unknown.
consentText :: UsageConsent -> E.Run -> T.Text
consentText consent run =
  if E.runUsageUnknown run && consent == AuthorizeDespiteUnknown
    then " A new allowance was authorized although some of the run's usage was unknown."
    else ""

{- | The person approves the Contract revision the run waits on (one that
changes what was agreed, R2-B5), exactly as their page showed it: that run's
revision of that number, still the one waiting (a stale page is refused). It
binds, recorded with who approved it, and the Implementer starts on it.
Otherwise as 'resumeRun'.
-}
approveRevision :: O.MonadOrville m => WorkspaceId -> HumanId -> RunId -> Int32 -> Time.UTCTime -> Int32 -> UsageConsent -> m (Either T.Text ())
approveRevision workspace human key intentRevision episode shown consent =
  resumeWithEffect workspace key intentRevision episode consent (\run -> record run >> resolveRun (receiptOf key run) human ("Approved Contract revision " <> T.pack (show shown) <> "." <> consentText consent run)) approve
 where
  approve run =
    case E.runPendingRevision run of
      Nothing -> Left "This run has no Contract revision waiting for your approval."
      Just numbered
        | numbered /= shown -> Left ("The revision you approved (" <> T.pack (show shown) <> ") is no longer the one waiting; revision " <> T.pack (show numbered) <> " is. Look at it, then decide.")
        | otherwise ->
            Right
              run
                { E.runStage = Implementing
                , E.runPendingRevision = Nothing
                , E.runRevalidates = Nothing
                , E.runFeedback = ""
                , E.runMessage = "Contract revision " <> T.pack (show numbered) <> " approved by you."
                }
  record run =
    for_ (E.runPendingRevision run) $ \numbered -> do
      found <-
        O.findFirstEntityBy DB.contractTable $
          O.where_ (O.andExpr (O.fieldEquals DB.contractRunField key) (O.fieldEquals DB.contractRevisionField numbered))
      for_ found $ \c ->
        O.updateEntity DB.contractTable (DB.entityKey c) (DB.entity c) {E.contractPending = False, E.contractApprovedBy = Just human}

{- | Whether the person, resuming a run some of whose usage is unknown,
authorizes a new allowance anyway (R2-B6): without it nothing more is sent to
the model, since what remains of the allowance cannot be established.
-}
data UsageConsent
  = KeepUsageGate
  | AuthorizeDespiteUnknown
  deriving (Eq)

{- | The checks every resumption passes, then the run as the resumption
makes it (and anything recorded with it, given the run as it was), in one
transaction, with its project locked: it is Paused, to go on at the stage the
resumption chose ('continueRun' checks the binding, the basis and capacity
when it does). A run some of whose usage is unknown resumes only with the
person's explicit authorization.
-}
resumeWithEffect :: O.MonadOrville m => WorkspaceId -> RunId -> Int32 -> Time.UTCTime -> UsageConsent -> (E.Run -> m ()) -> (E.Run -> Either T.Text E.Run) -> m (Either T.Text ())
resumeWithEffect workspace key intentRevision episode consent effect resume =
  O.withTransaction $ do
    found <- lockRun key
    case found of
      Just r
        | E.runStage (DB.entity r) == Attention && E.runStageSince (DB.entity r) /= episode ->
            pure (Left "This run asked something new since the page you answered from was shown; your answer was not applied. Look at what it asks now, then answer.")
        | E.runStage (DB.entity r) == Attention -> do
            let
              run = DB.entity r
            lockProjectRow (E.runProjectId run)
            engineer <- lockEngineer (E.runProjectId run)
            case resume run of
              _
                | fmap (Engineer.engineerIntentRevision . DB.entity) engineer /= Just intentRevision ->
                    pure (Left "The Engineer changed since this question was displayed. Review its state and submit again to authorize this run.")
                | E.runUsageUnknown run && consent /= AuthorizeDespiteUnknown ->
                    pure (Left "Some of this run's usage is unknown: an invocation ended without the provider reporting all it used, so what remains of the allowance cannot be established. To continue anyway, tick \"Authorize a new allowance although some usage is unknown\".")
              Left reason -> pure (Left reason)
              Right resumed -> do
                setting <- effectiveSetting workspace
                now <- liftIO Time.getCurrentTime
                effect run
                let
                  retryingCheck = E.runStage resumed == Verifying && isJust (E.runPendingAttempt run)
                O.updateEntity DB.runTable key $
                  resumed
                    { E.runStage = Paused
                    , E.runAnswerRevision = Just intentRevision
                    , E.runStageSince = now
                    , E.runResumeStage = Just (E.runStage resumed)
                    , E.runAttempts = if retryingCheck then E.runAttempts run else 0
                    , E.runUnreadable = if retryingCheck then E.runUnreadable run else 0
                    , E.runLimitTokens = if retryingCheck then E.runLimitTokens run else E.settingTokens setting
                    , E.runAllowanceUsed = if retryingCheck then E.runAllowanceUsed run else Just 0
                    , -- Authorized by the person: the gate opens; the invocations' unknown usage stays recorded as unknown.
                      E.runUsageUnknown = False
                    , E.runWaiting = ""
                    }
                engineeringMove (E.runUnitId run) InProgress
                pure (Right ())
      _ -> pure (Left "This run is not waiting for you.")

-- Engineers ------------------------------------------------------------------------------

{- | Start: the person authorizes the project's Engineer to take eligible
Ready work, one Work Unit after another, until they pause or stop it (and
lifts a pause). The scheduler dispatches it as capacity allows; Start itself
claims nothing.
-}
startEngineer :: O.MonadOrville m => HumanId -> ProjectId -> m ()
startEngineer human project =
  O.withTransaction (lockProjectRow project >> setIntent human project Schedule.Running)

{- | Pause: nothing new starts for the Engineer, and its executing run goes
on to its next safe boundary and waits there ('requestPause').
-}
pauseEngineer :: O.MonadOrville m => HumanId -> ProjectId -> m ()
pauseEngineer human project = void (controlEngineer human project Nothing Schedule.Paused)

-- | Stop withdraws all dispatch, cancelling only the writer or first continuation.
stopEngineer :: O.MonadOrville m => HumanId -> ProjectId -> m ()
stopEngineer human project = void (controlEngineer human project Nothing Schedule.Idle)

{- | Claims and acceptance already serialize on the folder lock. Acquire the
affected runs before the project, as continuation and settlement do. Recheck
the displayed revision only after both locks. Internal callers without a
browser form supply Nothing.
-}
controlEngineer :: O.MonadOrville m => HumanId -> ProjectId -> Maybe Int32 -> Schedule.Intent -> m (Either T.Text ())
controlEngineer human project expected intent =
  O.withTransaction $ do
    lockFolders
    held <-
      O.findEntitiesBy DB.runTable $
        O.where_ (O.andExpr (O.fieldEquals DB.runProjectField project) (O.fieldIn DB.runStageField (Planning :| [Implementing, Verifying, Reviewing, Accepting, Paused])))
          <> O.orderBy (O.orderByField DB.runStageSinceField O.ascendingOrder)
          <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)
    lockProjectRow project
    current <- lockEngineer project
    case expected of
      Just revision
        | fmap (Engineer.engineerIntentRevision . DB.entity) current /= Just revision ->
            pure (Left "The Engineer changed. Review its current state and try again.")
      _ -> do
        for_ current (writeIntent human intent)
        let
          active = L.find (stageActive . E.runStage . DB.entity) held
        case intent of
          Schedule.Idle -> for_ (active <|> listToMaybe held) (requestStop . DB.entityKey)
          Schedule.Paused -> for_ active $ \r ->
            when (E.runStage (DB.entity r) /= Accepting) $
              O.updateEntity DB.runTable (DB.entityKey r) (DB.entity r) {E.runPauseRequested = True}
          Schedule.Running -> pure ()
        pure (Right ())

{- | Pause all holds engineering and background briefings. Each executing run
reaches its next safe boundary and waits there; every Engineer keeps its own
intent, so Resume all lets each go on as it was.
-}
pauseAll :: O.MonadOrville m => HumanId -> m ()
pauseAll human = do
  saveInstallationLimit (\l -> l {S.limitPausedAll = True, S.limitPausedBy = Just human})
  executing <- O.findEntitiesBy DB.runTable (O.where_ activeStages)
  for_ executing $ \r ->
    O.withTransaction $ do
      found <- lockRun (DB.entityKey r)
      for_ (DB.entity <$> found) $ \current ->
        when (stageActive (E.runStage current) && E.runStage current /= Accepting) $
          O.updateEntity DB.runTable (DB.entityKey r) current {E.runPauseRequested = True}

-- | Resume all: dispatch goes on as each Engineer's own intent says.
resumeAll :: O.MonadOrville m => HumanId -> m ()
resumeAll human =
  saveInstallationLimit (\l -> l {S.limitPausedAll = False, S.limitPausedBy = Just human})

{- | Moves the project's Engineer one place up (or down) the installation's
priority order: it swaps places with its neighbour. A running Engineer is
never preempted: priority decides only who gets capacity next. Moves are made
one at a time (their own lock), each in one transaction, so a claim reads one
order or the other, never half of each; and a move writes only each
Engineer's priority, so a Pause, a Stop or a reservation made meanwhile is
never undone.
-}
movePriority :: O.MonadOrville m => ProjectId -> Bool -> m ()
movePriority project up =
  O.withTransaction $ do
    O.executeVoid O.SelectQuery (RawSql.fromString "SELECT pg_advisory_xact_lock(4380002)")
    ordered <- engineersInOrder
    for_ (L.zip [0 :: Int32 ..] (if up then raised ordered else lowered ordered)) $ \(n, e) ->
      when (Engineer.engineerPriority (DB.entity e) /= n) . void $
        O.updateFields
          DB.engineerTable
          (O.setField DB.engineerPriorityField n :| [])
          (Just (O.fieldEquals DB.engineerProjectField (Engineer.engineerProjectId (DB.entity e))))
 where
  moving = (== project) . Engineer.engineerProjectId . DB.entity
  raised ordered =
    case ordered of
      a : b : rest
        | moving b -> b : a : rest
        | otherwise -> a : raised (b : rest)
      _ -> ordered
  lowered ordered =
    case ordered of
      a : b : rest
        | moving a -> b : a : rest
        | otherwise -> a : lowered (b : rest)
      _ -> ordered

{- | Cancel: the person takes the Work Unit out of the work: it goes to
Backlog, and a run of it (executing, waiting or paused) is stopped, its
evidence kept, in the same transaction, with the project and every run of it
locked. A run that is accepting its result is not preempted: the cancel is
refused, and once the result is In review it is corrected instead. A run
that has not reached acceptance never does once it is stopped
('accepting'), so whichever comes first wins, and the page says which.
Accepted work is corrected instead.
-}
cancelUnit :: O.MonadOrville m => WorkUnitId -> m (Either T.Text ())
cancelUnit unit =
  O.withTransaction $ do
    -- Exclude new claims and acceptance while locking the existing runs.
    -- Settlement needs the project after its run, so take it last.
    lockFolders
    held <- unitRunsHeld unit
    found <- lockedUnit unit
    case fmap (WorkUnit.workUnitColumn . DB.entity) found of
      Just column
        | L.any ((== Accepting) . E.runStage . DB.entity) held ->
            pure (Left "Its result is being accepted now, so it cannot be cancelled. Once it is In review, correct it instead.")
        | column `L.elem` [Ready, InProgress, NeedsAttention] -> do
            engineeringMove unit Backlog
            Right () <$ for_ held (requestStop . DB.entityKey)
        | otherwise -> pure (Left "Only work that is Ready, In progress or Needs attention can be cancelled; accepted work is corrected instead.")
      Nothing -> pure (Left "The Work Unit no longer exists.")

-- | The unit's runs executing, waiting for a person or paused, each row locked.
unitRunsHeld :: O.MonadOrville m => WorkUnitId -> m [DB.Entity E.Run]
unitRunsHeld unit =
  O.findEntitiesBy DB.runTable $
    O.where_ (O.andExpr (O.fieldEquals DB.runUnitField unit) (O.fieldIn DB.runStageField (Planning :| [Implementing, Verifying, Reviewing, Accepting, Attention, Paused])))
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

{- | Retry: a Work Unit that waits in Needs attention without a run waiting
on it (its runs failed again and again) goes back to Ready, for the Engineer
to take again.
-}
retryUnit :: O.MonadOrville m => WorkUnitId -> m (Either T.Text ())
retryUnit unit =
  O.withTransaction $ do
    found <- lockedUnit unit
    waiting <- O.findFirstEntityBy DB.runTable (O.where_ (O.andExpr (O.fieldEquals DB.runUnitField unit) (O.fieldIn DB.runStageField (Attention :| [Paused]))))
    case fmap (WorkUnit.workUnitColumn . DB.entity) found of
      Just NeedsAttention
        | isJust waiting -> pure (Left "A run of this Work Unit waits for your answer: answer it, or stop it, instead.")
        | otherwise -> Right () <$ engineeringMove unit Ready
      _ -> pure (Left "Only work waiting in Needs attention can be retried.")

-- | The result a person's decision is about, as the page showed it: the run and its result revision.
data Decided
  = Decided RunId CommitId

{- | The unit, read again once its project is locked (R2-B8), so a decision is
made against the unit and runs as they are, one at a time.
-}
lockedUnit :: O.MonadOrville m => WorkUnitId -> m (Maybe (DB.Entity WorkUnit.WorkUnit))
lockedUnit unit = do
  before <- O.findEntity DB.workUnitTable unit
  case before of
    Nothing -> pure Nothing
    Just found -> do
      lockProjectRow (WorkUnit.workUnitProjectId (DB.entity found))
      O.findEntity DB.workUnitTable unit

-- | The provider warning recorded for a run whose invocation's end could not be confirmed.
unconfirmedEnd :: T.Text
unconfirmedEnd =
  "Lockstep could not confirm that an invocation of this run, and every process it started, ended. Nothing new is sent on any account until it can; the run's invocations say what is known."

-- | The unit's last technically accepted run.
lastAccepted :: O.MonadOrville m => WorkUnitId -> m (Maybe (DB.Entity E.Run))
lastAccepted unit =
  O.findFirstEntityBy DB.runTable $
    O.where_ (O.andExpr (O.fieldEquals DB.runUnitField unit) (O.fieldEquals DB.runStageField Accepted))
      <> O.orderBy (O.orderByField DB.runStageSinceField O.descendingOrder)

{- | The decision's receipt, if it is about the unit's current result (the
result reviewed, accepted at that moment); why not, otherwise.
-}
decidedCurrent :: O.MonadOrville m => WorkUnitId -> Decided -> m (Either T.Text Receipt)
decidedCurrent unit (Decided run result) = do
  latest <- lastAccepted unit
  pure $ case latest of
    Just r
      | DB.entityKey r == run && E.runAccepted (DB.entity r) == Just result ->
          Right Receipt {receiptRun = run, receiptKinds = [NoticeReview], receiptEpisode = E.runStageSince (DB.entity r), receiptRevision = Nothing}
    _ -> Left "This decision was about a result that is no longer the one waiting for you (the page was out of date). Look at the work again."

{- | The person accepts the technically accepted result they were shown: the
Work Unit is Done. Refused when the unit or its result changed since.
-}
acceptWork :: O.MonadOrville m => HumanId -> WorkUnitId -> Decided -> m (Either T.Text ())
acceptWork human unit decided =
  O.withTransaction $ do
    found <- lockedUnit unit
    case fmap (WorkUnit.workUnitColumn . DB.entity) found of
      Just InReview -> do
        current <- decidedCurrent unit decided
        case current of
          Left reason -> pure (Left reason)
          Right receipt -> do
            engineeringMove unit Done
            resolveRun receipt human "Accepted."
            pure (Right ())
      _ -> pure (Left "Only work in In review can be accepted.")

{- | The person accepts every result of the group they confirmed, or none: in
one transaction under the project's lock, each must be its Work Unit's current
result (In review, its last technically accepted run, the exact result
revision shown), all of the one project. Refused as a whole, naming each
result that changed, so a different group is never partly accepted. Each is
then accepted exactly as one accepted alone is ('acceptWork').
-}
acceptGroup :: O.MonadOrville m => HumanId -> ProjectId -> [Decided] -> m (Either T.Text Int)
acceptGroup human project decisions
  | L.null decisions = pure (Left "Choose the results to accept.")
  | L.length (L.nub [run | Decided run _ <- decisions]) /= L.length decisions = pure (Left "A result is listed twice.")
  | otherwise =
      O.withTransaction $ do
        lockProjectRow project
        checked <- traverse check decisions
        case lefts checked of
          [] -> do
            let
              receipts = [(unit, receipt) | Right (unit, receipt) <- checked]
              count = L.length receipts
            for_ receipts $ \(unit, receipt) -> do
              engineeringMove unit Done
              resolveRun receipt human ("Accepted, in a group of " <> T.pack (show count) <> ".")
            pure (Right count)
          reasons -> pure (Left ("Nothing was accepted: the group is no longer the one you were shown. " <> T.unwords reasons <> " Look at the results again."))
 where
  check decided@(Decided run _) = do
    found <- O.findEntity DB.runTable run
    case found of
      Just r | E.runProjectId (DB.entity r) == project -> do
        let
          unit = E.runUnitId (DB.entity r)
        current <- O.findEntity DB.workUnitTable unit
        let
          title = maybe "A Work Unit" (WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity) current
        case fmap (WorkUnit.workUnitColumn . DB.entity) current of
          Just InReview -> do
            receipt <- decidedCurrent unit decided
            pure $ case receipt of
              Right r' -> Right (unit, r')
              Left _ -> Left ("\"" <> title <> "\" has a newer result.")
          _ -> pure (Left ("\"" <> title <> "\" is no longer In review."))
      _ -> pure (Left "A result is not this project's.")

{- | The person corrects the accepted result they were shown: the correction
is added to the Work Unit and it goes back to Ready, to be engineered again on
top of what was accepted (the accepted result and its evidence stay). Work
that depends on it, directly or not, and was accepted on top of it goes back
to Ready too, unchanged, to be revalidated (R2-B8); a run of such work that
is still going is stopped.
-}
correctWork :: O.MonadOrville m => HumanId -> WorkUnitId -> Decided -> T.Text -> m (Either T.Text ())
correctWork human unit decided correction
  | T.null (T.strip correction) = pure (Left "Say what must change.")
  | otherwise =
      O.withTransaction $ do
        found <- lockCorrection unit
        case found of
          Just u
            | WorkUnit.workUnitColumn (DB.entity u) `L.elem` [InReview, Done] -> do
                current' <- decidedCurrent unit decided
                dependents <- dependentsOf (WorkUnit.workUnitProjectId (DB.entity u)) unit
                accepting' <- L.any (L.any ((== Accepting) . E.runStage . DB.entity)) <$> traverse (unitRunsHeld . DB.entityKey) dependents
                case current' of
                  Left reason -> pure (Left reason)
                  Right _
                    | accepting' -> pure (Left "Work that depends on it is having its result accepted now; correct it once that result is In review.")
                  Right receipt -> do
                    now <- liftIO Time.getCurrentTime
                    let
                      current = DB.entity u
                      day = T.pack (Time.formatTime Time.defaultTimeLocale "%Y-%m-%d" now)
                    O.updateEntity DB.workUnitTable unit $
                      current
                        { WorkUnit.workUnitDescription =
                            WorkUnit.workUnitDescription current
                              <> "\n\nCorrection ("
                              <> day
                              <> "): the accepted result must change. "
                              <> T.strip correction
                        }
                    engineeringMove unit Ready
                    resolveRun receipt human ("Correction asked: " <> T.strip correction)
                    {- What was accepted on top of it, directly or through others,
                    no longer stands as a prerequisite: each goes back to Ready,
                    unchanged, and cannot start until the corrected unit is
                    accepted again; then it is revalidated ('startRun') on the
                    new head (its accepted Contract checked again; the
                    Implementer only if it no longer holds). A run of one under
                    way is stopped (its evidence kept): it builds on the result
                    being corrected. -}
                    invalidateDependents dependents
                    pure (Right ())
          _ -> pure (Left "Only accepted work can be corrected.")

{- | The graph can change until the project is locked. Lock its unfinished
runs first, including questions that can be answered during correction.
Claims cannot introduce a new run under the folder lock. Only then read
the current graph and result and select the affected subset.
-}
lockCorrection :: O.MonadOrville m => WorkUnitId -> m (Maybe (DB.Entity WorkUnit.WorkUnit))
lockCorrection unit = do
  lockFolders
  before <- O.findEntity DB.workUnitTable unit
  case before of
    Nothing -> pure Nothing
    Just row -> do
      let
        project = WorkUnit.workUnitProjectId (DB.entity row)
      void . O.findEntitiesBy DB.runTable $
        O.where_ (O.andExpr (O.fieldEquals DB.runProjectField project) (O.fieldIn DB.runStageField (Planning :| [Implementing, Verifying, Reviewing, Accepting, Attention, Paused])))
          <> O.orderBy (O.orderByField DB.runStageSinceField O.ascendingOrder)
          <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)
      lockProjectRow project
      current <- O.findEntity DB.workUnitTable unit
      pure $ case current of
        Just u | WorkUnit.workUnitProjectId (DB.entity u) == project -> Just u
        _ -> Nothing

{- | Work that depends on a result no longer valid (corrected, or reopened to
be revalidated): each accepted one goes back to Ready, unchanged, and cannot
start until what it depends on is accepted again; then it is revalidated. A
run of one under way, or waiting (for a person, or paused), is stopped, its
evidence kept, so it never goes on on what is no longer valid.
-}
invalidateDependents :: O.MonadOrville m => [DB.Entity WorkUnit.WorkUnit] -> m ()
invalidateDependents dependents =
  for_ dependents $ \d ->
    case WorkUnit.workUnitColumn (DB.entity d) of
      column
        | column `L.elem` [InReview, Done] -> engineeringMove (DB.entityKey d) Ready
        | column `L.elem` [InProgress, NeedsAttention] -> do
            held <- O.findEntitiesBy DB.runTable (O.where_ (O.andExpr (O.fieldEquals DB.runUnitField (DB.entityKey d)) (O.fieldIn DB.runStageField (Planning :| [Implementing, Verifying, Reviewing, Accepting, Attention, Paused]))))
            for_ held (requestStop . DB.entityKey)
            when (L.null held) (engineeringMove (DB.entityKey d) Ready)
        | otherwise -> pure ()

-- | Every unit of the project that depends on the unit, directly or through others.
dependentsOf :: O.MonadOrville m => ProjectId -> WorkUnitId -> m [DB.Entity WorkUnit.WorkUnit]
dependentsOf project unit = do
  queue <- loadQueue project
  edges <- O.findEntitiesBy DB.dependencyTable (O.where_ (O.fieldEquals DB.dependencyProjectField project))
  let
    direct u = [Dependency.dependencyUnitId (DB.entity e) | e <- edges, Dependency.dependencyPrerequisiteId (DB.entity e) == u]
    reach seen frontier =
      case frontier of
        [] -> seen
        u : rest
          | Set.member u seen -> reach seen rest
          | otherwise -> reach (Set.insert u seen) (direct u <> rest)
    reached = Set.delete unit (reach Set.empty [unit])
  pure [u | u <- queueUnits queue, Set.member (DB.entityKey u) reached]
