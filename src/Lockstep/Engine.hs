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

* Planning: the Planner reads the project at the run's basis in the project's
  development VM and answers a Contract, which binds once the Supervisor
  accepts it (a revision must keep every obligation of the one it replaces).
* Implementing: the Implementer works in the development VM, the protected
  tests in place; the Supervisor collects the workspace itself and commits it
  as the candidate, on top of the basis, unless it changes a protected test
  or a file Lockstep does not commit.
* Verifying: in a verifier newly made from the clean image, holding exactly
  the candidate, the Supervisor runs every check and records its real exit
  status, then fetches the artifact.
* Reviewing: the Reviewer judges the candidate there, independently.
* Accepting: the intent (the candidate) is recorded first; then admission is
  checked again and the development branch is moved from the basis to the
  candidate only if it is still at the basis (compare-and-swap). A crash
  between the two is finished from the branch itself ('acceptingStep').

Anything the Supervisor may not decide (a question, a limit reached, a
provider failure) moves the run to Needs attention, with where to resume.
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
  , acceptWork
  , correctWork
  , activeRunOf
  , runKeyField
  ) where

import Control.Concurrent (ThreadId, forkIO, killThread, threadDelay)
import Control.Concurrent.MVar (MVar, modifyMVar_, readMVar)
import Control.Exception (SomeException, finally, try)
import Control.Monad (forever, unless)
import Crypto.Random (getRandomBytes)
import Data.Aeson qualified as Aeson
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust)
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
import System.FilePath (takeFileName)
import System.IO (FilePath)
import System.Posix.Files (readSymbolicLink)
import Text.Show (show)

import Lockstep.Admission (Admitted (..), admit)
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
  , contractChecks
  , contractSchema
  , contractTests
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
  , protectedGit
  , treeEntries
  , writeSnapshot
  )
import Lockstep.Effects.Process (RunResult (..))
import Lockstep.Effects.Provider (RoleRequest (..))
import Lockstep.Engine.Machinery (Machinery (..), Place (..), RoleEnding (..), RoleResult (..))
import Lockstep.Engine.Prompts
  ( UnitBrief (..)
  , implementerPrompt
  , implementerSystem
  , plannerPrompt
  , plannerSystem
  , reviewerPrompt
  , reviewerSystem
  )
import Lockstep.Kernel.Candidate (Frame (..), ProtectedFile (..), encodeFrames, frameLimits, parseFrames, protectedIntact)
import Lockstep.Kernel.Candidate qualified as Candidate
import Lockstep.Kernel.Engineering
  ( ContractCheck (..)
  , ContractTest (..)
  , Counters (..)
  , Next (..)
  , Policy (..)
  , ReviewVerdict (..)
  , Role (..)
  , Stage (..)
  , Usage (..)
  , afterCandidateRefused
  , afterChecks
  , afterImplementer
  , afterReview
  , afterUnreadable
  , contractRefusal
  , defaultPolicy
  , roleLabel
  , roleTools
  , stageActive
  , stageLabel
  , supersessionRefusal
  , usageTotal
  )
import Lockstep.Kernel.GitBasis (CommitId, TreeEntry (..), TreeMode (..), commitIdFromText, commitIdText, developmentBranch)
import Lockstep.Kernel.Identity (HumanId, ProjectId, RunId, WorkUnitId, WorkspaceId, identityText)
import Lockstep.Kernel.Queue (Column (..))
import Lockstep.Kernel.Runner (RunOutcome (..))
import Lockstep.Projects (lockFolders)
import Lockstep.WorkQueue (engineeringMove, loadQueue, nextEligible)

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
started runs every second. The service runs 'recoverRuns' first. When the
engine is stopped, so is every thread it started: a run is never driven by a
service that has stopped.
-}
runEngine :: Engine -> IO ()
runEngine engine =
  loop `finally` stopAll
 where
  loop =
    forever $ do
      found <- try (db engine (O.findEntitiesBy DB.runTable (O.where_ activeStages)))
      case found of
        Left (e :: SomeException) -> engineLog engine ("engine: " <> T.pack (show e))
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
      threadDelay 1000000
  stopAll = do
    driving <- readMVar (engineDriving engine)
    for_ (Map.elems driving) killThread

