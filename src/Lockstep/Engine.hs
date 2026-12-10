{-# LANGUAGE OverloadedStrings #-}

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
  , driveRun
  , effectiveSetting
  , defaultModel
  , saveSetting
  , startRun
  , requestStop
  , requestPause
  , resumeRun
  , approveRevision
  , UsageConsent (..)
  , Decided (..)
  , acceptWork
  , correctWork
  , activeRunOf
  , runKeyField
  ) where

import Control.Concurrent (ThreadId, forkIO, killThread, threadDelay)
import Control.Concurrent.MVar (MVar, modifyMVar_, readMVar)
import Control.Exception (SomeAsyncException, SomeException, finally, fromException, throwIO, try)
import Control.Monad (unless)
import Crypto.Random (getRandomBytes)
import Data.Aeson qualified as Aeson
import Data.Bifunctor (first)
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust, isNothing)
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Time qualified as Time
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Fleece.Aeson qualified as FA
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr
import System.Directory (createDirectory, createDirectoryIfMissing, getTemporaryDirectory, removeDirectoryRecursive)
import System.FilePath (takeDirectory, takeFileName)
import System.IO (FilePath)
import System.Posix.Files (readSymbolicLink)
import Text.Show (show)

import Lockstep.Admission (Admitted (..), admit, admitMoved)
import Lockstep.Data.Dependency qualified as Dependency
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.HostPath (hostPathToFilePath)
import Lockstep.Data.JsonSchema (jsonSchema)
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
import Lockstep.Effects.Provider (RoleRequest (..))
import Lockstep.Engine.Binding (currentBinding, runBindingProblem)
import Lockstep.Engine.Machinery (Checkpoint (..), Ended (..), Machinery (..), Place (..), RoleEnding (..), RoleResult (..))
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
  , Next (..)
  , Policy (..)
  , ReviewVerdict (..)
  , Revision (..)
  , Role (..)
  , Scrutiny (..)
  , Stage (..)
  , Usage (..)
  , afterCandidateRefused
  , afterChecks
  , afterImplementer
  , afterReview
  , afterUnreadable
  , behaviorChecks
  , commandPrograms
  , contractRefusal
  , declaredOutputs
  , defaultModel
  , defaultPolicy
  , failsAsStated
  , inScope
  , projectChecks
  , reportedComplete
  , reportedUsage
  , revisionOf
  , roleLabel
  , roleTools
  , scrutinyOf
  , stageActive
  , stageLabel
  , toolchainPrograms
  , unitObligations
  , usageTotal
  )
import Lockstep.Kernel.GitBasis (Change (..), CommitId, TreeEntry (..), TreeMode (..), commitIdFromText, commitIdText, developmentBranch)
import Lockstep.Kernel.Identity (HumanId, ProjectId, RunId, WorkUnitId, WorkspaceId, identityText)
import Lockstep.Kernel.Queue (Column (..))
import Lockstep.Kernel.Runner (RunOutcome (..))
import Lockstep.Projects (activeRunExists, activeRunExistsBesides, askAboutFolderAgain, lockFolders)
import Lockstep.Runs (artifactPath, changeDiff, plainName, sha256Hex)
import Lockstep.WorkQueue (Queue (..), engineeringMove, loadQueue, nextEligible)

data Engine
  = Engine
  { enginePool :: O.ConnectionPool
  , engineState :: FilePath
  -- ^ the service's state directory (artifacts are kept under it)
  , engineMachinery :: Machinery
  , engineLog :: T.Text -> IO ()
  , engineDriving :: MVar (Map.Map RunId ThreadId)
  -- ^ the runs a thread is driving now
  }

db :: Engine -> O.Orville a -> IO a
db engine =
  O.runOrville (enginePool engine)

-- The worker -----------------------------------------------------------------------

{- | Drives every active run on a thread of its own, checking for newly
started runs every second. Once a minute it also tries again to confirm the
end of any invocation left unsettled by a run no longer active (one stopped
by a person while waiting), so the installation is free again once it is.
When the engine is stopped, so is every thread it started: a run is never
driven by a service that has stopped.
-}
runEngine :: Engine -> IO ()
runEngine engine =
  loop (0 :: Int) `finally` stopAll
 where
  loop tick = do
    found <- trySync (db engine (O.findEntitiesBy DB.runTable (O.where_ activeStages)))
    case found of
      Left e -> engineLog engine ("engine: " <> T.pack (show e))
      Right runs ->
        for_ runs $ \r -> do
          let
            key = DB.entityKey r
          modifyMVar_ (engineDriving engine) $ \driving ->
            if Map.member key driving
              then pure driving
              else do
                thread <- forkIO (driveRun engine key `finally` modifyMVar_ (engineDriving engine) (pure . Map.delete key))
                pure (Map.insert key thread driving)
    when (tick `mod` 60 == 59) $ do
      settled <- trySync (settleAbandoned engine)
      case settled of
        Left e -> engineLog engine ("engine: " <> T.pack (show e))
        Right () -> pure ()
    threadDelay 1000000
    loop (tick + 1)
  stopAll = do
    driving <- readMVar (engineDriving engine)
    for_ (Map.elems driving) killThread

activeStages :: Expr.BooleanExpr
activeStages =
  O.fieldIn DB.runStageField (Planning :| [Implementing, Verifying, Reviewing, Accepting])

