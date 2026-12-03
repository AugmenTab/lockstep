{- | The engine worker (contract C-P4.15 W1; C-P4.R1 R-W1, R-W2): one thread
that keeps coding transactions moving. Each pass first hands over the next
unit of each owner-approved plan whose prerequisites are satisfied (C-P6.5;
'Lockstep.Application.Dispatch'), then starts a transaction
for every handed-over bug that has none, in hand-over order (an Engineer whose
one writer is busy is tried again next pass), then advances every running or
halted transaction once, in the order they were started; a halted one only
moves when a person has answered its request. One pass at a time, one step
per transaction per pass: there is never a second writer.

An error in a pass is logged and the next pass runs; an asynchronous
exception (the worker being stopped or the service shutting down) is never
swallowed. However the thread ends, it signals that it is done. A stop is
seen between transactions; a bounded stop that runs out of time stops the
thread, which kills a role it was running with its process group (or cancels
it through the helper): that run stays unfinished, so after a restart it is
uncertain and never run again by itself.
-}
module Lockstep.Application.EngineWorker
  ( EngineWorker
  , startEngineWorker
  , startEngineWorkerWith
  , stopEngineWorker
  , stopEngineWorkerWithin
  , requestEngineStop
  , engineOnce
  , engineOnceWith
  , engineOnceAttested
  , boundaryFromEnvironment
  , PassFailure (..)
  ) where

import Control.Concurrent (ThreadId, forkFinally, killThread, threadDelay)
import Control.Concurrent.MVar (MVar, newEmptyMVar, readMVar, tryPutMVar, tryReadMVar)
import Control.Exception (SomeAsyncException, SomeException, displayException, fromException, throwIO, try)
import Control.Monad (unless)
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.List qualified as L
import Data.Maybe (catMaybes, isJust, listToMaybe)
import Data.Text qualified as T
import Flipstone.Prelude
import System.Environment (lookupEnv)
import System.Timeout (timeout)
import Text.Show (Show)

import Lockstep.Effects.HostBoundary (attest, attestThroughRunner)
import Lockstep.Kernel.HostBoundary (Attestation (..), BoundaryDecision (..), BoundaryMode (..), boundaryDecision)

import Lockstep.Application.Cancellation (settleCancellations)
import Lockstep.Application.Clarification (ClarificationOutcome (..), ClarificationReport (..), answerClarificationsUntil, clarificationOutcomeCode)
import Lockstep.Application.Database (DatabaseRuntime, NotReadyReason, reasonDiagnosis)
import Lockstep.Application.Dispatch (DispatchReport (..), dispatchOnce)
import Lockstep.Application.Engine (Engine, StepReport (..), activeTransactionIds, advanceTransaction, pendingWorkOrders, startTransactionFor)
import Lockstep.Application.Plans (DraftOutcome (..), draftOutcomeCode, draftPlansUntil)
import Lockstep.Application.Plans qualified as Plans
import Lockstep.Application.Projects (ProjectFolders, projectFoldersFromEnvironment)
import Lockstep.Kernel.Identity (TransactionId (..), WorkOrderId (..), identityText)

data EngineWorker
  = EngineWorker
  { workerStop :: MVar ()
  , workerDone :: MVar ()
  , workerThread :: ThreadId
  }

-- | Why a step of a pass did not happen.
data PassFailure
  = -- | The engine refused the step, with its code.
    PassRefused T.Text
  | -- | The database could not be used, or holds data that does not read.
    PassDatabase NotReadyReason
  deriving (Eq, Show)

{- | One pass: the pending bugs started, then each active transaction
advanced once; what each advance did. A list that could not be read is
reported under its name, never taken as empty.
-}
engineOnce :: DatabaseRuntime -> Engine -> IO [(T.Text, Either PassFailure T.Text)]
engineOnce runtime engine =
  enginePass runtime engine projectFoldersFromEnvironment (pure False)

-- | 'engineOnce' with the projects folders the dispatcher checks a hand-over against (C-P6.5).
engineOnceWith :: DatabaseRuntime -> Engine -> ProjectFolders -> IO [(T.Text, Either PassFailure T.Text)]
engineOnceWith runtime engine folders =
  enginePass runtime engine (pure folders) (pure False)