activeStages :: Expr.BooleanExpr
activeStages =
  O.fieldIn DB.runStageField (Planning :| [Implementing, Verifying, Reviewing, Accepting])

{- | After the service stopped (crashed, restarted, a new folder request):
every invocation it left running is cancelled in the provider and recorded as
interrupted, and every active run but one accepting its result is moved to
Needs attention, to resume where it was. An accepting run is finished by its
driver from the branch itself.
-}
recoverRuns :: Engine -> IO ()
recoverRuns engine = do
  running <- db engine (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals E.invocationStateField E.InvocationRunning)))
  for_ running $ \i -> do
    abandonInvocation (engineMachinery engine) (E.invocationExchange (DB.entity i))
    now <- Time.getCurrentTime
    db engine $
      O.updateEntity DB.invocationTable (DB.entityKey i) $
        (DB.entity i)
          { E.invocationState = E.InvocationSettled
          , E.invocationOutcome = "interrupted"
          , E.invocationDetail = "Lockstep stopped while this invocation ran; it was cancelled."
          , E.invocationFinishedAt = Just now
          }
  runs <- db engine (O.findEntitiesBy DB.runTable (O.where_ activeStages))
  for_ runs $ \r ->
    unless (E.runStage (DB.entity r) == Accepting) $
      toAttention engine (DB.entityKey r) (E.runStage (DB.entity r)) $
        "Lockstep stopped while this run was in "
          <> stageLabel (E.runStage (DB.entity r))
          <> ". Nothing was accepted. Resume to continue from there."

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
          case () of
            _
              | stage /= Accepting && E.runStopRequested run -> finish engine key Stopped Ready "Stopped by you. Nothing from this run was accepted."
              | stage /= Accepting && E.runPauseRequested run -> toAttention engine key stage "Paused by you. Resume to continue."
              | otherwise -> do
                  result <- try (step engine r)
                  case result of
                    Left (e :: SomeException) -> do
                      engineLog engine ("engine: run " <> identityText key <> ": " <> T.pack (show e))
                      toAttention engine key stage ("Lockstep hit an unexpected problem: " <> T.take 400 (T.pack (show e)))
                    Right () -> pure ()
          driveRun engine key

step :: Engine -> DB.Entity E.Run -> IO ()
step engine r =
  case E.runStage (DB.entity r) of
    Planning -> planningStep engine r
    Implementing -> implementingStep engine r
    Verifying -> verifyingStep engine r
    Reviewing -> transition engine (DB.entityKey r) (\run -> run {E.runStage = Verifying})
    Accepting -> acceptingStep engine r
    _ -> pure ()

-- Planning ---------------------------------------------------------------------------

planningStep :: Engine -> DB.Entity E.Run -> IO ()
planningStep engine r = do
  let
    key = DB.entityKey r
    run = DB.entity r
    project = E.runProjectId run
  prepared <- prepareDevelopment engine run Nothing
  case prepared of
    Left reason -> toAttention engine key Planning reason
    Right () -> do
      brief <- unitBrief engine run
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
          (plannerPrompt brief (fmap (E.contractBody . DB.entity) previous) (E.runFeedback run))
          1800
          contractSchema
      for_ heard $ \contract -> do
        let
          checks = contractChecks contract
          tests = contractTests contract
          refusal =
            case contractRefusal checks tests of
              Just reason -> Just reason
              Nothing ->
                previous >>= \old ->
                  supersessionRefusal
                    (contractChecks (E.contractBody (DB.entity old)), contractTests (E.contractBody (DB.entity old)))
                    (checks, tests)
        case refusal of
          Just reason -> unreadable engine key Planner ("The Supervisor refused the Contract: " <> reason)
          Nothing -> do
            now <- Time.getCurrentTime
            db engine . O.withTransaction $ do
              void . O.insertEntity DB.contractTable $
                E.ContractRevision
                  { E.contractRunId = key
                  , E.contractRevision = maybe 1 ((+ 1) . E.contractRevision . DB.entity) previous
                  , E.contractBody = contract
                  , E.contractReason = if isJust previous then E.runFeedback run else "The first Contract."
                  }
              withRun key $ \current ->
                current
                  { E.runStage = Implementing
                  , E.runStageSince = now
                  , E.runAttempts = 0
                  , E.runFeedback = ""
                  , E.runMessage = contractSummary contract
                  }