openInvocations :: Expr.BooleanExpr
openInvocations =
  O.fieldIn E.invocationStateField (E.InvocationRunning :| [E.InvocationUnsettled])

{- | After the service stopped (crashed, restarted, a new folder request):
every invocation it left running is cancelled in the provider, which must
confirm it ended, and every process of its role in the VM is ended (or the VM
confirmed stopped); one whose end cannot be confirmed stays unsettled and
blocks every new dispatch (R2-B6). Every active run but one accepting its
result is moved to Needs attention, to resume where it was. An accepting run
is finished by its driver from the branch itself.
-}
recoverRuns :: Engine -> IO ()
recoverRuns engine = do
  open <- db engine (O.findEntitiesBy DB.invocationTable (O.where_ openInvocations))
  for_ open (settleOpen engine)
  runs <- db engine (O.findEntitiesBy DB.runTable (O.where_ activeStages))
  for_ runs $ \r ->
    unless (E.runStage (DB.entity r) == Accepting) $
      toAttention engine (DB.entityKey r) (E.runStage (DB.entity r)) $
        "Lockstep stopped while this run was in "
          <> stageLabel (E.runStage (DB.entity r))
          <> ". Nothing was accepted. Resume to continue from there."

-- | Tries again to settle the invocations of runs that are no longer active.
settleAbandoned :: Engine -> IO ()
settleAbandoned engine = do
  open <- db engine (O.findEntitiesBy DB.invocationTable (O.where_ openInvocations))
  for_ open $ \i -> do
    run <- db engine (O.findEntity DB.runTable (E.invocationRunId (DB.entity i)))
    unless (maybe False (stageActive . E.runStage . DB.entity) run) $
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
  found <- db engine (O.findEntity DB.runTable (E.invocationRunId invocation))
  case found of
    Nothing -> pure False
    Just r -> do
      ended <- confirmEnded (engineMachinery engine) (placeOf (E.runProjectId (DB.entity r)) (E.invocationRole invocation)) (E.invocationExchange invocation)
      now <- Time.getCurrentTime
      let
        recorded = E.invocationUsage invocation
        complete = reportedComplete (endedUsage ended)
        usage = laterUsage recorded (reportedUsage (endedUsage ended))
        added = maybe 0 usageTotal usage - maybe 0 usageTotal recorded
        usageNote =
          case usage of
            _ | complete -> ""
            Nothing -> " Its usage is unknown: the provider reported none."
            Just _ -> " Its whole usage is unknown: the provider reported only part of it."
        {- What is not known stays unknown (R2-B6): the run sends nothing more
        until a person authorizes it. An invocation not yet confirmed ended
        (still running, or already unsettled) may still be spending, so every
        incomplete account of it keeps the run's usage unknown, even after a
        person authorized a new allowance past it: each Resume past it asks
        again. -}
        counted current =
          current
            { E.runTokens = E.runTokens current + fromIntegral (max 0 added)
            , E.runUsageUnknown = E.runUsageUnknown current || (not complete && E.invocationState invocation /= E.InvocationSettled)
            }
      if endedConfirmed ended
        then do
          db engine . O.withTransaction $ do
            O.updateEntity DB.invocationTable (DB.entityKey i) $
              (withUsage usage invocation)
                { E.invocationState = E.InvocationSettled
                , E.invocationOutcome = if E.invocationState invocation == E.InvocationRunning then E.OutcomeInterrupted else E.invocationOutcome invocation
                , E.invocationDetail = E.invocationDetail invocation <> "\nLockstep cancelled it and confirmed it ended." <> usageNote
                , E.invocationFinishedAt = Just now
                }
            withRun (DB.entityKey r) counted
          pure True
        else do
          db engine . O.withTransaction $ do
            O.updateEntity DB.invocationTable (DB.entityKey i) $
              (withUsage usage invocation)
                { E.invocationState = E.InvocationUnsettled
                , E.invocationOutcome = E.OutcomeUnsettled
                , E.invocationDetail = "Lockstep could not confirm that this invocation, and every process it started, ended. Nothing new runs until it can."
                }
            withRun (DB.entityKey r) counted
          pure False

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

-- | Where a role works: the Reviewer in the verifier, every other role in the project's development VM.
placeOf :: ProjectId -> Role -> Place
placeOf project role =
  case role of
    Reviewer -> Verifier
    _ -> DevelopmentOf project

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
      if not (stageActive stage)
        then releaseDevelopment (engineMachinery engine) (E.runProjectId run)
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
  open <- db engine (O.findEntitiesBy DB.invocationTable (O.where_ (O.andExpr (O.fieldEquals DB.invocationRunField key) openInvocations)))
  settled <- traverse (settleOpen engine) open
  case () of
    _
      | not (L.and settled) ->
          toAttention engine key stage "An invocation of this run could not be confirmed ended (the provider, or a process it started in the VM). Nothing new runs until it is; Resume to try again."
      | stage /= Accepting && E.runStopRequested run -> finish engine key Stopped Ready "Stopped by you. Nothing from this run was accepted."
      | stage /= Accepting && E.runPauseRequested run -> toAttention engine key stage "Paused by you. Resume to continue."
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
  case E.runBinding run of
    Nothing -> pure ()
    Just binding -> do
      prepared <- prepareDevelopment engine run (Just [])
      ready <- either (pure . Left) (const (readiness engine project binding)) prepared
      case ready of
        Left reason -> toAttention engine key Planning reason
        Right programs -> do
          brief <- unitBrief engine run binding
          previous <- latestContract engine key
          heard <-
            askRole
              engine
              r
              Planner
              (DevelopmentOf project)
              (fmap (E.contractRevision . DB.entity) previous)
              (jsonSchema contractSchema)
              plannerSystem
              (plannerPrompt brief programs (fmap (E.contractBody . DB.entity) previous) (E.runFeedback run))
              1800
              contractSchema
          for_ heard (settleContract engine r binding (fmap DB.entity previous))