{- | A pass that ends early, between transactions, once the check says so.
C-P6.5 S5: it first hands over the next unit of each approved plan, so the
transactions it then starts include them.
-}
enginePass :: DatabaseRuntime -> Engine -> IO ProjectFolders -> IO Bool -> IO [(T.Text, Either PassFailure T.Text)]
enginePass runtime engine foldersOf stopping =
  enginePassAttested runtime engine foldersOf stopping boundaryFromEnvironment

{- | Update 3 §5.3: 'engineOnceWith' with the host-boundary check made first
and before each step of a fix ('Lockstep.Kernel.HostBoundary').
-}
engineOnceAttested :: DatabaseRuntime -> Engine -> ProjectFolders -> IO BoundaryDecision -> IO [(T.Text, Either PassFailure T.Text)]
engineOnceAttested runtime engine folders =
  enginePassAttested runtime engine (pure folders) (pure False)

{- | Update 3 §5.3: the boundary as configured. Unattended capsule execution is
configured by @LOCKSTEP_UNATTENDED_HELPER_STATE@ (the helper state the
attestation reads); then the boundary is required and
@LOCKSTEP_HOST_BOUNDARY_ATTEST@ names the attestation script (absolute). A
required boundary that cannot be checked holds the work (fail closed). Not
configured: attended use, nothing is held.

Update 8C (review R1): in the service container (@scripts/service@ sets this
for a version 2 capsule configuration) @LOCKSTEP_HOST_BOUNDARY_TRANSPORT=runner@
makes @LOCKSTEP_UNATTENDED_HELPER_STATE@ the runner channel's directory and
asks the host helper ('attestThroughRunner'), bound to
@LOCKSTEP_HOST_BOUNDARY_CONFIG@ (@sha256:HEX@ of the owner's capsule
configuration). Any other transport, or none of that digest, is unverified.
The same decision, every time: nothing is cached between checks.
-}
boundaryFromEnvironment :: IO BoundaryDecision
boundaryFromEnvironment = do
  hstate <- lookupEnv "LOCKSTEP_UNATTENDED_HELPER_STATE"
  case hstate of
    Nothing -> pure (boundaryDecision BoundaryNotRequired AttestationUnverified)
    Just "" -> pure (boundaryDecision BoundaryNotRequired AttestationUnverified)
    Just dir -> do
      transport <- lookupEnv "LOCKSTEP_HOST_BOUNDARY_TRANSPORT"
      attestation <-
        case transport of
          Just "runner" -> lookupEnv "LOCKSTEP_HOST_BOUNDARY_CONFIG" >>= maybe (pure AttestationUnverified) (attestThroughRunner dir . T.pack)
          Just "" -> scriptAttestation dir
          Nothing -> scriptAttestation dir
          Just _ -> pure AttestationUnverified
      pure (boundaryDecision BoundaryRequired attestation)
 where
  scriptAttestation dir = do
    script <- lookupEnv "LOCKSTEP_HOST_BOUNDARY_ATTEST"
    case script of
      Just s@('/' : _) -> either (\(_ :: SomeException) -> AttestationUnverified) id <$> try (attest s "/" dir)
      _ -> pure AttestationUnverified

{- | A held pass: no hand-over, no start, no step, no clarification or draft;
only the cancels whose fixes already stopped are settled (database only).
-}
heldPass :: DatabaseRuntime -> T.Text -> IO [(T.Text, Either PassFailure T.Text)]
heldPass runtime code = do
  canceled <- settleCancellations runtime
  pure $
    (T.pack "host boundary", Left (PassRefused code))
      : case canceled of
        Left reason -> [(T.pack "cancellations", Left (PassDatabase reason))]
        Right settled -> [(T.pack "cancel " <> task, either (Left . PassRefused) Right outcome) | (task, outcome) <- settled]

enginePassAttested :: DatabaseRuntime -> Engine -> IO ProjectFolders -> IO Bool -> IO BoundaryDecision -> IO [(T.Text, Either PassFailure T.Text)]
enginePassAttested runtime engine foldersOf stopping boundary = do
  first <- boundary
  case first of
    HoldAtSafeBoundary code -> heldPass runtime code
    Proceed -> enginePassChecked runtime engine foldersOf stopping boundary