-- Implementing -----------------------------------------------------------------------

implementingStep :: Engine -> DB.Entity E.Run -> IO ()
implementingStep engine r = do
  let
    key = DB.entityKey r
    run = DB.entity r
    project = E.runProjectId run
  found <- latestContract engine key
  case found of
    Nothing -> transition engine key (\current -> current {E.runStage = Planning})
    Just c -> do
      let
        contract = E.contractBody (DB.entity c)
        attempt = fromIntegral (E.runAttempts run) + 1
        tests = [(testPath t, TE.encodeUtf8 (testContent t)) | t <- contractTests contract]
      -- A first attempt of a Contract starts from the basis with the protected tests in place.
      prepared <- prepareDevelopment engine run (if E.runAttempts run == 0 then Just tests else Nothing)
      case prepared of
        Left reason -> toAttention engine key Implementing reason
        Right () -> do
          brief <- unitBrief engine run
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
                  Left reason -> decide engine key Implementing (afterCandidateRefused policy after reason) summary
              _ -> decide engine key Implementing (next, after) summary

{- | The candidate: the development workspace as the guest collects it, checked
(protected tests intact, only files Lockstep commits, within limits) and
committed on top of the basis. Nothing the VM says is trusted beyond the
bytes it sends.
-}
makeCandidate :: Engine -> E.Run -> Contract -> Int -> IO (Either T.Text CommitId)
makeCandidate engine run contract attempt = do
  collected <- collectFrom (engineMachinery engine) (DevelopmentOf (E.runProjectId run))
  repository <- repositoryPathOf engine (E.runProjectId run)
  title <- unitTitle engine (E.runUnitId run)
  case (collected >>= parseFrames frameLimits, repository) of
    (Left reason, _) -> pure (Left ("the workspace could not be collected (" <> reason <> ")"))
    (_, Nothing) -> pure (Left "the project's repository is missing")
    (Right frames, Just path) -> do
      let
        protected = [ProtectedFile (testPath t) (TE.encodeUtf8 (testContent t)) | t <- contractTests contract]
        broken = protectedIntact protected frames
      if not (L.null broken)
        then pure (Left ("it changed or removed protected tests: " <> T.intercalate ", " broken))
        else do
          listed <- treeEntries path (commitIdText (E.runBasis run))
          case listed of
            Left code -> pure (Left ("Git could not read the basis (" <> code <> ")"))
            Right (entries, _) ->
              case Candidate.classify 2000 (32 * 1048576) entries [(f, blobId (frameBytes f)) | f <- frames] of
                Left code -> pure (Left (candidateRefusal code))
                Right [] -> pure (Left "it changes nothing")
                Right changes -> do
                  now <- Time.getCurrentTime
                  committed <-
                    commitChanges
                      path
                      (commitIdText (E.runBasis run))
                      changes
                      CommitMeta
                        { metaMessage = title <> "\n\nCandidate of Lockstep attempt " <> T.pack (show attempt) <> ".\n"
                        , metaEpoch = floor (utcTimeToPOSIXSeconds now)
                        }
                  pure $ case committed >>= maybe (Left "commit-invalid") Right . commitIdFromText of
                    Left code -> Left ("Git could not commit it (" <> code <> ")")
                    Right commit -> Right commit

candidateRefusal :: T.Text -> T.Text
candidateRefusal code
  | code == "special-file" = "it adds or changes a symbolic link, which Lockstep does not commit"
  | code == "changes-too-many" = "it changes more than 2000 files"
  | code == "changes-too-large" = "its changes are larger than 32 MiB"
  | otherwise = "it was refused (" <> code <> ")"

-- Verifying and reviewing ---------------------------------------------------------------