{- | Whether the project's VM has every program its build and test commands
run, checked before any model call: a missing one asks a person, saying how
to provide it (the VMs have no network; only their image's programs). And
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
                <> ", which its build or test command runs. The VMs have no network and only the programs of their image. Add the Ubuntu packages that provide them to the image (on the computer running Lockstep: ./lockstep vm-image PACKAGE...) and Resume; or Stop this run, change the project's build or test command, and Start again. Nothing was sent to the model."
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
        withVerifier engine (DB.entityKey r) $ do
          restored <- restoreIn machinery Verifier (encodeFrames basis)
          case restored of
            Left reason -> pure (Left (TestFirstUnavailable reason))
            Right () -> do
              ran <- isolatedChecks engine (declaredOutputs (contractObligations contract)) (recordCheck engine (DB.entityKey r) 0 (E.runBasis run) BeforeWork) checks
              pure (first TestFirstUnavailable (fmap (L.zip checks) ran))
      pure $ case held of
        Left reason -> Left (TestFirstUnavailable reason)
        Right (Left problem) -> Left problem
        Right (Right results) ->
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
                      (setCounters after current)
                        { E.runStage = Verifying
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
      held <- withVerifier engine key (verifyHeld engine r (DB.entity c) candidate)
      case held of
        Left reason -> toAttention engine key Verifying reason
        Right () -> pure ()
    _ -> transition engine key (\current -> current {E.runStage = Implementing})

{- | The verifier for this caller alone, newly started and confirmed fresh,
stopped (confirmed) afterwards whatever happened; a stop that cannot be
confirmed is logged, and the next acquisition refuses until it is.
-}
withVerifier :: Engine -> RunId -> IO a -> IO (Either T.Text a)
withVerifier engine key action = do
  let
    machinery = engineMachinery engine
  held <- acquireVerifier machinery
  case held of
    Left reason -> pure (Left reason)
    Right () -> do
      let
        release = do
          released <- releaseVerifier machinery
          case released of
            Left reason -> engineLog engine ("engine: run " <> identityText key <> ": the verifier could not be confirmed stopped: " <> reason)
            Right () -> pure ()
      (Right <$> action) `finally` release

verifyHeld :: Engine -> DB.Entity E.Run -> E.ContractRevision -> CommitId -> IO ()
verifyHeld engine r revision candidate = do
  let
    key = DB.entityKey r
    run = DB.entity r
    machinery = engineMachinery engine
    contract = E.contractBody revision
    attempt = E.runAttempts run
  repository <- repositoryPathOf engine (E.runProjectId run)
  frames <- maybe (pure (Left "the project's repository is missing")) (\path -> first framesProblemText <$> commitFrames path candidate []) repository
  restored <- either (pure . Left) (restoreIn machinery Verifier . encodeFrames) frames
  case restored of
    Left reason -> toAttention engine key Verifying ("The verifier could not be prepared: " <> reason)
    Right () -> do
      (results, tampered) <- runChecks engine key attempt candidate (declaredOutputs (contractObligations contract)) (contractChecks contract)
      let
        failed = [line | Recorded outcome _ line <- results, outcome /= E.CheckPassed] <> maybe [] pure tampered
      artifact <-
        case (failed, contractArtifact contract) of
          ([], Just path) -> fetchArtifact engine key attempt candidate (E.contractRevision revision) path
          _ -> pure (Right Nothing)
      outputs <- generatedIn machinery Verifier
      let
        failure =
          case (failed, artifact) of
            ([], Right _) -> Nothing
            ([], Left reason) -> Just reason
            _ -> Just (T.intercalate "\n\n" failed)
        (next, after) = afterChecks (E.runPolicy run) (E.runCounters run) failure
        checks = T.unlines [line | Recorded _ _ line <- results]
      now <- Time.getCurrentTime
      case next of
        Review -> do
          transition engine key $ \current ->
            current
              { E.runStage = Reviewing
              , E.runStageSince = now
              , E.runArtifact = fromRight Nothing artifact
              , E.runOutputs = T.unlines outputs
              }
          reviewWhileHeld engine key revision candidate checks (T.unlines outputs)
        _ -> decide engine key Implementing (next, after) "Independent verification failed."

{- | The checks in order, each followed by confirming that the candidate's
files are as restored (R2-B4): a check that changed them (or whose effect
cannot be confirmed) ends verification, so no later check and no review sees
anything but the exact candidate. Outputs the checks leave beside it (files
the candidate does not have) are allowed and listed.
-}
runChecks :: Engine -> RunId -> Int32 -> CommitId -> [T.Text] -> [ContractCheck] -> IO ([Recorded], Maybe T.Text)
runChecks engine key attempt candidate keep =
  go []
 where
  go done checks =
    case checks of
      [] -> pure (L.reverse done, Nothing)
      check : rest -> do
        cleaned <- leftBefore engine keep (L.null done) check
        case cleaned of
          Left reason -> pure (L.reverse done, Just reason)
          Right () -> do
            recorded <- recordCheck engine key attempt candidate OnCandidate check
            intact <- intactIn (engineMachinery engine) Verifier
            case intact of
              Right [] -> go (recorded : done) rest
              Right changed ->
                pure
                  ( L.reverse (recorded : done)
                  , Just ("The check " <> checkName check <> " changed the candidate's own files (" <> T.intercalate ", " (L.take 20 changed) <> "), so the candidate was not verified as it is. Checks may only add files beside it.")
                  )
              Left reason ->
                pure (L.reverse (recorded : done), Just ("Whether the check " <> checkName check <> " changed the candidate could not be confirmed: " <> reason))

{- | The checks in order, as 'runChecks' runs them, each starting from the
workspace as restored and the declared outputs: what it gives for each check,
or why one could not run so.
-}
isolatedChecks :: Engine -> [T.Text] -> (ContractCheck -> IO a) -> [ContractCheck] -> IO (Either T.Text [a])
isolatedChecks engine keep each =
  go []
 where
  go done checks =
    case checks of
      [] -> pure (Right (L.reverse done))
      check : rest -> do
        cleaned <- leftBefore engine keep (L.null done) check
        case cleaned of
          Left reason -> pure (Left reason)
          Right () -> each check >>= \result -> go (result : done) rest

{- | Before every check but the first, what the earlier checks left beside
the workspace's files is removed, but the declared outputs (R2-B4), so no
check's leftovers become another's inputs.
-}
leftBefore :: Engine -> [T.Text] -> Bool -> ContractCheck -> IO (Either T.Text ())
leftBefore engine keep isFirst check
  | isFirst = pure (Right ())
  | otherwise = do
      cleaned <- cleanIn (engineMachinery engine) Verifier keep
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
recordCheck :: Engine -> RunId -> Int32 -> CommitId -> CheckPhase -> ContractCheck -> IO Recorded
recordCheck engine key attempt commit phase check = do
  result <- checkIn (engineMachinery engine) (checkCommand check) 1200
  let
    beforeWork = phase == BeforeWork
    (outcome, exitStatus, out, err, millis) =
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
    shown = outcome == E.CheckPassed || outcome == E.CheckFailedFirst
  db engine . void . O.insertEntity DB.checkResultTable $
    E.CheckResult
      { E.checkRunId = key
      , E.checkAttempt = attempt
      , E.checkCandidate = commit
      , E.checkName = checkName check
      , E.checkCommand = checkCommand check
      , E.checkOutcome = outcome
      , E.checkExit = fmap fromIntegral exitStatus
      , E.checkStdout = T.takeEnd 65536 out
      , E.checkStderr = T.takeEnd 65536 err
      , E.checkMillis = fromIntegral millis
      }
  pure . Recorded outcome exitStatus $
    T.unlines
      [ "Check " <> checkName check <> " (" <> checkCommand check <> "): " <> E.checkOutcomeText outcome <> maybe "" (\n -> ", exit status " <> T.pack (show n)) exitStatus
      , if shown && not beforeWork then "" else "Output (last part):\n" <> T.takeEnd 3000 out <> "\n" <> T.takeEnd 3000 err
      ]
 where
  decoded = TE.decodeUtf8With lenientDecode

{- | The Contract's artifact, fetched from the verifier, kept under the state
directory by its SHA-256 and recorded with the attempt, candidate and
Contract revision whose verification built it (R2-B4): its file name, or why
there is none.
-}
fetchArtifact :: Engine -> RunId -> Int32 -> CommitId -> Int32 -> T.Text -> IO (Either T.Text (Maybe T.Text))
fetchArtifact engine key attempt candidate revision path = do
  fetched <- fetchFrom (engineMachinery engine) path
  case fetched of
    Left reason -> pure (Left ("The Contract's artifact " <> path <> " was not built: " <> reason))
    Right bytes -> do
      let
        digest = sha256Hex bytes
      case (plainName (T.pack (takeFileName (T.unpack path))), artifactPath (engineState engine) key digest) of
        (Just name, Just file) -> do
          createDirectoryIfMissing True (takeDirectory file)
          BS.writeFile file bytes
          db engine . void . O.insertEntity DB.artifactTable $
            E.Artifact
              { E.artifactRunId = key
              , E.artifactAttempt = attempt
              , E.artifactCandidate = candidate
              , E.artifactContract = revision
              , E.artifactName = name
              , E.artifactSha256 = digest
              , E.artifactSize = fromIntegral (BS.length bytes)
              }
          pure (Right (Just name))
        _ -> pure (Left ("The Contract's artifact path " <> path <> " names no file."))

{- | The Reviewer, in the verifier that holds the candidate, until the run
leaves review (an unreadable answer asks it again, while the policy allows).
It is given every refinement of the Contract to scrutinize and the test-first
evidence.
-}
reviewWhileHeld :: Engine -> RunId -> E.ContractRevision -> CommitId -> T.Text -> T.Text -> IO ()
reviewWhileHeld engine key revision candidate checks outputs = do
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
              Verifier
              (Just (E.contractRevision revision))
              (jsonSchema reviewerSchema)
              reviewerSystem
              (reviewerPrompt brief contract refinements (E.contractTestFirst revision) diff checks outputs)
              1800
              reviewerSchema
          case fmap (\answer -> (answer, scrutinyOf (L.genericLength refinements) (fromMaybe [] (reviewerRulings answer)))) heard of
            Nothing -> reviewWhileHeld engine key revision candidate checks outputs
            -- The refinements bind only when the Reviewer upheld each one (R2-B5).
            Just (_, ScrutinyUnanswered missing) -> do
              unreadable engine key Reviewer ("the review did not rule on every refinement of the Contract (not ruled on: " <> T.intercalate ", " (fmap (T.pack . show) missing) <> "). Rule on each by its number, upheld or not, with a reason.")
              reviewWhileHeld engine key revision candidate checks outputs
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
                  transition engine key $ \current ->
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
                (Nothing, Right _) -> AcceptedNow <$ recordAcceptance key candidate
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
                          AcceptedNow <$ recordAcceptance key candidate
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
-}
recordAcceptance :: O.MonadOrville m => RunId -> CommitId -> m ()
recordAcceptance key candidate = do
  now <- liftIO Time.getCurrentTime
  found <- lockRun key
  for_ found $ \r -> do
    let
      run = DB.entity r
    O.updateEntity DB.runTable key run {E.runStage = Accepted, E.runStageSince = now, E.runAccepted = Just candidate, E.runFinishedAt = Just now}
    repository <- repositoryOf (E.runProjectId run)
    for_ repository $ \rep ->
      O.updateEntity DB.repositoryTable (DB.entityKey rep) (DB.entity rep) {Repository.repositoryDevelopmentHead = Just candidate}
    engineeringMove (E.runUnitId run) InReview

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
      | E.runTokens (DB.entity current) >= E.runLimitTokens (DB.entity current) ->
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
  exchange <- TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 16 :: IO BS.ByteString)
  invocation <-
    db engine . O.insertAndReturnEntity DB.invocationTable $
      E.Invocation
        { E.invocationRunId = key
        , E.invocationRole = role
        , -- The Implementer makes the next attempt; the Reviewer reviews the one just recorded.
          E.invocationAttempt = E.runAttempts run + (if role == Implementer then 1 else 0)
        , E.invocationContract = revision
        , E.invocationExchange = exchange
        , E.invocationModel = E.runModel run
        , E.invocationState = E.InvocationRunning
        , E.invocationOutcome = E.OutcomeRunning
        , E.invocationDetail = ""
        , E.invocationInputTokens = Nothing
        , E.invocationOutputTokens = Nothing
        , E.invocationCacheWriteTokens = Nothing
        , E.invocationCacheReadTokens = Nothing
        , E.invocationAnswer = Nothing
        , E.invocationFinishedAt = Nothing
        }
  let
    request =
      RoleRequest
        { requestExchange = exchange
        , requestModel = E.runModel run
        , requestEffort = E.runEffort run
        , requestTools = roleTools role
        , requestSchema = schema
        , requestSystem = system
        , requestPrompt = prompt
        , requestTimeoutSeconds = timeout
        }
    spent usage = fromIntegral (E.runTokens run) + maybe 0 usageTotal usage
    shouldCancel usage = do
      now <- db engine (O.findEntity DB.runTable key)
      pure $ case now of
        Nothing -> True
        Just f -> E.runStopRequested (DB.entity f) || E.runPauseRequested (DB.entity f) || spent usage > fromIntegral (E.runLimitTokens run)
  result <- invoke (engineMachinery engine) place request shouldCancel
  let
    usage = reportedUsage (roleUsage result)
    -- Only a final result reports the whole usage; otherwise what remains of the allowance is unknown.
    complete = reportedComplete (roleUsage result)
    overLimit = spent usage > fromIntegral (E.runLimitTokens run)
    decoded =
      case roleEnding result of
        RoleAnswered value -> Just (FA.decode decoder (Aeson.encode value))
        _ -> Nothing
    (outcome, detail) =
      case (roleEnding result, decoded) of
        (RoleUnsettled d, _) -> (E.OutcomeUnsettled, d)
        (_, _) | overLimit -> (E.OutcomeOverLimit, "The run's token allowance was reached.")
        (RoleAnswered _, _) | not complete -> (E.OutcomeUsageUnknown, "The provider did not report the invocation's whole usage, so what remains of the run's allowance is unknown; the answer was not used.")
        (RoleAnswered _, Just (Right _)) -> (E.OutcomeAnswered, "")
        (RoleAnswered _, Just (Left problem)) -> (E.OutcomeMalformed, "The answer does not have the required shape: " <> T.pack problem)
        (RoleAnswered _, Nothing) -> (E.OutcomeMalformed, "The answer does not have the required shape.")
        (RoleMalformed d, _) -> (E.OutcomeMalformed, d)
        (RoleCancelled, _) -> (E.OutcomeCancelled, "")
        (RoleTimedOut, _) -> (E.OutcomeTimedOut, "The role did not finish within " <> T.pack (show (timeout `div` 60)) <> " minutes.")
        (RoleUncertain d, _) -> (E.OutcomeUncertain, d)
        (RoleFailed d, _) -> (E.OutcomeFailed, d)
    answerText =
      case roleEnding result of
        RoleAnswered value -> Just (TE.decodeUtf8With lenientDecode (LBS.toStrict (Aeson.encode value)))
        _ -> Nothing
  now <- Time.getCurrentTime
  db engine . O.withTransaction $ do
    O.updateEntity DB.invocationTable (DB.entityKey invocation) $
      (withUsage usage (DB.entity invocation))
        { E.invocationState = if outcome == E.OutcomeUnsettled then E.InvocationUnsettled else E.InvocationSettled
        , E.invocationOutcome = outcome
        , E.invocationDetail = T.unlines (detail : "" : "Activity:" : roleActivity result)
        , E.invocationAnswer = answerText
        , E.invocationFinishedAt = if outcome == E.OutcomeUnsettled then Nothing else Just now
        }
    withRun key $ \current ->
      current
        { E.runTokens = E.runTokens current + maybe 0 (fromIntegral . usageTotal) usage
        , E.runUsageUnknown = E.runUsageUnknown current || not complete
        }
  let
    label = roleLabel role
  case (outcome, decoded) of
    (E.OutcomeUnsettled, _) ->
      Nothing <$ toAttention engine key (E.runStage run) ("The " <> label <> "'s invocation could not be confirmed ended: " <> detail <> " Nothing new runs until it is; Resume to try again.")
    (E.OutcomeOverLimit, _) -> Nothing <$ toAttention engine key (E.runStage run) (allowanceUsed run)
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
    Accept -> transition engine key (\current -> (setCounters after current) {E.runStage = Accepting, E.runStageSince = now})

setCounters :: Counters -> E.Run -> E.Run
setCounters counters run =
  run
    { E.runAttempts = fromIntegral (countAttempts counters)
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

-- | Needs attention: the question, where to resume, and the Work Unit in Needs attention.
toAttention :: Engine -> RunId -> Stage -> T.Text -> IO ()
toAttention engine key stage message = do
  now <- Time.getCurrentTime
  db engine . O.withTransaction $ do
    found <- lockRun key
    for_ found $ \r -> do
      let
        run = DB.entity r
      when (stageActive (E.runStage run)) $ do
        O.updateEntity DB.runTable key $
          run
            { E.runStage = Attention
            , E.runStageSince = now
            , E.runResumeStage = Just (if stage == Reviewing then Verifying else stage)
            , E.runMessage = message
            , E.runPauseRequested = False
            }
        engineeringMove (E.runUnitId run) NeedsAttention

-- | Ends a run (Stopped or Failed) and returns its Work Unit to the column given.
finish :: Engine -> RunId -> Stage -> Column -> T.Text -> IO ()
finish engine key stage column message = do
  now <- Time.getCurrentTime
  db engine . O.withTransaction $ do
    found <- lockRun key
    for_ found $ \r -> do
      let
        run = DB.entity r
      O.updateEntity DB.runTable key run {E.runStage = stage, E.runStageSince = now, E.runMessage = message, E.runFinishedAt = Just now}
      engineeringMove (E.runUnitId run) column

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
  held <- holdDevelopment machinery project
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

-- | The Work Unit and the project's settings as the run was started on them; the project's name as it is.
unitBrief :: Engine -> E.Run -> E.RunBinding -> IO UnitBrief
unitBrief engine run binding = do
  project <- db engine (O.findEntity DB.projectTable (E.runProjectId run))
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
      }

-- Settings -----------------------------------------------------------------------------

-- | The workspace's provider setting, or the defaults until the owner saves one.
effectiveSetting :: O.MonadOrville m => WorkspaceId -> m E.ProviderSetting
effectiveSetting workspace = do
  found <- O.findFirstEntityBy DB.providerSettingTable (O.where_ (O.fieldEquals DB.providerWorkspaceField workspace))
  pure (maybe defaults DB.entity found)
 where
  defaults =
    E.ProviderSetting
      { E.settingWorkspaceId = workspace
      , E.settingModel = defaultModel
      , E.settingEffort = Nothing
      , E.settingAttempts = fromIntegral (policyAttempts defaultPolicy)
      , E.settingSupersessions = fromIntegral (policySupersessions defaultPolicy)
      , E.settingUnreadable = fromIntegral (policyUnreadable defaultPolicy)
      , E.settingTokens = fromIntegral (policyTokens defaultPolicy)
      }

saveSetting :: O.MonadOrville m => E.ProviderSetting -> m ()
saveSetting setting = do
  found <- O.findFirstEntityBy DB.providerSettingTable (O.where_ (O.fieldEquals DB.providerWorkspaceField (E.settingWorkspaceId setting)))
  case found of
    Just s -> O.updateEntity DB.providerSettingTable (DB.entityKey s) setting
    Nothing -> O.insertEntity DB.providerSettingTable setting

-- A person's actions --------------------------------------------------------------------

-- | The project's active run, or its run waiting for a person, if any.
activeRunOf :: O.MonadOrville m => ProjectId -> m (Maybe (DB.Entity E.Run))
activeRunOf project =
  O.findFirstEntityBy DB.runTable $
    O.where_
      ( O.andExpr
          (O.fieldEquals DB.runProjectField project)
          (O.fieldIn DB.runStageField (Planning :| [Implementing, Verifying, Reviewing, Accepting, Attention]))
      )

elsewhereBusy :: T.Text
elsewhereBusy =
  "The Engineer is working on another Work Unit on this computer, or a provider invocation has not been confirmed ended. One run works at a time; wait for it, or stop it, first."

{- | Starts the Engineer on a Work Unit: only the project's first eligible
Ready unit, only while nothing else of the project is in progress or waiting
for a person, only while nothing executes anywhere in the installation
(R2-B7), and only once the repository is admitted. The run's limits, provider
configuration and binding (what it works on, 'currentBinding') are fixed now.
-}
startRun :: O.MonadOrville m => FilePath -> HumanId -> WorkspaceId -> ProjectId -> WorkUnitId -> m (Either T.Text RunId)
startRun stateDirectory human workspace project unit = do
  -- The first write (the development branch) is bound to the folder as the launcher measures it now.
  askAboutFolderAgain stateDirectory project
  O.withTransaction $ do
    lockFolders
    lockProjectRow project
    busy <- activeRunOf project
    elsewhere <- activeRunExists
    queue <- loadQueue project
    case (busy, nextEligible queue) of
      (Just _, _) -> pure (Left "The Engineer is already working on a Work Unit of this project, or waiting for your answer about one. Finish or stop that first.")
      _ | elsewhere -> pure (Left elsewhereBusy)
      (_, Just eligible)
        | eligible /= unit -> pure (Left "Only the first Ready Work Unit whose prerequisites are met can be started. Move this one to the top of Ready, or finish what it depends on.")
      (_, Nothing) -> pure (Left "This Work Unit cannot be started: it is not Ready, or what it depends on is not finished.")
      _ -> do
        -- Everything that may refuse comes before admission, which makes the branch on a first run.
        binding <- currentBinding project unit
        admitted <- either (pure . Left) (const (admit stateDirectory project)) binding
        case (admitted, binding) of
          (Left reason, _) -> pure (Left reason)
          (_, Left reason) -> pure (Left reason)
          (Right a, Right bound) -> do
            setting <- effectiveSetting workspace
            now <- liftIO Time.getCurrentTime
            run <-
              O.insertAndReturnEntity DB.runTable $
                E.Run
                  { E.runProjectId = project
                  , E.runUnitId = unit
                  , E.runStartedBy = human
                  , E.runStage = Planning
                  , E.runStageSince = now
                  , E.runBasis = admittedHead a
                  , E.runCandidate = Nothing
                  , E.runAccepted = Nothing
                  , E.runAttempts = 0
                  , E.runSupersessions = 0
                  , E.runUnreadable = 0
                  , E.runLimitAttempts = E.settingAttempts setting
                  , E.runLimitSupersessions = E.settingSupersessions setting
                  , E.runLimitUnreadable = E.settingUnreadable setting
                  , E.runLimitTokens = E.settingTokens setting
                  , E.runTokens = 0
                  , E.runModel = E.settingModel setting
                  , E.runEffort = E.settingEffort setting
                  , E.runMessage = "Started."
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
                  }
            engineeringMove unit InProgress
            pure (Right (DB.entityKey run))

lockProjectRow :: O.MonadOrville m => ProjectId -> m ()
lockProjectRow project =
  void . O.findFirstEntityBy DB.projectTable $
    O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) project)
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