enginePassChecked :: DatabaseRuntime -> Engine -> IO ProjectFolders -> IO Bool -> IO BoundaryDecision -> IO [(T.Text, Either PassFailure T.Text)]
enginePassChecked runtime engine foldersOf stopping boundary = do
  folders <- foldersOf
  dispatched <- dispatchOnce runtime folders
  let
    handedOver =
      case dispatched of
        Left reason -> [(T.pack "plan dispatch", Left (PassDatabase reason))]
        Right reports -> [(T.pack "dispatch " <> reportUnit r, either (Left . PassRefused) Right (reportResult r)) | r <- reports]
  pending <- pendingWorkOrders runtime
  started <-
    (handedOver <>) <$> case pending of
      Left reason -> pure [(T.pack "pending work orders", Left (PassDatabase reason))]
      Right workOrders -> catMaybes <$> traverse start workOrders
  active <- activeTransactionIds runtime
  stepped <-
    case active of
      Left reason -> pure (started <> [(T.pack "active transactions", Left (PassDatabase reason))])
      Right ids -> (started <>) <$> each ids
  -- Update 2 R6.3: then the cancels whose fixes have stopped are settled; nothing is reported when there are none.
  canceled <- settleCancellations runtime
  let
    advanced =
      stepped
        <> case canceled of
          Left reason -> [(T.pack "cancellations", Left (PassDatabase reason))]
          Right settled -> [(T.pack "cancel " <> task, either (Left . PassRefused) Right outcome) | (task, outcome) <- settled]
  -- C-P6.3 I4, I8: then the questions people asked, each answered once; nothing is reported when there are none.
  stop <- stopping
  -- Update 3 §5.3: no role (clarification, draft) starts while the boundary is not shown.
  again <- if stop then pure Proceed else boundary
  case (stop, again) of
    (True, _) -> pure advanced
    (False, HoldAtSafeBoundary code) -> pure (advanced <> [(T.pack "host boundary", Left (PassRefused code)) | (T.pack "host boundary", Left (PassRefused code)) `L.notElem` advanced])
    (False, Proceed) -> do
      -- R-U3-5: re-attested before each clarification and each draft too (each is a role invocation).
      let
        stoppingOrHeld = (||) <$> stopping <*> ((/= Proceed) <$> boundary)
      clarified <- answerClarificationsUntil runtime engine stoppingOrHeld
      -- C-P6.4 M10: then the plans people asked the Planner to draft, each once; nothing is reported when there are none.
      drafted <- draftPlansUntil runtime engine stoppingOrHeld
      pure $
        advanced
          <> case clarified of
            Left reason -> [(T.pack "clarifications", Left (PassDatabase reason))]
            -- A question left at the limit stays so every pass; it is not reported again each time.
            Right reports -> [(T.pack "clarify " <> reportRequest r, clarificationResult (reportOutcome r)) | r <- reports, reportOutcome r /= ClarifiedLimit]
          <> case drafted of
            Left reason -> [(T.pack "plan drafts", Left (PassDatabase reason))]
            Right reports -> [(T.pack "draft " <> Plans.reportDraft r, draftResult (Plans.reportOutcome r)) | r <- reports]
 where
  -- A draft that ended without a proposal, other than for lack of a helper, is a refusal the worker logs.
  draftResult outcome =
    case outcome of
      DraftProposed _ -> Right (draftOutcomeCode outcome)
      DraftNoHelper -> Right (draftOutcomeCode outcome)
      _ -> Left (PassRefused (draftOutcomeCode outcome))
  -- R-P6.3: a question no answer came for is a refusal the worker logs; an answer, or no helper, is not.
  clarificationResult outcome =
    case outcome of
      ClarifiedFailed _ -> Left (PassRefused (clarificationOutcomeCode outcome))
      ClarifiedUncertain -> Left (PassRefused (clarificationOutcomeCode outcome))
      _ -> Right (clarificationOutcomeCode outcome)
  -- A start that happened is seen as its transaction's advance; one that did not is reported
  -- (a refusal, such as an Engineer whose writer is busy, is tried again next pass).
  start workOrder = do
    started <- startTransactionFor runtime workOrder
    pure $
      case started of
        Left reason -> Just (T.pack "start " <> identityText workOrder, Left (PassDatabase reason))
        Right (Left code) -> Just (T.pack "start " <> identityText workOrder, Left (PassRefused code))
        Right (Right _) -> Nothing
  each ids =
    case ids of
      [] -> pure []
      txId : rest -> do
        stop <- stopping
        if stop
          then pure []
          else do
            -- Update 3 §5.3: re-attested before each step; a lost boundary holds this fix and the rest where they are.
            checked <- boundary
            case checked of
              HoldAtSafeBoundary code -> pure [(T.pack "host boundary", Left (PassRefused code))]
              Proceed -> do
                stepped <- one txId
                (stepped :) <$> each rest
  one txId = do
    stepped <- advanceTransaction runtime engine txId
    pure
      ( identityText txId
      , case stepped of
          Left reason -> Left (PassDatabase reason)
          Right (Left code) -> Left (PassRefused code)
          Right (Right (Stepped input _)) -> Right input
          Right (Right (Idle why _)) -> Right (T.pack "idle " <> why)
      )