{- | In a verifier made fresh for this candidate: restore exactly the
candidate, run every check, fetch the artifact, list what the checks
generated; then the review, in the same verifier. The verifier is stopped
(its disk discarded) afterwards, whatever happened.
-}
verifyingStep :: Engine -> DB.Entity E.Run -> IO ()
verifyingStep engine r = do
  let
    key = DB.entityKey r
    run = DB.entity r
    machinery = engineMachinery engine
  found <- latestContract engine key
  case (found, E.runCandidate run) of
    (Just c, Just candidate) -> do
      held <- acquireVerifier machinery
      case held of
        Left reason -> toAttention engine key Verifying reason
        Right () -> verifyHeld engine r (E.contractBody (DB.entity c)) candidate `finally` releaseVerifier machinery
    _ -> transition engine key (\current -> current {E.runStage = Implementing})

verifyHeld :: Engine -> DB.Entity E.Run -> Contract -> CommitId -> IO ()
verifyHeld engine r contract candidate = do
  let
    key = DB.entityKey r
    run = DB.entity r
    machinery = engineMachinery engine
  repository <- repositoryPathOf engine (E.runProjectId run)
  frames <- maybe (pure (Left "the project's repository is missing")) (\path -> commitFrames path candidate []) repository
  restored <- either (pure . Left) (restoreIn machinery Verifier . encodeFrames) frames
  case restored of
    Left reason -> toAttention engine key Verifying ("The verifier could not be prepared: " <> reason)
    Right () -> do
      results <- traverse (runOneCheck engine key run candidate) (contractChecks contract)
      let
        failed = [summary | (False, summary) <- results]
      artifact <-
        case (failed, contractArtifact contract) of
          ([], Just path) -> fetchArtifact engine key path
          _ -> pure (Right Nothing)
      outputs <- ignoredIn machinery Verifier
      let
        failure =
          case (failed, artifact) of
            ([], Right _) -> Nothing
            ([], Left reason) -> Just reason
            _ -> Just (T.intercalate "\n\n" failed)
        (next, after) = afterChecks (E.runPolicy run) (E.runCounters run) failure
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
          reviewWhileHeld engine key contract candidate (T.unlines [snd x | x <- results]) (T.unlines outputs)
        _ -> decide engine key Implementing (next, after) "Independent verification failed."

{- | One check, recorded with the exit status SSH reported for it: whether
it passed, and a summary for the Implementer and the Reviewer.
-}
runOneCheck :: Engine -> RunId -> E.Run -> CommitId -> ContractCheck -> IO (Bool, T.Text)
runOneCheck engine key run candidate check = do
  result <- checkIn (engineMachinery engine) (checkCommand check) 1200
  let
    (outcome, exitStatus, out, err, millis) =
      case result of
        Left reason -> ("error", Nothing, "", reason, 0)
        Right res ->
          case resultOutcome res of
            Exited 0 -> ("passed", Just 0, decoded (resultStdout res), decoded (resultStderr res), resultMillis res)
            Exited n | n == 124 || n == 137 -> ("timed-out", Just n, decoded (resultStdout res), decoded (resultStderr res), resultMillis res)
            Exited n -> ("failed", Just n, decoded (resultStdout res), decoded (resultStderr res), resultMillis res)
            other -> ("error", Nothing, decoded (resultStdout res), T.pack (show other), resultMillis res)
    passed = outcome == ("passed" :: T.Text)
  db engine . void . O.insertEntity DB.checkResultTable $
    E.CheckResult
      { E.checkRunId = key
      , E.checkAttempt = E.runAttempts run
      , E.checkCandidate = candidate
      , E.checkName = checkName check
      , E.checkCommand = checkCommand check
      , E.checkOutcome = outcome
      , E.checkExit = fmap fromIntegral exitStatus
      , E.checkStdout = T.takeEnd 65536 out
      , E.checkStderr = T.takeEnd 65536 err
      , E.checkMillis = fromIntegral millis
      }
  pure
    ( passed
    , T.unlines
        [ "Check " <> checkName check <> " (" <> checkCommand check <> "): " <> outcome <> maybe "" (\n -> ", exit status " <> T.pack (show n)) exitStatus
        , if passed then "" else "Output (last part):\n" <> T.takeEnd 3000 out <> "\n" <> T.takeEnd 3000 err
        ]
    )
 where
  decoded = TE.decodeUtf8With lenientDecode

