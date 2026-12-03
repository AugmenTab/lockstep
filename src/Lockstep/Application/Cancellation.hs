{- | Update 2 R6.3: a person's cancel of a task whose fix is live (update 1 §5
target semantics). A task with no live fix is canceled at once, as before. A
task whose fix is handed over, running or waiting for a person is not
canceled then: the cancel is recorded, the engine stops the fix at its next
safe point (between stages) as the person's Stop, withdraws its open requests,
and only then is the task canceled ('settleCancellations'). A fix whose
helper's outcome is uncertain is not stopped by the cancel: it waits for the
person's own decision, so the uncertainty is never discarded. A fix that is
accepted is never canceled this way: the person decides Done or Not done first
(@fix-accepted@). Nothing is deleted.
-}
module Lockstep.Application.Cancellation
  ( CancelOutcome (..)
  , CancellationView (..)
  , requestCancel
  , cancellationOf
  , settleCancellations
  ) where

import Data.List qualified as L
import Data.Maybe (catMaybes, isJust)
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Text.Show (Show)

import Lockstep.Application.Database (DatabaseRuntime, NotReadyReason, Readiness (..), checkReadiness, withDatabase)
import Lockstep.Application.Tasks (TaskDecision (CancelTask), TaskView (..), cancelUnstartedIn, decideTask, findTaskIn, fixFactOf)
import Lockstep.Kernel.Cancellation (CancelDisposition (..), CancelFacts (..), FixStart (..), cancelDisposition, settles)
import Lockstep.Kernel.Dispatch (FixFact (..))
import Lockstep.Kernel.Identity (TaskId (..), identityText, parseIdentity)
import Lockstep.Kernel.Transaction (uncertainOutstanding)
import Lockstep.Persistence.Cancellations qualified as Store
import Lockstep.Persistence.Execution qualified as Execution
import Lockstep.Persistence.Tasks qualified as Tasks
import Lockstep.Persistence.Transactions qualified as Transactions

-- | What a person's cancel did.
data CancelOutcome
  = -- | The task is canceled: it had no live fix.
    CancelSettled TaskView
  | -- | Its fix is being stopped at a safe point; the task is canceled once it has stopped.
    CancelStopping TaskView
  deriving (Eq, Show)

-- | Where a cancel of a task stands.
data CancellationView
  = CancellationView
  { cancellationState :: T.Text
  -- ^ @stopping@, @waiting-for-you@, @canceled@ or @not-canceled@.
  , cancellationWords :: T.Text
  }
  deriving (Eq, Show)

whenReady :: DatabaseRuntime -> IO (Either NotReadyReason a) -> IO (Either NotReadyReason a)
whenReady runtime action = do
  readiness <- checkReadiness (Just runtime)
  case readiness of
    NotReady reason -> pure (Left reason)
    Ready _ -> action

-- | What the recording step found.
data Recorded
  = Stopping TaskView
  | CancelNow
  | Refused T.Text

{- | A person's cancel. A replay while the cancel is pending is the same
cancel. The Ticket revision must be the task's (@stale-revision@).
-}
requestCancel :: DatabaseRuntime -> T.Text -> T.Text -> Int -> IO (Either NotReadyReason (Either T.Text CancelOutcome))
requestCancel runtime session rawId expected =
  whenReady runtime $
    case parseIdentity rawId of
      Nothing -> pure (Right (Left (T.pack "unknown-task")))
      Just tid -> do
        recorded <- withDatabase runtime (O.withTransaction (record tid))
        case recorded of
          Left reason -> pure (Left reason)
          Right (Refused code) -> pure (Right (Left code))
          Right (Stopping view) -> pure (Right (Right (CancelStopping view)))
          -- No live fix: canceled now, under the task lock, as before (it refuses a fix that became live meanwhile).
          Right CancelNow -> fmap (fmap CancelSettled) <$> decideTask runtime session rawId expected CancelTask
 where
  record tid = do
    Tasks.lockTasks
    found <- findTaskIn tid
    fix <- fixFactOf tid
    admission <- Execution.findAdmissionByTask tid
    case (found, admission) of
      (Nothing, _) -> pure (Refused (T.pack "unknown-task"))
      (Just (Left code), _) -> pure (Refused code)
      (Just (Right view), Just a)
        | taskTicketRevision view /= expected -> pure (Refused (T.pack "stale-revision"))
        | fix == FixUnderWay -> do
            let
              workOrder = Execution.admissionRowWorkOrder a
            existing <- Store.cancellationFor workOrder
            case existing of
              Just _ -> pure ()
              Nothing -> Store.insertCancellation (Store.CancellationRow workOrder tid (T.take 200 session))
            pure (Stopping view)
        | fix `L.elem` [FixAccepted, FixAcceptanceInvalidated] -> pure (Refused (T.pack "fix-accepted"))
      (Just (Right _), _) -> pure CancelNow

{- | R-U2-8 (Update 3): the records of one cancel, read in the caller's
database transaction, and its disposition by the one rule
('cancelDisposition').
-}
factsOf :: Store.CancellationRow -> O.Orville CancelFacts
factsOf c = do
  let
    workOrder = Store.cancellationWorkOrder c
  settlement <- Store.settlementFor workOrder
  tx <- Transactions.findTransactionByWorkOrder workOrder
  latest <- Execution.findAdmissionByTask (Store.cancellationTask c)
  records <- maybe (pure []) (Transactions.transactionRecords . Transactions.txRowId) tx
  pure
    CancelFacts
      { factSettled = isJust settlement
      , factSuperseded = maybe False ((/= workOrder) . Execution.admissionRowWorkOrder) latest
      , factStart = maybe NotStarted (StartedAs . Transactions.txRowState) tx
      , -- R-U2-1: read from the records, whatever the halt code now says.
        factUncertain = uncertainOutstanding (fmap Transactions.recordRowKind records)
      }