{- | Stop: an active run stops at its next step (an invocation is cancelled
at once); a run waiting for a person stops now. Either way nothing of it is
accepted and its Work Unit returns to Ready.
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
        Attention -> do
          O.updateEntity DB.runTable key run {E.runStage = Stopped, E.runStageSince = now, E.runMessage = "Stopped by you. Nothing from this run was accepted.", E.runFinishedAt = Just now}
          engineeringMove (E.runUnitId run) Ready
        stage | stageActive stage -> O.updateEntity DB.runTable key run {E.runStopRequested = True}
        _ -> pure ()

-- | Pause: the run moves to Needs attention at its next step (an invocation is cancelled at once).
requestPause :: O.MonadOrville m => RunId -> m ()
requestPause key =
  O.withTransaction $ do
    found <- lockRun key
    for_ found $ \r ->
      when (stageActive (E.runStage (DB.entity r)) && E.runStage (DB.entity r) /= Accepting) $
        O.updateEntity DB.runTable key (DB.entity r) {E.runPauseRequested = True}

{- | Resume a run waiting for a person, with their answer: from where it
stopped, with a fresh allowance of attempts, unreadable answers and tokens
(the person decided it should go on), only while nothing else executes in
the installation, its binding holds and its basis is still the development
branch's commit. A Contract revision waiting for approval is set aside: the
Planner revises again, told the person's answer.
-}
resumeRun :: O.MonadOrville m => FilePath -> WorkspaceId -> RunId -> T.Text -> UsageConsent -> m (Either T.Text ())
resumeRun stateDirectory workspace key answer consent =
  resumeWithEffect stateDirectory workspace key consent (const (pure ())) $ \run ->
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

{- | The person approves the Contract revision the run waits on (one that
changes what was agreed, R2-B5), exactly as their page showed it: that run's
revision of that number, still the one waiting (a stale page is refused). It
binds, recorded with who approved it, and the Implementer starts on it.
Otherwise as 'resumeRun'.
-}
approveRevision :: O.MonadOrville m => FilePath -> WorkspaceId -> HumanId -> RunId -> Int32 -> UsageConsent -> m (Either T.Text ())
approveRevision stateDirectory workspace human key shown consent =
  resumeWithEffect stateDirectory workspace key consent record approve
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
transaction. A run some of whose usage is unknown resumes only with the
person's explicit authorization.
-}
resumeWithEffect :: O.MonadOrville m => FilePath -> WorkspaceId -> RunId -> UsageConsent -> (E.Run -> m ()) -> (E.Run -> Either T.Text E.Run) -> m (Either T.Text ())
resumeWithEffect stateDirectory workspace key consent effect resume = do
  before <- O.findEntity DB.runTable key
  for_ before (askAboutFolderAgain stateDirectory . E.runProjectId . DB.entity)
  O.withTransaction $ do
    lockFolders
    found <- lockRun key
    case found of
      Just r
        | E.runStage (DB.entity r) == Attention -> do
            let
              run = DB.entity r
            lockProjectRow (E.runProjectId run)
            elsewhere <- activeRunExistsBesides key
            problem <- runBindingProblem run
            admitted <- admit stateDirectory (E.runProjectId run)
            case (problem, admitted, resume run) of
              _ | elsewhere -> pure (Left elsewhereBusy)
              _
                | E.runUsageUnknown run && consent /= AuthorizeDespiteUnknown ->
                    pure (Left "Some of this run's usage is unknown: an invocation ended without the provider reporting all it used, so what remains of the allowance cannot be established. To continue anyway, tick \"Authorize a new allowance although some usage is unknown\".")
              (Just reason, _, _) -> pure (Left reason)
              (_, Left reason, _) -> pure (Left reason)
              (_, _, Left reason) -> pure (Left reason)
              (Nothing, Right a, Right resumed)
                | admittedHead a /= E.runBasis run && E.runResumeStage run /= Just Accepting ->
                    pure (Left "The project's development branch moved since this run started. Stop it and start the Work Unit again.")
                | otherwise -> do
                    setting <- effectiveSetting workspace
                    now <- liftIO Time.getCurrentTime
                    effect run
                    O.updateEntity DB.runTable key $
                      resumed
                        { E.runStageSince = now
                        , E.runResumeStage = Nothing
                        , E.runAttempts = 0
                        , E.runUnreadable = 0
                        , E.runLimitTokens = E.runTokens run + E.settingTokens setting
                        , -- Authorized by the person: the gate opens; the invocations' unknown usage stays recorded as unknown.
                          E.runUsageUnknown = False
                        }
                    engineeringMove (E.runUnitId run) InProgress
                    pure (Right ())
      _ -> pure (Left "This run is not waiting for you.")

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