{- | The Contract's artifact, fetched from the verifier and kept under the
state directory, by run: its file name, or why there is none.
-}
fetchArtifact :: Engine -> RunId -> T.Text -> IO (Either T.Text (Maybe T.Text))
fetchArtifact engine key path = do
  fetched <- fetchFrom (engineMachinery engine) path
  case fetched of
    Left reason -> pure (Left ("The Contract's artifact " <> path <> " was not built: " <> reason))
    Right bytes -> do
      let
        name = T.pack (takeFileName (T.unpack path))
        directory = artifactDirectory engine key
      if T.null name || name == "." || name == ".."
        then pure (Left ("The Contract's artifact path " <> path <> " names no file."))
        else do
          createDirectoryIfMissing True directory
          BS.writeFile (directory <> "/" <> T.unpack name) bytes
          pure (Right (Just name))

artifactDirectory :: Engine -> RunId -> FilePath
artifactDirectory engine key =
  engineState engine <> "/artifacts/" <> T.unpack (identityText key)

{- | The Reviewer, in the verifier that holds the candidate, until the run
leaves review (an unreadable answer asks it again, while the policy allows).
-}
reviewWhileHeld :: Engine -> RunId -> Contract -> CommitId -> T.Text -> T.Text -> IO ()
reviewWhileHeld engine key contract candidate checks outputs = do
  found <- db engine (O.findEntity DB.runTable key)
  for_ found $ \r -> do
    let
      run = DB.entity r
    when (E.runStage run == Reviewing && not (E.runStopRequested run) && not (E.runPauseRequested run)) $ do
      repository <- repositoryPathOf engine (E.runProjectId run)
      diff <- maybe (pure "") (\path -> changeDiff path (E.runBasis run) candidate) repository
      brief <- unitBrief engine run
      revision <- fmap (E.contractRevision . DB.entity) <$> latestContract engine key
      heard <-
        askRole
          engine
          r
          Reviewer
          Verifier
          revision
          (jsonSchema reviewerSchema)
          reviewerSystem
          (reviewerPrompt brief contract diff checks outputs)
          1800
          reviewerSchema
      case heard of
        Nothing -> reviewWhileHeld engine key contract candidate checks outputs
        Just answer -> do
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

-- | The change from the basis to the candidate, as Git shows it (at most 200 KB).
changeDiff :: FilePath -> CommitId -> CommitId -> IO T.Text
changeDiff path basis candidate = do
  shown <- protectedGit path ["diff", "--no-color", "--no-ext-diff", "--find-renames", T.unpack (commitIdText basis), T.unpack (commitIdText candidate), "--"]
  pure $ case shown of
    Left code -> "(the diff could not be shown: " <> code <> ")"
    Right bytes
      | BS.length bytes > 200000 -> TE.decodeUtf8With lenientDecode (BS.take 200000 bytes) <> "\n(the diff is longer; it was cut here)"
      | otherwise -> TE.decodeUtf8With lenientDecode bytes

-- Accepting ----------------------------------------------------------------------------