-- | Starts the worker: a pass every interval (milliseconds) until stopped.
startEngineWorker :: DatabaseRuntime -> Engine -> Int -> (String -> IO ()) -> IO EngineWorker
startEngineWorker runtime engine =
  startEngineWorkerWith runtime engine projectFoldersFromEnvironment

-- | 'startEngineWorker' with where each pass reads the projects folders from (C-P6.5).
startEngineWorkerWith :: DatabaseRuntime -> Engine -> IO ProjectFolders -> Int -> (String -> IO ()) -> IO EngineWorker
startEngineWorkerWith runtime engine foldersOf interval logLine = do
  stop <- newEmptyMVar
  done <- newEmptyMVar
  -- Update 8C (review P3): the host-boundary disposition the last pass ended with, logged when it changes.
  lastBoundary <- newIORef Nothing
  let
    stopping = isJust <$> tryReadMVar stop
    loop = do
      halt <- stopping
      unless halt $ do
        passed <- try (enginePass runtime engine foldersOf stopping)
        case passed of
          Left (e :: SomeException)
            | Just (_ :: SomeAsyncException) <- fromException e -> throwIO e
            | otherwise -> quietly (logLine ("engine pass failed: " <> displayException e))
          Right results -> do
            -- A database failure is logged with its diagnosis; refusals are the engine's own record.
            traverse_ (\(what, failure) -> quietly (logLine ("engine pass: " <> T.unpack what <> ": " <> T.unpack (reasonDiagnosis failure)))) [(what, r) | (what, Left (PassDatabase r)) <- results]
            -- R-P6.3: a question Lockstep could not answer is logged too (the database keeps its code).
            traverse_ (\(what, code) -> quietly (logLine ("engine pass: " <> T.unpack what <> ": " <> T.unpack code))) [(what, c) | (what, Left (PassRefused c)) <- results, L.any (`T.isPrefixOf` what) [T.pack "clarify ", T.pack "dispatch "]]
            -- A hold at the host boundary (host-boundary-lost CODE), and its end, each logged once.
            let
              held = listToMaybe [c | (what, Left (PassRefused c)) <- results, what == T.pack "host boundary"]
            previous <- readIORef lastBoundary
            unless (held == previous) $ do
              writeIORef lastBoundary held
              quietly (logLine (maybe "engine pass: host boundary: shown again, work proceeds" (\c -> "engine pass: host boundary: held, " <> T.unpack c) held))
        threadDelay (interval * 1000)
        loop
    -- A log that fails is not a reason to stop working; a stop still is.
    quietly action = do
      logged <- try action
      case logged of
        Left (e :: SomeException) | Just (_ :: SomeAsyncException) <- fromException e -> throwIO e
        _ -> pure ()
  thread <- forkFinally loop (\_ -> void (tryPutMVar done ()))
  pure (EngineWorker stop done thread)

-- | Stops the worker after the transaction it is advancing and waits for it.
stopEngineWorker :: EngineWorker -> IO ()
stopEngineWorker worker = do
  _ <- tryPutMVar (workerStop worker) ()
  readMVar (workerDone worker)

{- | Stops the worker, waiting at most this many seconds for the transaction it
is advancing; then stops the thread (see the module note). True when it had
stopped by itself in time.
-}
stopEngineWorkerWithin :: Int -> EngineWorker -> IO Bool
stopEngineWorkerWithin seconds worker = do
  _ <- tryPutMVar (workerStop worker) ()
  finished <- timeout (seconds * 1000000) (readMVar (workerDone worker))
  case finished of
    Just () -> pure True
    Nothing -> do
      -- C-P4.R2 R2-W: the stopped thread's clean-up is bounded too.
      killThread (workerThread worker)
      _ <- timeout 2000000 (readMVar (workerDone worker))
      pure False

{- | C-P4.R2 R2-W: asks the worker to stop after the transaction it is
advancing, without waiting (the service calls it as soon as it starts to shut
down).
-}
requestEngineStop :: EngineWorker -> IO ()
requestEngineStop worker =
  void (tryPutMVar (workerStop worker) ())