-- | The unit's last technically accepted run.
lastAccepted :: O.MonadOrville m => WorkUnitId -> m (Maybe (DB.Entity E.Run))
lastAccepted unit =
  O.findFirstEntityBy DB.runTable $
    O.where_ (O.andExpr (O.fieldEquals DB.runUnitField unit) (O.fieldEquals DB.runStageField Accepted))
      <> O.orderBy (O.orderByField DB.runStageSinceField O.descendingOrder)

-- | Whether the decision is about the unit's current result; why not, otherwise.
decidedCurrent :: O.MonadOrville m => WorkUnitId -> Decided -> m (Maybe T.Text)
decidedCurrent unit (Decided run result) = do
  latest <- lastAccepted unit
  pure $ case latest of
    Just r
      | DB.entityKey r == run && E.runAccepted (DB.entity r) == Just result -> Nothing
    _ -> Just "This decision was about a result that is no longer the one waiting for you (the page was out of date). Look at the work again."

{- | The person accepts the technically accepted result they were shown: the
Work Unit is Done. Refused when the unit or its result changed since.
-}
acceptWork :: O.MonadOrville m => WorkUnitId -> Decided -> m (Either T.Text ())
acceptWork unit decided =
  O.withTransaction $ do
    found <- lockedUnit unit
    case fmap (WorkUnit.workUnitColumn . DB.entity) found of
      Just InReview -> do
        stale <- decidedCurrent unit decided
        case stale of
          Just reason -> pure (Left reason)
          Nothing -> Right () <$ engineeringMove unit Done
      _ -> pure (Left "Only work in In review can be accepted.")