{- | The candidate is the recorded intent. If the branch already holds it, a
previous service moved it and stopped before recording that: the acceptance
is recorded now. Otherwise the repository is admitted again (the write
boundary) and the branch is moved from the basis to the candidate only if it
is still at the basis.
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
      if current == Right (Just (commitIdText candidate))
        then recordAcceptance engine key candidate
        else do
          admitted <- admitPatiently engine (E.runProjectId run) (30 :: Int)
          case admitted of
            Left reason -> toAttention engine key Accepting ("The work was not accepted: " <> reason)
            Right a
              | admittedHead a /= E.runBasis run ->
                  finish engine key Failed Ready "The project's development branch moved while this run worked, so its result no longer fits and was not accepted. Start the Work Unit again."
              | otherwise -> do
                  moved <- advance path (E.runBasis run) candidate
                  case moved of
                    Right () -> recordAcceptance engine key candidate
                    Left code
                      | code == "branch-moved" ->
                          finish engine key Failed Ready "The project's development branch moved while this run worked, so its result was not accepted. Start the Work Unit again."
                      | otherwise -> toAttention engine key Accepting ("Git could not move the development branch (" <> code <> ").")
    _ -> toAttention engine key Accepting "The run has no candidate to accept."
 where
  advance path basis candidate =
    advanceBranch path developmentBranch (commitIdText basis) (commitIdText candidate)

{- | Admission at the write boundary, asked again every two seconds for a
while: right after the service starts, the launcher has not yet answered its
new request about the folders, and an acceptance should wait for that answer
rather than ask a person.
-}
admitPatiently :: Engine -> ProjectId -> Int -> IO (Either T.Text Admitted)
admitPatiently engine project tries = do
  admitted <- db engine (admit (engineState engine) project)
  case admitted of
    Left _ | tries > 1 -> threadDelay 2000000 >> admitPatiently engine project (tries - 1)
    _ -> pure admitted

{- | The branch holds the candidate: the run is technically accepted, the
repository's development head is the candidate, and the Work Unit waits in
In review for the person.
-}
recordAcceptance :: Engine -> RunId -> CommitId -> IO ()
recordAcceptance engine key candidate = do
  now <- Time.getCurrentTime
  db engine . O.withTransaction $ do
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
moved on instead (a question, a limit, a provider failure) or the role is to
be asked again.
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
    run = DB.entity r
  exchange <- TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 16 :: IO BS.ByteString)
  invocation <-
    db engine . O.insertAndReturnEntity DB.invocationTable $
      E.Invocation
        { E.invocationRunId = key
        , E.invocationRole = role
        , E.invocationAttempt = E.runAttempts run + (if role == Planner then 0 else 1)
        , E.invocationContract = revision
        , E.invocationExchange = exchange
        , E.invocationModel = E.runModel run
        , E.invocationState = E.InvocationRunning
        , E.invocationOutcome = "running"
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
      fresh <- db engine (O.findEntity DB.runTable key)
      pure $ case fresh of
        Nothing -> True
        Just f -> E.runStopRequested (DB.entity f) || E.runPauseRequested (DB.entity f) || spent usage > fromIntegral (E.runLimitTokens run)
  result <- invoke (engineMachinery engine) place request shouldCancel
  let
    overLimit = spent (roleUsage result) > fromIntegral (E.runLimitTokens run)
    decoded =
      case roleEnding result of
        RoleAnswered value -> Just (FA.decode decoder (Aeson.encode value))
        _ -> Nothing
    (outcome, detail) =
      case (roleEnding result, decoded) of
        (_, _) | overLimit -> ("over-limit", "The run's token allowance was reached.")
        (RoleAnswered _, Just (Right _)) -> ("answered", "")
        (RoleAnswered _, Just (Left problem)) -> ("malformed", "The answer does not have the required shape: " <> T.pack problem)
        (RoleAnswered _, Nothing) -> ("malformed", "The answer does not have the required shape.")
        (RoleMalformed d, _) -> ("malformed", d)
        (RoleCancelled, _) -> ("cancelled", "")
        (RoleTimedOut, _) -> ("timed-out", "The role did not finish within " <> T.pack (show (timeout `div` 60)) <> " minutes.")
        (RoleUncertain d, _) -> ("uncertain", d)
        (RoleFailed d, _) -> ("failed", d)
    usage = roleUsage result
    answerText =
      case roleEnding result of
        RoleAnswered value -> Just (TE.decodeUtf8With lenientDecode (LBS.toStrict (Aeson.encode value)))
        _ -> Nothing
  now <- Time.getCurrentTime
  db engine . O.withTransaction $ do
    O.updateEntity DB.invocationTable (DB.entityKey invocation) $
      (DB.entity invocation)
        { E.invocationState = E.InvocationSettled
        , E.invocationOutcome = outcome
        , E.invocationDetail = T.unlines (detail : "" : "Activity:" : roleActivity result)
        , E.invocationInputTokens = fmap (fromIntegral . usageInput) usage
        , E.invocationOutputTokens = fmap (fromIntegral . usageOutput) usage
        , E.invocationCacheWriteTokens = fmap (fromIntegral . usageCacheWrite) usage
        , E.invocationCacheReadTokens = fmap (fromIntegral . usageCacheRead) usage
        , E.invocationAnswer = answerText
        , E.invocationFinishedAt = Just now
        }
    withRun key $ \current ->
      current {E.runTokens = E.runTokens current + maybe 0 (fromIntegral . usageTotal) usage}
  let
    label = roleLabel role
  case (outcome, decoded) of
    _
      | overLimit ->
          Nothing
            <$ toAttention engine key (E.runStage run) ("The run used its token allowance (" <> T.pack (show (E.runLimitTokens run)) <> " tokens). Resume to give it a new allowance from Settings.")
    (_, Just (Right answer)) | outcome == "answered" -> pure (Just answer)
    _
      | outcome == "malformed" -> Nothing <$ unreadable engine key role detail
      | outcome == "cancelled" -> pure Nothing -- a person's Stop or Pause: the driver honours it next
      | outcome == "timed-out" -> Nothing <$ toAttention engine key (E.runStage run) ("The " <> label <> " " <> detail)
      | outcome == "uncertain" -> Nothing <$ toAttention engine key (E.runStage run) (detail <> " Resume to ask the " <> label <> " again.")
      | otherwise -> Nothing <$ toAttention engine key (E.runStage run) ("The provider could not run the " <> label <> ". " <> detail)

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
replaced by the basis with those files added (a Contract's protected tests).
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
      frames <- maybe (pure (Left "the project's repository is missing")) (\path -> commitFrames path (E.runBasis run) extra) repository
      restored <- either (pure . Left) (restoreIn machinery (DevelopmentOf project) . encodeFrames) frames
      pure (either (\reason -> Left ("The development workspace could not be prepared: " <> reason)) Right restored)

{- | The commit's files as frames (written out by 'writeSnapshot', which never
follows a link), with the given files put in place of or beside them.
-}
commitFrames :: FilePath -> CommitId -> [(T.Text, BS.ByteString)] -> IO (Either T.Text [Frame])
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
        Left code -> pure (Left ("the commit could not be read (" <> code <> ")"))
        Right entries -> do
          frames <- traverse (entryFrame destination) entries
          let
            replaced = Set.fromList (fmap fst extra)
            kept = [f | f <- frames, not (Set.member (framePath f) replaced)]
          pure (Right (kept <> [Frame path ModeFile bytes | (path, bytes) <- extra]))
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

latestContract :: Engine -> RunId -> IO (Maybe (DB.Entity E.ContractRevision))
latestContract engine key =
  db engine $
    O.findFirstEntityBy DB.contractTable $
      O.where_ (O.fieldEquals DB.contractRunField key)
        <> O.orderBy (O.orderByField DB.contractRevisionField O.descendingOrder)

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

unitBrief :: Engine -> E.Run -> IO UnitBrief
unitBrief engine run = do
  project <- db engine (O.findEntity DB.projectTable (E.runProjectId run))
  unit <- db engine (O.findEntity DB.workUnitTable (E.runUnitId run))
  let
    p = fmap DB.entity project
    u = fmap DB.entity unit
    config = fmap Project.projectConfiguration p
  pure
    UnitBrief
      { briefProject = maybe "" (Project.projectNameToText . Project.projectName) p
      , briefProjectDescription = maybe "" Project.projectDescription p
      , briefConstraints = maybe "" configConstraints config
      , briefBuild = maybe "" configBuildCommand config
      , briefTest = maybe "" configTestCommand config
      , briefTitle = maybe "" (WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle) u
      , briefDescription = maybe "" WorkUnit.workUnitDescription u
      , briefAcceptance = maybe "" WorkUnit.workUnitAcceptance u
      }

-- Settings -----------------------------------------------------------------------------

defaultModel :: T.Text
defaultModel =
  "opus"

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

{- | Starts the Engineer on a Work Unit: only the project's first eligible
Ready unit, only while nothing else of the project is in progress or waiting
for a person, and only once the repository is admitted. The run's limits and
provider configuration are fixed now.
-}
startRun :: O.MonadOrville m => FilePath -> HumanId -> WorkspaceId -> ProjectId -> WorkUnitId -> m (Either T.Text RunId)
startRun stateDirectory human workspace project unit =
  O.withTransaction $ do
    lockFolders
    lockProjectRow project
    busy <- activeRunOf project
    queue <- loadQueue project
    case (busy, nextEligible queue) of
      (Just _, _) -> pure (Left "The Engineer is already working on a Work Unit of this project, or waiting for your answer about one. Finish or stop that first.")
      (_, Just eligible)
        | eligible /= unit -> pure (Left "Only the first Ready Work Unit whose prerequisites are met can be started. Move this one to the top of Ready, or finish what it depends on.")
      (_, Nothing) -> pure (Left "This Work Unit cannot be started: it is not Ready, or what it depends on is not finished.")
      _ -> do
        admitted <- admit stateDirectory project
        case admitted of
          Left reason -> pure (Left reason)
          Right a -> do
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
(the person decided it should go on), only while its basis is still the
development branch's commit.
-}
resumeRun :: O.MonadOrville m => FilePath -> WorkspaceId -> RunId -> T.Text -> m (Either T.Text ())
resumeRun stateDirectory workspace key answer =
  O.withTransaction $ do
    lockFolders
    found <- lockRun key
    case found of
      Just r
        | E.runStage (DB.entity r) == Attention -> do
            let
              run = DB.entity r
            admitted <- admit stateDirectory (E.runProjectId run)
            case admitted of
              Left reason -> pure (Left reason)
              Right a
                | admittedHead a /= E.runBasis run && E.runResumeStage run /= Just Accepting ->
                    pure (Left "The project's development branch moved since this run started. Stop it and start the Work Unit again.")
                | otherwise -> do
                    setting <- effectiveSetting workspace
                    now <- liftIO Time.getCurrentTime
                    let
                      said = T.strip answer
                    O.updateEntity DB.runTable key $
                      run
                        { E.runStage = fromMaybe Planning (E.runResumeStage run)
                        , E.runStageSince = now
                        , E.runResumeStage = Nothing
                        , E.runAttempts = 0
                        , E.runUnreadable = 0
                        , E.runLimitTokens = E.runTokens run + E.settingTokens setting
                        , E.runFeedback =
                            T.unlines
                              ( ["Lockstep asked a person: " <> E.runMessage run]
                                  <> ["Their answer: " <> said | not (T.null said)]
                                  <> ["Earlier feedback: " <> E.runFeedback run | not (T.null (E.runFeedback run))]
                              )
                        , E.runMessage = "Resumed by you."
                        }
                    engineeringMove (E.runUnitId run) InProgress
                    pure (Right ())
      _ -> pure (Left "This run is not waiting for you.")