-- | Where the latest cancel of the task stands, if one was made while its fix was live.
cancellationOf :: DatabaseRuntime -> T.Text -> IO (Either NotReadyReason (Maybe CancellationView))
cancellationOf runtime rawId =
  whenReady runtime $
    case parseIdentity rawId of
      Nothing -> pure (Right Nothing)
      Just tid ->
        withDatabase runtime $ do
          latest <- Store.latestCancellationOfTask tid
          case latest of
            Nothing -> pure Nothing
            Just c -> do
              settlement <- Store.settlementFor (Store.cancellationWorkOrder c)
              facts <- factsOf c
              pure (Just (viewOf settlement (cancelDisposition facts)))
 where
  viewOf settled disposition =
    case (settled, disposition) of
      (Just s, _)
        | Store.settlementOutcome s == T.pack "canceled" -> CancellationView (T.pack "canceled") (T.pack "Canceled: " <> Store.settlementReason s <> T.pack ".")
        | otherwise -> CancellationView (T.pack "not-canceled") (T.pack "Not canceled: " <> Store.settlementReason s)
      (Nothing, CancelWaitsForPerson) ->
        CancellationView (T.pack "waiting-for-you") (T.pack "Waiting for you: what a helper did is not known, so Lockstep does not stop the fix by itself. Decide on its request; the task is canceled once the fix has stopped.")
      (Nothing, CancelNeverStarted) ->
        CancellationView (T.pack "stopping") (T.pack "Cancel requested: its fix has not started; Lockstep cancels the task at its next pass and never starts the fix.")
      _ -> CancellationView (T.pack "stopping") (T.pack "Cancel requested: Lockstep stops its fix at the next safe point, then cancels the task.")

{- | Settles every pending cancel by the one rule ('cancelDisposition'): its
fix stopped (the task is canceled), its hand-over never started (R-U2-8: the
task is canceled and the hand-over never starts), it was accepted or Done
first, or a newer fix was handed over (not canceled). A fix still running or
waiting for the person is left for a later pass. Settling again settles
nothing more. What was settled, by task.
-}
settleCancellations :: DatabaseRuntime -> IO (Either NotReadyReason [(T.Text, Either T.Text T.Text)])
settleCancellations runtime =
  whenReady runtime $ do
    pending <- withDatabase runtime $ do
      all' <- Store.allCancellations
      catMaybes <$> traverse (\c -> (\f -> if factSettled f then Nothing else Just (c, cancelDisposition f)) <$> factsOf c) all'
    case pending of
      Left reason -> pure (Left reason)
      Right cs -> fmap catMaybes . sequenceA <$> traverse settle cs
 where
  settle (c, disposition) =
    case (disposition, settles disposition) of
      (CancelAfterStop, _) -> cancelTask c
      (CancelNeverStarted, _) -> neverStarted c
      (_, Just (outcome, reason)) | outcome == T.pack "not-canceled" -> notCanceled c reason
      _ -> pure (Right Nothing)
  task c =
    identityText (Store.cancellationTask c)
  notCanceled c reason = do
    written <- withDatabase runtime (Store.insertSettlement (Store.SettlementRow (Store.cancellationWorkOrder c) (T.pack "not-canceled") reason))
    pure (fmap (const (Just (task c, Left reason))) written)
  {- R-U2-8: under the hand-over's start lock, the rule is read again (a start, a
  newer hand-over or another settlement may have come first); only a hand-over
  that still never started is settled, in the same database transaction as the
  task's cancel. A start waiting on the lock then refuses @cancel-settled@.
  -}
  neverStarted c = do
    let
      workOrder = Store.cancellationWorkOrder c
    outcome <- withDatabase runtime . O.withTransaction $ do
      Transactions.lockWorkOrder workOrder
      again <- cancelDisposition <$> factsOf c
      case again of
        CancelNeverStarted -> do
          canceled <- cancelUnstartedIn (Store.cancellationSession c) (Store.cancellationTask c) workOrder
          case canceled of
            -- R-U3-6: nothing was settled; the next pass reads it again (not reported as a settlement).
            Left _ -> pure Nothing
            Right _ ->
              case settles CancelNeverStarted of
                Just (o, reason) -> Store.insertSettlement (Store.SettlementRow workOrder o reason) >> pure (Just (Right o))
                Nothing -> pure Nothing
        -- Changed meanwhile: the next pass reads it again.
        _ -> pure Nothing
    pure (fmap (fmap (\r -> (task c, r))) outcome)
  cancelTask c = do
    current <- withDatabase runtime (findTaskIn (Store.cancellationTask c))
    case current of
      Left reason -> pure (Left reason)
      Right (Just (Right view))
        | taskState view == T.pack "canceled" -> settled c
        | otherwise -> do
            decided <- decideTask runtime (Store.cancellationSession c) (task c) (taskTicketRevision view) CancelTask
            case decided of
              Left reason -> pure (Left reason)
              Right (Right _) -> settled c
              -- Changed meanwhile (a stale revision, say): tried again on the next pass.
              Right (Left code) -> pure (Right (Just (task c, Left code)))
      Right _ -> pure (Right (Just (task c, Left (T.pack "unknown-task"))))
  settled c = do
    written <- withDatabase runtime (Store.insertSettlement (Store.SettlementRow (Store.cancellationWorkOrder c) (T.pack "canceled") (T.pack "its fix stopped first")))
    pure (fmap (const (Just (task c, Right (T.pack "canceled")))) written)