{- | The person corrects the accepted result they were shown: the correction
is added to the Work Unit and it goes back to Ready, to be engineered again on
top of what was accepted (the accepted result and its evidence stay). Work
that depends on it, directly or not, and was accepted on top of it goes back
to Ready too, with a note (R2-B8); a run of such work that is still going
ends at its next step, as its prerequisite changed.
-}
correctWork :: O.MonadOrville m => WorkUnitId -> Decided -> T.Text -> m (Either T.Text ())
correctWork unit decided correction
  | T.null (T.strip correction) = pure (Left "Say what must change.")
  | otherwise =
      O.withTransaction $ do
        found <- lockedUnit unit
        case found of
          Just u
            | WorkUnit.workUnitColumn (DB.entity u) `L.elem` [InReview, Done] -> do
                stale <- decidedCurrent unit decided
                case stale of
                  Just reason -> pure (Left reason)
                  Nothing -> do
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
                    dependents <- dependentsOf (WorkUnit.workUnitProjectId current) unit
                    for_ dependents $ \d ->
                      when (WorkUnit.workUnitColumn (DB.entity d) `L.elem` [InReview, Done]) $ do
                        O.updateEntity DB.workUnitTable (DB.entityKey d) $
                          (DB.entity d)
                            { WorkUnit.workUnitDescription =
                                WorkUnit.workUnitDescription (DB.entity d)
                                  <> "\n\nReopened ("
                                  <> day
                                  <> "): it was accepted on top of \""
                                  <> WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle current)
                                  <> "\", which was corrected. Engineer it again once that is accepted."
                            }
                        engineeringMove (DB.entityKey d) Ready
                    pure (Right ())
          _ -> pure (Left "Only accepted work can be corrected.")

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