-- | The person accepts technically accepted work: the Work Unit is Done.
acceptWork :: O.MonadOrville m => WorkUnitId -> m (Either T.Text ())
acceptWork unit =
  O.withTransaction $ do
    found <- O.findEntity DB.workUnitTable unit
    case fmap (WorkUnit.workUnitColumn . DB.entity) found of
      Just InReview -> Right () <$ engineeringMove unit Done
      _ -> pure (Left "Only work in In review can be accepted.")

{- | The person corrects accepted work: the correction is added to the Work
Unit and it goes back to Ready, to be engineered again on top of what was
accepted (the accepted result stays in the development branch).
-}
correctWork :: O.MonadOrville m => WorkUnitId -> T.Text -> m (Either T.Text ())
correctWork unit correction
  | T.null (T.strip correction) = pure (Left "Say what must change.")
  | otherwise =
      O.withTransaction $ do
        found <- O.findEntity DB.workUnitTable unit
        case found of
          Just u
            | WorkUnit.workUnitColumn (DB.entity u) `L.elem` [InReview, Done] -> do
                now <- liftIO Time.getCurrentTime
                let
                  current = DB.entity u
                O.updateEntity DB.workUnitTable unit $
                  current
                    { WorkUnit.workUnitDescription =
                        WorkUnit.workUnitDescription current
                          <> "\n\nCorrection ("
                          <> T.pack (Time.formatTime Time.defaultTimeLocale "%Y-%m-%d" now)
                          <> "): the accepted result must change. "
                          <> T.strip correction
                    }
                Right () <$ engineeringMove unit Ready
          _ -> pure (Left "Only accepted work can be corrected.")
