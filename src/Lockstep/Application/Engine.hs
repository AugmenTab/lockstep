{- | The coding transaction engine (contract C-P4.6 E1–E7; @engine-design.md@).
One transaction per admitted bug Work Order. 'advance' does exactly one
stage's work and records it; the Kernel ('stepTransaction') decides what
comes next. A stage's inputs come from the Supervisor's own observations;
an Agent's words are recorded as data and never decide anything.

Role invocations are recorded before they run and finished after. An
invocation found started but not finished (a crash, a restart) is never run
again by itself: it is finished as @uncertain@ and the transaction halts for
a person. Commands and Git steps are deterministic and simply run again.

Every halt opens a durable decision request to a person (C-P4.3).
-}
module Lockstep.Application.Engine
  ( Engine (..)
  , StepReport (..)
  , TransactionView (..)
  , RecordView (..)
  , InvocationView (..)
  , startTransaction
  , startTransactionFor
  , advance
  , advanceTransaction
  , transactionView
  , transactionForWorkOrder
  , decideCompletion
  , activeTransactionIds
  , pendingWorkOrders
  , haltRequest
  , projectStarted
  ) where

import Control.Applicative ((<|>))
import Control.Exception (IOException, onException, try)
import Control.Monad (unless, (>=>))
import Crypto.Hash (SHA256 (SHA256), hashWith)
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.IORef (modifyIORef', newIORef, readIORef, writeIORef)
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import System.Directory (createDirectoryIfMissing, doesDirectoryExist)
import System.IO (FilePath)
import Text.Show (Show, show)

import Lockstep.Application.Command (IdempotencyKey, mkIdempotencyKey)
import Lockstep.Application.Conversation (RequestDetails (..), Sender (..), StoredRequest (..), openRequestAbout, requestByKey, senderChannel, senderEvidence, withdrawOpenIn)
import Lockstep.Application.Database (DatabaseRuntime, LockFailure (..), NotReadyReason (DatabaseCorrupt), Readiness (..), SessionLock (..), checkReadiness, withDatabase, withSessionLock)
import Lockstep.Application.EngineCandidate (baselineJson, candidateJson, findingJson, frozenContract, recordedCandidate, testFiles, unchangedAtBasis)
import Lockstep.Application.EngineRecords
  ( AcceptanceRecord (AcceptanceRecord)
  , BasisRecord (BasisRecord)
  , Completion (Completion)
  , FreezeRecord (FreezeRecord)
  , Halt (Halt)
  , ImplementationRecord (ImplementationRecord)
  , InputRecord (InputRecord)
  , Refusal (Refusal)
  , Reproduction (..)
  , Resume (Resume)
  , ReviewRecord (ReviewRecord)
  , Started (Started)
  , Unfinished (Unfinished)
  , VerificationRun (VerificationRun)
  , VerificationSummary (..)
  , acceptanceSchema
  , argvText
  , basisSchema
  , completionSchema
  , freezeSchema
  , haltSchema
  , implementationRefusedSchema
  , implementationSchema
  , inputSchema
  , record
  , refusalSchema
  , reproductionSchema
  , resumeSchema
  , reviewSchema
  , startedSchema
  , unfinishedSchema
  , verificationSchema
  , verificationSummarySchema
  )
import Lockstep.Application.EngineRecords qualified as Records
import Lockstep.Application.Identity (newIdentity)
import Lockstep.Application.Invalidations (invalidationOf, rejectedIn)
import Lockstep.Application.PhaseSignoffs (recordDoneSignoffsIn)
import Lockstep.Application.Repositories (ownershipHolds)
import Lockstep.Application.Tasks (TaskView (..), basisCandidates, findTaskIn)
import Lockstep.Effects.GitSupervisor (Basis (..), CommitMeta (..), advanceBranch, branchHead, commitBasis, commitChanges, commitTime, createWorkBranch, isAncestor, observeBasis, snapshotChanges, treeEntries, writeSnapshot)
import Lockstep.Effects.Process (RunResult (..))
import Lockstep.Effects.Roles (Adapter (..), Runner (..), RunnerFailure (..), Workspace (..), decodeAnswer, prepareRole, readAnswer, runPrepared)
import Lockstep.Effects.Roles qualified as Roles
import Lockstep.Foundation.Filesystem (linkedOrUnreadable)
import Lockstep.Foundation.Fleece (decodeText)
import Lockstep.Foundation.Json (Json (..), renderJson, string, strings)
import Lockstep.Foundation.RunnerProtocol (RunProfile (..))
import Lockstep.Kernel.Candidate (MutantRun (..), classifyTest, disposeFinding, quoteGrounded)
import Lockstep.Kernel.Dispatch (chooseBasis)
import Lockstep.Kernel.GitBasis (Change (..), TreeEntry (..), TreeMode (..), protectedPathValid, treeModeText, treePathValid, workBranch)
import Lockstep.Kernel.Identity (HumanRequestId (..), InvocationId (..), ProjectId (..), TaskId (..), TransactionId (..), WorkOrderId (..), identityText, parseIdentity)
import Lockstep.Kernel.Inbox (WithdrawalReason (..))
import Lockstep.Kernel.Invalidation (stopOnlyCodes)
import Lockstep.Kernel.Plan (WorkKind)
import Lockstep.Kernel.Profile (PathClass (PathDocs, PathTests))
import Lockstep.Kernel.Roles
  ( Candidate (..)
  , CandidateTest (..)
  , Challenge (..)
  , Check (..)
  , Citation (..)
  , Criterion (..)
  , Discovery (..)
  , FileContent (..)
  , Finding (..)
  , Implementation (..)
  , Review (..)
  , Role (..)
  , RoleAnswer (..)
  , Verdict (..)
  , changedPaths
  , checkAnswer
  , reviewScopeGap
  , roleName
  )
import Lockstep.Kernel.Runner
  ( CommandEnding (..)
  , RoleEnding (..)
  , RoleKind (..)
  , RunOutcome (..)
  , commandEndingText
  , outcomeKind
  , roleEndingFromText
  , roleEndingText
  , roleLimits
  )
import Lockstep.Kernel.Transaction
  ( BaselineClass (..)
  , Counters (..)
  , FixedHalt (..)
  , HaltCode (..)
  , RecordKind (..)
  , Stage (..)
  , Transaction (..)
  , TxInput (..)
  , TxState (..)
  , haltChoices
  , haltCodeText
  , noCodingAgent
  , recordKindText
  , reproduces
  , retryOperation
  , stageName
  , stateColumns
  , stateNameOf
  , stateStage
  , stepTransaction
  , txInputName
  , txStateName
  , uncertainOutstanding
  )
import Lockstep.Kernel.Transition (Principal (..), principalLabel)
import Lockstep.Kernel.WorkPolicy (TestFirst (GreenOnly), WorkPolicy (..), pathClassOf, workPolicy)
import Lockstep.Persistence.Cancellations (SettlementRow (..), pendingCancellation, settlementFor)
import Lockstep.Persistence.Dispatch qualified as Dispatches
import Lockstep.Persistence.Transactions qualified as Store

-- | What the engine runs roles with: the runner, and the adapter for a role's nth invocation.
data Engine
  = Engine
  { engineRunner :: Runner
  , engineAdapter :: Role -> Int -> Maybe Adapter
  }

data StepReport
  = -- | the input the stage produced, and the transaction after it
    Stepped T.Text TransactionView
  | -- | nothing to do (halted, accepted, done, stopped)
    Idle T.Text TransactionView
  deriving (Eq, Show)

data RecordView
  = RecordView
  { recordSequence :: Int
  , recordKind :: T.Text
  , recordPrincipal :: T.Text
  , recordStage :: T.Text
  , recordBody :: T.Text
  }
  deriving (Eq, Show)

data InvocationView
  = InvocationView
  { invocationId :: InvocationId
  , invocationStage :: T.Text
  , invocationWhat :: T.Text
  , invocationRunner :: T.Text
  , invocationAdapter :: T.Text
  , invocationArgv :: T.Text
  , invocationOutcome :: Maybe T.Text
  , invocationExit :: Maybe Int
  }
  deriving (Eq, Show)

data TransactionView
  = TransactionView
  { viewId :: T.Text
  , viewWorkOrder :: T.Text
  , viewTask :: TaskId
  , viewEngineer :: T.Text
  , viewFolder :: T.Text
  , viewState :: T.Text
  , viewStage :: T.Text
  , viewHalt :: Maybe T.Text
  , viewBasis :: Maybe T.Text
  , viewBranch :: Maybe T.Text
  , viewCandidates :: Int
  , viewAttempts :: Int
  , viewRecords :: [RecordView]
  , viewInvocations :: [InvocationView]
  , viewKey :: TransactionId
  -- ^ The typed identity 'viewId' is the text of (the text field is a frozen-test boundary).
  }
  deriving (Eq, Show)

-- Plumbing --------------------------------------------------------------------------

whenReady :: DatabaseRuntime -> IO (Either NotReadyReason a) -> IO (Either NotReadyReason a)
whenReady runtime action = do
  readiness <- checkReadiness (Just runtime)
  case readiness of
    NotReady reason -> pure (Left reason)
    Ready _ -> action

{- | A database step inside a stage: unavailability becomes a refusal code;
stored data that does not read is @database-corrupt@, never "unavailable".
-}
db :: DatabaseRuntime -> O.Orville (Either T.Text a) -> IO (Either T.Text a)
db runtime action = do
  result <- withDatabase runtime action
  pure $
    case result of
      Right answer -> answer
      Left (DatabaseCorrupt _) -> Left (T.pack "database-corrupt")
      Left _ -> Left (T.pack "database-unavailable")

sha256Hex :: BS.ByteString -> T.Text
sha256Hex bytes =
  TE.decodeLatin1 (convertToBase Base16 (hashWith SHA256 bytes))

decodeLenient :: BS.ByteString -> T.Text
decodeLenient =
  TE.decodeUtf8With lenientDecode

-- | The last 2000 characters of a stream, as evidence.
tailOf :: BS.ByteString -> T.Text
tailOf bytes =
  T.takeEnd 2000 (decodeLenient bytes)

{- | The Kernel's transaction of a row. Total: the row's state is typed, and a
stored combination no state has never reads ('Store.TransactionRow').
-}
kernelOf :: Store.TransactionRow -> Transaction
kernelOf row =
  Transaction (Store.txRowState row) (Counters (fromIntegral (Store.txRowCandidates row)) (fromIntegral (Store.txRowAttempts row)))

-- | The stage the row was last at; the column is typed, so an unknown stored stage never reads.
lastStage :: Store.TransactionRow -> Stage
lastStage =
  Store.storedStage

viewOf :: Store.TransactionRow -> [Store.RecordRow] -> [Store.InvocationRow] -> TransactionView
viewOf row records invocations =
  TransactionView
    { viewKey = Store.txRowId row
    , viewId = identityText (Store.txRowId row)
    , viewWorkOrder = identityText (Store.txRowWorkOrder row)
    , viewTask = Store.txRowTask row
    , viewEngineer = Store.txRowEngineer row
    , viewFolder = Store.txRowFolder row
    , viewState = txStateName (Store.txRowState row)
    , viewStage = stageName (Store.storedStage row)
    , viewHalt = snd (stateColumns (Store.txRowState row))
    , viewBasis = Store.txRowBasis row
    , viewBranch = Store.txRowBranch row
    , viewCandidates = fromIntegral (Store.txRowCandidates row)
    , viewAttempts = fromIntegral (Store.txRowAttempts row)
    , viewRecords =
        [ RecordView (fromIntegral (Store.recordRowSequence r)) (recordKindText (Store.recordRowKind r)) (Store.recordRowPrincipal r) (stageName (Store.recordRowStage r)) (Store.recordRowBody r)
        | r <- records
        ]
    , viewInvocations =
        [ InvocationView
            (Store.invocationRowId i)
            (stageName (Store.invocationRowStage i))
            (Store.invocationRowWhat i)
            (Store.invocationRowRunner i)
            (Store.invocationRowAdapter i)
            (Store.invocationRowArgv i)
            (Store.invocationRowOutcome i)
            (fromIntegral <$> Store.invocationRowExit i)
        | i <- invocations
        ]
    }

loadView :: TransactionId -> O.Orville (Maybe TransactionView)
loadView txId = do
  row <- Store.findTransaction txId
  case row of
    Nothing -> pure Nothing
    Just r -> do
      records <- Store.transactionRecords txId
      invocations <- Store.transactionInvocations txId
      pure (Just (viewOf r records invocations))

-- Reading ------------------------------------------------------------------------------

transactionView :: DatabaseRuntime -> T.Text -> IO (Either NotReadyReason (Maybe TransactionView))
transactionView runtime raw =
  whenReady runtime $
    case parseIdentity raw of
      Nothing -> pure (Right Nothing)
      Just txId -> withDatabase runtime (loadView txId)

transactionForWorkOrder :: DatabaseRuntime -> T.Text -> IO (Either NotReadyReason (Maybe TransactionView))
transactionForWorkOrder runtime raw =
  whenReady runtime $
    case parseIdentity raw of
      Nothing -> pure (Right Nothing)
      Just workOrder ->
        withDatabase runtime $ do
          row <- Store.findTransactionByWorkOrder workOrder
          maybe (pure Nothing) (loadView . Store.txRowId) row

-- | C-P4.15 W1: the running or halted transactions, in start order.
activeTransactionIds :: DatabaseRuntime -> IO (Either NotReadyReason [TransactionId])
activeTransactionIds runtime =
  whenReady runtime (withDatabase runtime Store.activeTransactions)

-- | C-P4.16: whether Lockstep has started on any bug of the project.
projectStarted :: DatabaseRuntime -> ProjectId -> IO (Either NotReadyReason Bool)
projectStarted runtime project =
  whenReady runtime (withDatabase runtime (Store.projectStarted project))

{- | C-P4.15 W1: the handed-over bug Work Orders with no transaction yet, in
hand-over order. R-U2-8 (Update 3): a hand-over whose cancel was settled
before it started is never started, so it is not listed.
-}
pendingWorkOrders :: DatabaseRuntime -> IO (Either NotReadyReason [WorkOrderId])
pendingWorkOrders runtime =
  whenReady runtime . withDatabase runtime $ do
    pending <- Store.pendingAdmissions
    settled <- traverse settlementFor pending
    pure [w | (w, Nothing) <- L.zip pending settled]

-- Starting -----------------------------------------------------------------------------

{- | E1: the transaction for an admitted bug Work Order (C-P4.1), at the basis
stage. Again for the same Work Order: the same transaction. Refused:
@unknown-work-order@, @not-admitted@, @engineer-busy@ (the Engineer's one
writer holds another running or halted transaction), @cancel-settled@ (R-U2-8:
a person's cancel of this hand-over was settled before it started; it never
starts). The text is parsed here; 'startTransactionFor' is the same for a
Work Order identity.
-}
startTransaction :: DatabaseRuntime -> T.Text -> IO (Either NotReadyReason (Either T.Text TransactionView))
startTransaction runtime raw =
  maybe (whenReady runtime (pure (Right (Left (T.pack "unknown-work-order"))))) (startTransactionFor runtime) (parseIdentity raw)

startTransactionFor :: DatabaseRuntime -> WorkOrderId -> IO (Either NotReadyReason (Either T.Text TransactionView))
startTransactionFor runtime workOrder =
  whenReady runtime $ do
    txId <- newIdentity
    withDatabase runtime . O.withTransaction $ do
      -- R-U2-8: a start and the settlement of a cancel of this hand-over happen one after the other.
      Store.lockWorkOrder workOrder
      existing <- Store.findTransactionByWorkOrder workOrder
      settledCancel <- settlementFor workOrder
      case (existing, settledCancel) of
        (Just row, _) -> maybe (Left (T.pack "transaction-unreadable")) Right <$> loadView (Store.txRowId row)
        -- R-U3-7: a hand-over whose cancel settled never starts; the code says how it settled.
        (Nothing, Just s)
          | settlementOutcome s == T.pack "canceled" -> pure (Left (T.pack "cancel-settled"))
          | otherwise -> pure (Left (T.pack "hand-over-superseded"))
        (Nothing, Nothing) -> do
          facts <- Store.admissionFacts workOrder
          case facts of
            Nothing -> pure (Left (T.pack "not-admitted"))
            Just f -> do
              -- C-P4.R1 R-O1: starts for one Engineer check and insert one after the other.
              Store.lockEngineer (Store.factEngineer f)
              busy <- Store.busyTransactions (Store.factEngineer f)
              if not (L.null busy)
                then pure (Left (T.pack "engineer-busy"))
                else do
                  let
                    row =
                      Store.TransactionRow
                        { Store.txRowId = txId
                        , Store.txRowWorkOrder = workOrder
                        , Store.txRowTask = Store.factTask f
                        , Store.txRowEngineer = Store.factEngineer f
                        , Store.txRowFolder = Store.factFolder f
                        , Store.txRowState = Running StageBasis
                        , Store.txRowStage = StageBasis
                        , Store.txRowCandidates = 0
                        , Store.txRowAttempts = 0
                        , Store.txRowBasis = Nothing
                        , Store.txRowBranch = Nothing
                        , Store.txRowFreeze = Nothing
                        , Store.txRowCandidate = Nothing
                        , Store.txRowAccepted = Nothing
                        , Store.txRowContract = Nothing
                        , Store.txRowRevision = 1
                        }
                  Store.insertTransaction row
                  appendRecord txId 1 RecordStarted Supervisor StageBasis $
                    record startedSchema (Started (identityText workOrder) (Store.factEngineer f) (Store.factFolder f))
                  maybe (Left (T.pack "transaction-unreadable")) Right <$> loadView txId

appendRecord :: TransactionId -> Int32 -> RecordKind -> Principal -> Stage -> Json -> O.Orville ()
appendRecord txId sequence kind principal stage body =
  let
    rendered = renderJson body
  in
    Store.appendRecord
      Store.RecordRow
        { Store.recordRowTransaction = txId
        , Store.recordRowSequence = sequence
        , Store.recordRowKind = kind
        , -- A record's principal is the constructor name in lower case ("deliveryadapter"), as
          -- stored since C-P4.7; the Ledger's event principal is 'principalName' ("delivery-adapter").
          Store.recordRowPrincipal = T.toLower (principalLabel principal)
        , Store.recordRowStage = stage
        , Store.recordRowBody = rendered
        , Store.recordRowDigest = sha256Hex (TE.encodeUtf8 rendered)
        }

{- | E2: applies one input under the row lock, at the revision the stage
started from (@stale-step@ otherwise), with its records; a halt adds a
@halt@ record. Returns the new row.
-}
applyInput :: DatabaseRuntime -> TransactionId -> Int32 -> Principal -> TxInput -> [(RecordKind, Json)] -> (Store.TransactionRow -> Store.TransactionRow) -> IO (Either T.Text Store.TransactionRow)
applyInput runtime txId revision principal input records change =
  applyInputWith runtime txId revision principal input records change (pure ())

-- | 'applyInput' with further writes made in the same database transaction once the input is applied.
applyInputWith :: DatabaseRuntime -> TransactionId -> Int32 -> Principal -> TxInput -> [(RecordKind, Json)] -> (Store.TransactionRow -> Store.TransactionRow) -> O.Orville () -> IO (Either T.Text Store.TransactionRow)
applyInputWith runtime txId revision principal input records change also =
  applyInputGuarded runtime txId revision principal input records change also (pure Nothing)

{- | 'applyInputWith' with a check made under the row lock before anything is
applied: a refusal code from it is the step's refusal, and nothing is written
(R-P6.7-1, R-P6.7-2: what was read before the lock may have changed since).
-}
applyInputGuarded :: DatabaseRuntime -> TransactionId -> Int32 -> Principal -> TxInput -> [(RecordKind, Json)] -> (Store.TransactionRow -> Store.TransactionRow) -> O.Orville () -> O.Orville (Maybe T.Text) -> IO (Either T.Text Store.TransactionRow)
applyInputGuarded runtime txId revision principal input records change also guard =
  db runtime . O.withTransaction $ do
    locked <- Store.lockTransaction txId
    case locked of
      Nothing -> pure (Left (T.pack "unknown-transaction"))
      Just row
        | Store.txRowRevision row /= revision -> pure (Left (T.pack "stale-step"))
        | otherwise -> do
            refused <- guard
            case refused of
              Just code -> pure (Left code)
              Nothing -> do
                applied <- applyLocked row principal input records change
                traverse_ (const also) applied
                pure applied

{- | 'applyInput' on a row already locked at the right revision, inside the
caller's database transaction. A refusal ('Left') writes nothing.
-}
applyLocked :: Store.TransactionRow -> Principal -> TxInput -> [(RecordKind, Json)] -> (Store.TransactionRow -> Store.TransactionRow) -> O.Orville (Either T.Text Store.TransactionRow)
applyLocked row principal input records change =
  case stepTransaction principal input (kernelOf row) of
    Left code -> pure (Left code)
    Right next -> do
      let
        txId = Store.txRowId row
      existing <- Store.transactionRecords txId
      let
        stage = lastStage row
        updated =
          (change row)
            { Store.txRowState = txState next
            , Store.txRowStage = stateStage stage (txState next)
            , Store.txRowCandidates = fromIntegral (candidatesMade (txCounters next))
            , Store.txRowAttempts = fromIntegral (attemptsMade (txCounters next))
            , Store.txRowRevision = Store.txRowRevision row + 1
            }
        halted =
          case txState next of
            Halted s c -> [(RecordHalt, record haltSchema (Halt s c))]
            _ -> []
        inputRecord = (RecordInput, record inputSchema (InputRecord (txInputName input) (stateNameOf (txState next))))
        numbered = L.zip [fromIntegral (L.length existing) + 1 ..] (records <> [inputRecord] <> halted)
      Store.updateTransaction updated
      traverse_ (\(n, (kind, body)) -> appendRecord txId n kind principal stage body) numbered
      pure (Right updated)

-- Advancing ----------------------------------------------------------------------------

{- | E3: one stage of a running transaction, or, for a halted one, its open
request to a person (opened again if it is missing) and, once a person has
answered that request, their answer applied (C-P4.15 H1). Refused:
@unknown-transaction@, @transaction-unreadable@, @stale-step@ (another advance
changed it first), @busy@ (C-P4.R3 R3-O: another engine is advancing it now).

The whole step runs under the transaction's session lock, held on a connection
of its own: a run another engine has started is never mistaken for one left
unfinished. An engine that goes away loses its connection and so the lock;
the run it left is then settled as before (E4).
-}
advance :: DatabaseRuntime -> Engine -> T.Text -> IO (Either NotReadyReason (Either T.Text StepReport))
advance runtime engine raw =
  maybe (whenReady runtime (pure (Right (Left (T.pack "unknown-transaction"))))) (advanceTransaction runtime engine) (parseIdentity raw)

-- | 'advance' for a transaction identity.
advanceTransaction :: DatabaseRuntime -> Engine -> TransactionId -> IO (Either NotReadyReason (Either T.Text StepReport))
advanceTransaction runtime engine txId =
  whenReady runtime $ do
    -- The step is relative to the row read here: if another engine moves it while this one
    -- waits for the lock, the step is stale (settleUnfinished checks the revision).
    loaded <- withDatabase runtime (Store.findTransaction txId)
    case loaded of
      Left reason -> pure (Left reason)
      Right Nothing -> pure (Right (Left (T.pack "unknown-transaction")))
      Right (Just row) -> do
        owned <- withSessionLock runtime TransactionStepLock (identityText txId) (const (advanceRow runtime engine row))
        pure $ case owned of
          Right stepped -> Right stepped
          Left LockBusy -> Right (Left (T.pack "busy"))
          Left (LockUnavailable reason) -> Left reason

advanceRow :: DatabaseRuntime -> Engine -> Store.TransactionRow -> IO (Either T.Text StepReport)
advanceRow runtime engine row =
  case Store.txRowState row of
    Running stage -> do
      settled <- settleUnfinished runtime row stage
      -- C-P6.7 V4: an invalidated fix runs no further stage; it halts here (after an unfinished run is settled).
      -- R-P6.7-5: so does one whose recorded bases no longer count, however that came about.
      cause <-
        db runtime . fmap Right $ do
          invalid <- invalidationOf (Store.txRowId row)
          stale <- staleBasis (Store.txRowId row)
          canceled <- pendingCancellation (Store.txRowWorkOrder row)
          pure (invalid <|> (if stale then Just (T.pack "basis-stale") else Nothing), canceled)
      case (settled, cause) of
        (Left code, _) -> pure (Left code)
        (Right (Just input), _) -> report input
        (_, Left code) -> pure (Left code)
        (Right Nothing, Right (Just code, _)) -> invalidate code
        -- Update 2 R6.3: the person canceled the task; the fix stops here, between stages, before anything else runs.
        (Right Nothing, Right (Nothing, Just session)) -> stopForCancel session
        (Right Nothing, Right (Nothing, Nothing)) -> do
          -- C-P4.R1 R-K1: every workspace made for the stage, removed once it has ended
          -- (a stage cut short by an exception keeps them: they may still be in use).
          -- C-P4.R2 R2-K: so does a stage in which any run's outcome is not known.
          made <- newIORef []
          unknown <- newIORef False
          let
            runner = engineRunner engine
            tracked =
              engine
                { engineRunner =
                    runner
                      { runnerPrepare = do
                          prepared <- runnerPrepare runner
                          traverse_ (\w -> modifyIORef' made (w :)) prepared
                          pure prepared
                      , runnerRun = \w p l a pr -> do
                          ran <- runnerRun runner w p l a pr `onException` writeIORef unknown True
                          case ran of
                            Left (RunnerUncertain _) -> writeIORef unknown True
                            _ -> pure ()
                          pure ran
                      }
                }
          result <- runStage runtime tracked row stage
          keep <- readIORef unknown
          unless keep (readIORef made >>= traverse_ (runnerRelease runner))
          case result of
            Left code -> pure (Left code)
            Right input -> report input
    Halted stage code -> do
      -- C-P6.7 V4: halted for something else, it halts again for the invalidation, so no answer runs a stage on it.
      cause <-
        db runtime . fmap Right $ do
          invalid <- invalidationOf (Store.txRowId row)
          canceled <- pendingCancellation (Store.txRowWorkOrder row)
          records <- Store.transactionRecords (Store.txRowId row)
          pure (invalid, canceled, uncertainOutstanding (fmap Store.recordRowKind records))
      case cause of
        Left c -> pure (Left c)
        Right (Just invalid, _, _) | invalid /= code -> invalidate invalid
        {- Update 2 R6.3, R-U2-1: a cancel stops a fix waiting for a person, unless a helper's outcome is still
        uncertain (read from the records, whatever the halt code now says): that waits for the person. -}
        Right (_, Just session, False) -> stopForCancel session
        _ -> resumeHalted stage code
    Accepted -> idle (T.pack "accepted")
    Done -> idle (T.pack "done")
    Stopped _ -> idle (T.pack "stopped")
 where
  invalidate code = do
    applied <- applyInput runtime (Store.txRowId row) (Store.txRowRevision row) Supervisor (Invalidated code) [] id
    case applied of
      Left c -> pure (Left c)
      Right _ -> report (Invalidated code)
  -- The person's cancel is their Stop, recorded as such; the fix's open requests are withdrawn in the same transaction.
  stopForCancel session = do
    applied <-
      applyInputWith
        runtime
        (Store.txRowId row)
        (Store.txRowRevision row)
        Human
        HumanStop
        [(RecordCancellation, record completionSchema (Completion (T.pack "cancel") (T.pack "application") session))]
        id
        (void (withdrawOpenIn (Store.txRowWorkOrder row) Nothing Nothing WithdrawnCanceled))
    case applied of
      Left c -> pure (Left c)
      Right _ -> report HumanStop
  resumeHalted stage code = do
    opened <- ensureRequest runtime row stage code
    case fmap resumeOf opened of
      -- The halt's request could not be opened or read: its code, never "idle".
      Left c -> pure (Left c)
      Right Nothing -> idle (T.pack "halted")
      Right (Just (request, choice, input)) -> do
        let
          body = record resumeSchema (Resume (storedRequestId request) choice (fromIntegral (storedRevision request)))
        applied <- applyInput runtime (Store.txRowId row) (Store.txRowRevision row) Human input [(RecordResume, body)] id
        case applied of
          Left c -> pure (Left c)
          Right _ -> report input
  current =
    db runtime (maybe (Left (T.pack "unknown-transaction")) Right <$> loadView (Store.txRowId row))
  idle why = fmap (Idle why) <$> current
  report input = do
    after <- db runtime (maybe (Left (T.pack "unknown-transaction")) Right <$> Store.findTransaction (Store.txRowId row))
    case after of
      Left code -> pure (Left code)
      Right r -> do
        case halt (Store.txRowState r) of
          -- Kept: the step is committed and is what this advance reports. A request that
          -- cannot be opened now is opened again by the halted transaction's next advance,
          -- which answers with its failure code (the Halted case above).
          Just (s, c) -> void (ensureRequest runtime r s c)
          Nothing -> pure ()
        fmap (Stepped (txInputName input)) <$> current
  halt state =
    case state of
      Halted s c -> Just (s, c)
      _ -> Nothing

{- | C-P4.15 H2: a person's Done or not-done for an accepted transaction.
Refused, in this order: @agent-assertion@ (an Agent); @not-authorized@ (the
Supervisor or a Planner: only a person decides); @unknown-choice@ (not
@done@ or @not-done@); @unknown-transaction@; @closed@ (done or stopped);
@illegal-input@ (not accepted yet); @stale-step@ (changed meanwhile).
-}
decideCompletion :: DatabaseRuntime -> T.Text -> Sender -> T.Text -> IO (Either NotReadyReason (Either T.Text TransactionView))
decideCompletion runtime raw sender choice =
  whenReady runtime $
    case sender of
      SenderAgent _ -> refuse "agent-assertion"
      SenderSupervisor -> refuse "not-authorized"
      SenderPlanner _ -> refuse "not-authorized"
      SenderHuman _ ->
        case (T.unpack choice, parseIdentity raw) of
          ("done", Just txId) -> decide txId HumanDone
          ("not-done", Just txId) -> decide txId HumanStop
          ("done", Nothing) -> refuse "unknown-transaction"
          ("not-done", Nothing) -> refuse "unknown-transaction"
          _ -> refuse "unknown-choice"
 where
  refuse code =
    pure (Right (Left (T.pack code)))
  decide txId input = do
    loaded <- withDatabase runtime (Store.findTransaction txId)
    case loaded of
      Left reason -> pure (Left reason)
      Right Nothing -> refuse "unknown-transaction"
      Right (Just row) ->
        case Store.txRowState row of
          Done -> refuse "closed"
          Stopped _ -> refuse "closed"
          Accepted -> do
            let
              body = record completionSchema (Completion choice (senderChannel sender) (senderEvidence sender))
              -- C-P6.7 V3, R-P6.7-1, R-P6.7-9, under the row lock: an acceptance that no longer counts cannot be the
              -- person's Done, nor one built on a fix that is not Done yet. Not done stays theirs.
              doneGuard
                | input == HumanDone = do
                    invalid <- invalidationOf txId
                    pending <- ancestorsNotDone txId
                    pure $
                      case (invalid, pending) of
                        (Just _, _) -> Just (T.pack "acceptance-invalidated")
                        (_, True) -> Just (T.pack "ancestor-not-done")
                        _ -> Nothing
                | otherwise = pure Nothing
            -- C-P6.7 V2: Not done rejects this fix; every fix built on it stops counting, in the same transaction.
            -- Update 5 (DG08-U4-1): Done signs off the gates the effective plan has on this fix's unit, as it states it now.
            let
              settled
                | input == HumanStop = rejectedIn txId
                | input == HumanDone = recordDoneSignoffsIn txId
                | otherwise = pure ()
            applied <- applyInputGuarded runtime txId (Store.txRowRevision row) Human input [(RecordCompletion, body)] id settled doneGuard
            case applied of
              Left code -> pure (Right (Left code))
              Right _ -> Right <$> db runtime (maybe (Left (T.pack "unknown-transaction")) Right <$> loadView txId)
          Running _ -> refuse "illegal-input"
          Halted _ _ -> refuse "illegal-input"

{- | E4: invocations found started but not finished. A role's is finished as
@uncertain@ and the transaction halts (never run again by itself); a
command's is finished as @interrupted@ and the stage runs again. C-P4.R1
R-U1: all of it in one database transaction under the row lock, so either
every part is written or none (the invocation stays unfinished, nothing runs).
-}
settleUnfinished :: DatabaseRuntime -> Store.TransactionRow -> Stage -> IO (Either T.Text (Maybe TxInput))
settleUnfinished runtime row _ =
  db runtime . O.withTransaction $ do
    locked <- Store.lockTransaction (Store.txRowId row)
    case locked of
      Nothing -> pure (Left (T.pack "unknown-transaction"))
      Just current
        | Store.txRowRevision current /= Store.txRowRevision row -> pure (Left (T.pack "stale-step"))
        | otherwise -> do
            invocations <- Store.unfinishedInvocations (Store.txRowId row)
            let
              isRole i = Store.invocationRowWhat i `L.elem` fmap roleName [Planner, Challenger, Implementer, Reviewer]
              roles = L.filter isRole invocations
              finishAll =
                traverse_
                  (\i -> Store.finishInvocation (Store.invocationRowId i) (emptyFinish (if isRole i then roleEndingText RoleEndedUnsettled else commandEndingText CommandInterrupted)))
                  invocations
              input = RoleUncertain (T.pack "unfinished-invocation")
              body = record unfinishedSchema (Unfinished (fmap (identityText . Store.invocationRowId) roles))
            case () of
              _
                | L.null invocations -> pure (Right Nothing)
                | L.null roles -> Right Nothing <$ finishAll
                | otherwise -> do
                    applied <- applyLocked current Supervisor input [(RecordUncertain, body)] id
                    case applied of
                      Left code -> pure (Left code)
                      Right _ -> Right (Just input) <$ finishAll

emptyFinish :: T.Text -> Store.Finish
emptyFinish outcome =
  Store.Finish outcome Nothing Nothing Nothing Nothing Nothing Nothing Nothing Nothing Nothing Nothing

finishOf :: T.Text -> RunResult -> Store.Finish
finishOf outcome r =
  Store.Finish
    { Store.finishOutcome = outcome
    , Store.finishExit =
        case resultOutcome r of
          Exited n -> Just (fromIntegral n)
          _ -> Nothing
    , Store.finishMillis = Just (fromIntegral (resultMillis r))
    , Store.finishStdoutBytes = Just (fromIntegral (resultStdoutBytes r))
    , Store.finishStderrBytes = Just (fromIntegral (resultStderrBytes r))
    , Store.finishStdoutDigest = Just (sha256Hex (resultStdout r))
    , Store.finishStderrDigest = Just (sha256Hex (resultStderr r))
    , Store.finishStdoutTail = Just (tailOf (resultStdout r))
    , Store.finishStderrTail = Just (tailOf (resultStderr r))
    , Store.finishAnswer = Nothing
    , Store.finishAnswerDigest = Nothing
    }

-- | The stage's work: its input and records, applied.
runStage :: DatabaseRuntime -> Engine -> Store.TransactionRow -> Stage -> IO (Either T.Text TxInput)
runStage runtime engine row stage =
  case stage of
    StageBasis -> basisStage runtime row
    StageDiscovery -> discoveryStage runtime engine row
    StageReproduction -> reproductionStage runtime engine row
    StageCandidate -> candidateStage runtime engine row
    StageChallengePre -> challengeStage runtime engine row
    StageFreeze -> freezeStage runtime row
    StageImplement -> implementStage runtime engine row
    StageVerify -> verifyStage runtime engine row
    StageChallengePost -> challengePostStage runtime engine row
    StageReview -> reviewStage runtime engine row
    StageAccept -> acceptStage runtime row

-- | Applies the input and returns it.
settle :: DatabaseRuntime -> Store.TransactionRow -> TxInput -> [(RecordKind, Json)] -> (Store.TransactionRow -> Store.TransactionRow) -> IO (Either T.Text TxInput)
settle runtime row input records change =
  (input <$) <$> applyInput runtime (Store.txRowId row) (Store.txRowRevision row) Supervisor input records change

-- Basis (E5) ---------------------------------------------------------------------------

{- | E5: the Engineer still owns the repository (C-P4.1), its main worktree is
clean and @HEAD@ is a commit; that commit is the basis, and the Work Order's
branch is created at it. C-P6.5 S8 (R-P6.5-1): every prerequisite must still be
satisfied (@prerequisite-unsatisfied@ otherwise); a fix with prerequisites
reached by technical plan edges whose fixes have accepted commits is built on
the one of those commits that contains the others (@basis-ambiguous@ if none
does), whatever the checkout holds, and records them in the same database
transaction as its basis.
-}
basisStage :: DatabaseRuntime -> Store.TransactionRow -> IO (Either T.Text TxInput)
basisStage runtime row = do
  owned <-
    db runtime $ do
      facts <- Store.admissionFacts (Store.txRowWorkOrder row)
      case facts of
        Nothing -> pure (Left (T.pack "not-admitted"))
        Just f -> fmap Right (ownershipHolds (Store.factRepository f) (Store.factEngineer f) folder)
  case owned of
    Left code -> pure (Left code)
    Right (Left code) -> refuse code
    Right (Right ()) -> do
      inherited <- db runtime (basisCandidates (Store.txRowTask row))
      case inherited of
        Left code -> pure (Left code)
        -- R-P6.5-1: a prerequisite that no longer holds (its fix marked Not done, say) stops this fix here.
        Right (Left code) -> refuse code
        Right (Right []) -> observeBasis folder >>= either refuse (begin [])
        Right (Right bases) -> do
          -- C-P6.5 S8: built on the accepted commit that contains every other accepted prerequisite.
          let
            commits = L.nub (fmap snd bases)
          -- Update 2 R6.1: a predecessor's accepted commit that is not in the repository refuses, never the checkout.
          present <- traverse (commitBasis folder) commits
          related <- traverse (\(a, b) -> fmap (\r -> ((a, b), r)) <$> isAncestor folder a b) [(a, b) | L.all isRight present, a <- commits, b <- commits, a /= b]
          case sequenceA related of
            _ | not (L.all isRight present) -> refuse (T.pack "prerequisite-basis-missing")
            Left code -> refuse code
            Right pairs ->
              case chooseBasis (\a b -> a == b || L.lookup (a, b) pairs == Just True) commits of
                Left code -> refuse code
                Right Nothing -> observeBasis folder >>= either refuse (begin [])
                Right (Just commit) -> commitBasis folder commit >>= either refuse (begin bases)
 where
  folder = T.unpack (Store.txRowFolder row)
  refuse code = settle runtime row (BasisRefused code) [(RecordBasisRefused, record refusalSchema (Refusal code))] id
  begin bases basis = do
    let
      branch = workBranch (identityText (Store.txRowWorkOrder row))
    made <- createWorkBranch folder branch (basisCommit basis)
    case made of
      Left code -> refuse code
      Right () ->
        -- R-P6.5-10: each accepted fix this one builds on is recorded in the same database transaction as the basis.
        (BasisReady <$)
          <$> applyInputWith
            runtime
            (Store.txRowId row)
            (Store.txRowRevision row)
            Supervisor
            BasisReady
            [
              ( RecordBasis
              , record basisSchema (BasisRecord (basisCommit basis) (basisTree basis) branch)
              )
            ]
            (\r -> r {Store.txRowBasis = Just (basisCommit basis), Store.txRowBranch = Just branch})
            (traverse_ (\(ancestor, commit) -> Dispatches.insertFixBase (Dispatches.FixBaseRow (Store.txRowId row) ancestor commit)) bases)

-- | C-P6.6: the kind of work the transaction's hand-over is.
workKindOf :: DatabaseRuntime -> Store.TransactionRow -> IO (Either T.Text WorkKind)
workKindOf runtime row =
  db runtime (maybe (Left (T.pack "not-admitted")) (Right . Store.factWorkKind) <$> Store.admissionFacts (Store.txRowWorkOrder row))

-- Workspaces ---------------------------------------------------------------------------

-- | A file added to a snapshot: its tree path and bytes.
type ExtraFile =
  (T.Text, BS.ByteString)

{- | A fresh workspace with the exact tree of the commit, and the extra files
written into it (a test, a mutant). An extra file's path must be valid
(C-P4.4 G1) and no segment on its way may be a link (@extra-file-unusable@).
-}
workspaceAt :: Engine -> Store.TransactionRow -> T.Text -> [ExtraFile] -> IO (Either T.Text (Workspace, [TreeEntry]))
workspaceAt engine row commit extras = do
  prepared <- runnerPrepare (engineRunner engine)
  case prepared of
    Left code -> pure (Left code)
    Right workspace -> do
      written <- writeSnapshot (T.unpack (Store.txRowFolder row)) commit (workspaceTree workspace)
      case written of
        Left code -> pure (Left code)
        Right entries -> do
          added <- traverse (writeExtra (workspaceTree workspace)) extras
          pure $
            if L.and added
              then Right (workspace, entries)
              else Left (T.pack "extra-file-unusable")

writeExtra :: FilePath -> ExtraFile -> IO Bool
writeExtra tree (path, bytes)
  | not (treePathValid path) = pure False
  | otherwise = do
      let
        segments = T.splitOn (T.pack "/") path
        parents = L.drop 1 (L.scanl (\acc s -> acc <> "/" <> T.unpack s) tree (L.take (L.length segments - 1) segments))
        target = tree <> "/" <> T.unpack path
      linked <- traverse linkedOrUnreadable (parents <> [target])
      if L.or linked
        then pure False
        else do
          made <- try (traverse_ (createDirectoryIfMissing False) parents >> BS.writeFile target bytes)
          pure (either (\(_ :: IOException) -> False) (const True) made)

-- Discovery (E6) -----------------------------------------------------------------------

{- | E6: the Planner's discovery on a read-only snapshot of the basis. Its
citations must name files of the basis and lines they have
(@citation-outside-source@ otherwise); the answer is kept as data.
-}
discoveryStage :: DatabaseRuntime -> Engine -> Store.TransactionRow -> IO (Either T.Text TxInput)
discoveryStage runtime engine row =
  case Store.txRowBasis row of
    Nothing -> settle runtime row (SupervisorFailed (T.pack "basis-missing")) [] id
    Just basis -> do
      task <- db runtime (fromMaybe (Left (T.pack "unknown-task")) <$> findTaskIn (Store.txRowTask row))
      case task of
        Left code -> settle runtime row (SupervisorFailed code) [] id
        Right view -> do
          let
            context =
              renderJson $
                JObject
                  [ (T.pack "role", string (roleName Planner))
                  , (T.pack "stage", string (stageName StageDiscovery))
                  , (T.pack "ticket", JObject [(T.pack "title", string (taskTitle view)), (T.pack "what_done_looks_like", string (taskAcceptance view))])
                  , (T.pack "basis", string basis)
                  , (T.pack "answer", JObject [(T.pack "file", string (T.pack "result.json")), (T.pack "kind", string (T.pack "discovery"))])
                  ]
          -- R-P6.6-9: the kind is read before the Planner runs.
          kind <- workKindOf runtime row
          invoked <- either (pure . Left) (const (invokeRecorded runtime engine row Planner StageDiscovery basis [] [] context)) kind
          case (invoked, kind) of
            (Left code, _) -> pure (Left code)
            (_, Left code) -> pure (Left code)
            (Right (Left input), _) -> settle runtime row input [] id
            (Right (Right (answer, entries, workspace, _)), Right k) ->
              case answer of
                AnswerDiscovery d -> do
                  cited <- citationsHold (workspaceTree workspace) entries (discoveryCitations d)
                  case () of
                    _
                      | not cited -> settle runtime row (RoleFailed (T.pack "citation-outside-source")) [] id
                      -- C-P6.6 G5 a: nothing is broken in a refactor or a documentation change, so there is nothing to reproduce.
                      | isJust (discoveryReproduction d) && not (policyReproduction (workPolicy k)) ->
                          settle runtime row (RoleFailed (T.pack "reproduction-not-expected")) [] id
                      | otherwise -> settle runtime row DiscoveryAnswered [(RecordDiscovery, discoveryJson d)] id
                _ -> settle runtime row (RoleFailed (T.pack "answer-invalid wrong-stage")) [] id

-- | Every citation names a file of the snapshot and lines it has.
citationsHold :: FilePath -> [TreeEntry] -> [Citation] -> IO Bool
citationsHold tree entries citations =
  L.and <$> traverse holds citations
 where
  holds c =
    if citationPath c `L.notElem` fmap entryPath entries
      then pure False
      else do
        bytes <- try (BS.readFile (tree <> "/" <> T.unpack (citationPath c)))
        pure $ case bytes of
          Left (_ :: IOException) -> False
          Right b -> citationLast c <= L.length (T.lines (decodeLenient b))

{- | The discovery in its answer form, through the answer schema (the
invocation it came from is in the invocations).
-}
discoveryJson :: Discovery -> Json
discoveryJson =
  JRaw . Roles.encodeDiscovery

-- | The discovery a record holds, read back through the answer decoder.
recordedDiscovery :: T.Text -> Maybe Discovery
recordedDiscovery body =
  case decodeAnswer (TE.encodeUtf8 body) of
    Right (AnswerDiscovery d) -> Just d
    _ -> Nothing

{- | A role run, recorded before and finished after. Right Left: the role
ended without an answer (its input); Right Right: the answer, the snapshot's
entries, the workspace and the invocation id.

C-P4.R1 R-I1–R-I3: the invocation carries the transaction revision it ran
at, and a role's answer is kept with its outcome, in the same statement. If
this role already ran for this stage at this revision (the stage was cut
short after it answered), nothing runs: its kept answer is used for the
Planner, the challenger or the Reviewer; any other ending decides the input
from what was recorded, and the Implementer's answer (its change was a
workspace, not an answer) halts @answer-not-recoverable@.
-}
invokeRecorded :: DatabaseRuntime -> Engine -> Store.TransactionRow -> Role -> Stage -> T.Text -> [ExtraFile] -> [T.Text] -> T.Text -> IO (Either T.Text (Either TxInput (RoleAnswer, [TreeEntry], Workspace, InvocationId)))
invokeRecorded runtime engine row role stage commit extras protected context = do
  earlier <- db runtime (Right . L.filter ((== roleName role) . Store.invocationRowWhat) <$> Store.transactionInvocations (Store.txRowId row))
  case earlier of
    Left code -> pure (Left code)
    Right invocations ->
      case L.reverse [i | i <- invocations, Store.invocationRowStage i == stage, Store.invocationRowRevision i == Just (Store.txRowRevision row)] of
        i : _ -> recovered i
        [] -> fresh (L.length invocations)
 where
  uncertain code =
    pure (Right (Left (RoleUncertain (T.pack code))))
  recovered i =
    case (roleEndingFromText <$> Store.invocationRowOutcome i, Store.invocationRowAnswer i, Store.invocationRowAnswerDigest i) of
      (Just RoleEndedAnswered, Just answer, Just digest)
        | role /= Implementer
        , sha256Hex (TE.encodeUtf8 answer) == digest
        , Right a <- decodeAnswer (TE.encodeUtf8 answer) >>= checkAnswer role -> do
            ws <- workspaceAt engine row commit extras
            pure $ case ws of
              Left code -> Right (Left (SupervisorFailed code))
              Right (workspace, entries) -> Right (Right (a, entries, workspace, Store.invocationRowId i))
      (Just RoleEndedAnswered, _, _) -> uncertain "answer-not-recoverable"
      (Just RoleEndedUnsettled, _, _) -> uncertain "unfinished-invocation"
      (Just (RoleEndedUncertain c), _, _) -> pure (Right (Left (RoleUncertain c)))
      (Just (RoleEndedFailed c), _, _) -> pure (Right (Left (RoleFailed c)))
      (Nothing, _, _) -> uncertain "unfinished-invocation"
  fresh n =
    case engineAdapter engine role n of
      Nothing -> pure (Right (Left (RoleFailed noCodingAgent)))
      Just adapter -> do
        ws <- workspaceAt engine row commit extras
        case ws of
          Left code -> pure (Right (Left (SupervisorFailed code)))
          Right (workspace, entries) -> do
            prepared <- prepareRole adapter workspace context
            case prepared of
              Left code -> pure (Right (Left (SupervisorFailed code)))
              Right argv -> do
                invocation <- newIdentity
                started <-
                  db runtime . O.withTransaction $ do
                    locked <- Store.lockTransaction (Store.txRowId row)
                    -- C-P4.R2 R2-I: under the lock, this role has not run at this stage and revision.
                    already <- Store.transactionInvocations (Store.txRowId row)
                    let
                      ranHere i = Store.invocationRowWhat i == roleName role && Store.invocationRowStage i == stage && Store.invocationRowRevision i == Just (Store.txRowRevision row)
                    case locked of
                      Just current
                        | Store.txRowRevision current == Store.txRowRevision row && not (L.any ranHere already) -> do
                            Store.insertInvocation (invocationRow row invocation stage (roleName role) (runnerName (engineRunner engine)) (adapterName adapter) argv)
                            pure (Right ())
                      _ -> pure (Left (T.pack "stale-step"))
                case started of
                  Left code -> pure (Left code)
                  Right () -> do
                    outcome <- runPrepared (engineRunner engine) role workspace argv protected
                    ended <- keepAnswer workspace outcome
                    let
                      (ending, evidence, kept) =
                        case ended of
                          Right (_, r, document) -> (RoleEndedAnswered, Just r, Just document)
                          Left (e, r, _) -> (e, r, Nothing)
                      code = roleEndingText ending
                      finish =
                        (maybe (emptyFinish code) (finishOf code) evidence)
                          { Store.finishAnswer = kept
                          , Store.finishAnswerDigest = sha256Hex . TE.encodeUtf8 <$> kept
                          }
                    finished <- db runtime (Right <$> Store.finishInvocation invocation finish)
                    pure $ case (finished, ended) of
                      (Left c, _) -> Left c
                      (_, Right (a, _, _)) -> Right (Right (a, entries, workspace, invocation))
                      (_, Left (_, _, input)) -> Right (Left input)
  -- How the run ended, for the record: the answer with its document as it reads
  -- back now (kept only if it is exactly the checked answer), or the code, the
  -- evidence and the stage's input.
  keepAnswer workspace outcome =
    case outcome of
      Roles.RoleAnswered a r -> do
        again <- readAnswer (workspaceOutput workspace <> "/result.json")
        pure $ case again of
          Right bytes
            | (decodeAnswer bytes >>= checkAnswer role) == Right a
            , Right document <- TE.decodeUtf8' bytes ->
                Right (a, r, document)
          _ -> Left (RoleEndedUncertain (T.pack "answer-unstable"), Just r, RoleUncertain (T.pack "answer-unstable"))
      Roles.RoleFailed c r -> pure (Left (RoleEndedFailed c, r, RoleFailed c))
      Roles.RoleUncertain c -> pure (Left (RoleEndedUncertain c, Nothing, RoleUncertain c))

-- | An invocation as recorded before it runs, at the transaction's revision.
invocationRow :: Store.TransactionRow -> InvocationId -> Stage -> T.Text -> T.Text -> T.Text -> [T.Text] -> Store.InvocationRow
invocationRow row invocation stage what runner adapter argv =
  Store.InvocationRow
    { Store.invocationRowId = invocation
    , Store.invocationRowTransaction = Store.txRowId row
    , Store.invocationRowStage = stage
    , Store.invocationRowWhat = what
    , Store.invocationRowRunner = runner
    , Store.invocationRowAdapter = adapter
    , Store.invocationRowArgv = argvText argv
    , Store.invocationRowOutcome = Nothing
    , Store.invocationRowExit = Nothing
    , Store.invocationRowMillis = Nothing
    , Store.invocationRowStdoutBytes = Nothing
    , Store.invocationRowStderrBytes = Nothing
    , Store.invocationRowStdoutDigest = Nothing
    , Store.invocationRowStderrDigest = Nothing
    , Store.invocationRowStdoutTail = Nothing
    , Store.invocationRowStderrTail = Nothing
    , Store.invocationRowRevision = Just (Store.txRowRevision row)
    , Store.invocationRowAnswer = Nothing
    , Store.invocationRowAnswerDigest = Nothing
    }

-- Reproduction (E7) --------------------------------------------------------------------

{- | E7: the discovery's reproduction command, run at the basis by the
Supervisor (a fresh snapshot, the runner's verification profile). It
reproduces only if it fails with its signature ('reproduces'); when it does
not reproduce, the transaction halts with @reproduction-missing@ (a person
accepts non-reproduction, replans or stops).

Stabilization S2: a discovery without a command is not a halt. The record says
nothing ran and nothing was reproduced (@command@ null, @reproduced@ false),
and the transaction goes on to the candidate tests, which must still show the
bug RED at the basis.
-}
reproductionStage :: DatabaseRuntime -> Engine -> Store.TransactionRow -> IO (Either T.Text TxInput)
reproductionStage runtime engine row = do
  records <- db runtime (Right <$> Store.transactionRecords (Store.txRowId row))
  case (records, Store.txRowBasis row) of
    (Left code, _) -> pure (Left code)
    (_, Nothing) -> settle runtime row (SupervisorFailed (T.pack "basis-missing")) [] id
    (Right rs, Just basis) ->
      case L.reverse [d | r <- rs, Store.recordRowKind r == RecordDiscovery, Just d <- [recordedDiscovery (Store.recordRowBody r)]] of
        [] -> settle runtime row (SupervisorFailed (T.pack "discovery-missing")) [] id
        d : _ ->
          case discoveryReproduction d of
            Nothing -> settle runtime row ReproductionOmitted [(RecordReproduction, record reproductionSchema (Reproduction Nothing Nothing Nothing Nothing False Nothing Nothing Nothing))] id
            Just check -> runCheck basis check
 where
  runCheck basis check = do
    ws <- workspaceAt engine row basis []
    case ws of
      Left code -> settle runtime row (SupervisorFailed code) [] id
      Right (workspace, _) -> do
        invocation <- newIdentity
        started <-
          db runtime $ do
            Store.insertInvocation (invocationRow row invocation StageReproduction (T.pack "reproduction") (runnerName (engineRunner engine)) (T.pack "supervisor") (checkArgv check))
            pure (Right ())
        case started of
          Left code -> pure (Left code)
          Right () -> do
            ran <- try (runnerRun (engineRunner engine) workspace ProfileVerify (roleLimits RoleCommand) (checkArgv check) [])
            case ran of
              Left (_ :: IOException) -> finishAndHalt invocation (T.pack "runner-exception")
              Right (Left (RunnerRefused code)) -> finishAndHalt invocation code
              Right (Left (RunnerUncertain code)) -> finishAndHalt invocation code
              Right (Right result) -> do
                let
                  out = decodeLenient (resultStdout result)
                  err = decodeLenient (resultStderr result)
                  reproduced = reproduces check (resultOutcome result) out err
                  body =
                    record
                      reproductionSchema
                      Reproduction
                        { reproductionCommand = Just (checkArgv check)
                        , reproductionSignature = Just (checkSignature check)
                        , reproductionOutcome = Just (outcomeKind (resultOutcome result))
                        , reproductionExit = Just (toInteger <$> exitOf (resultOutcome result))
                        , reproductionReproduced = reproduced
                        , reproductionStdout = Just (tailOf (resultStdout result))
                        , reproductionStderr = Just (tailOf (resultStderr result))
                        , reproductionInvocation = Just (identityText invocation)
                        }
                finished <- db runtime (Right <$> Store.finishInvocation invocation (ranFinish result))
                case finished of
                  Left code -> pure (Left code)
                  Right () -> settle runtime row (if reproduced then Reproduced else NotReproduced) [(RecordReproduction, body)] id
  -- A finish that cannot be written answers with the database's code and the run's (both
  -- kept), and the invocation stays unfinished: the next advance settles it ('settleUnfinished').
  finishAndHalt invocation code = do
    finished <- db runtime (Right <$> Store.finishInvocation invocation (emptyFinish (commandEndingText CommandRunnerFailed)))
    case finished of
      Left c -> pure (Left (commandFailureCode (FinishNotRecorded c (CommandNotRun code))))
      Right () -> settle runtime row (SupervisorFailed code) [] id
  exitOf outcome =
    case outcome of
      Exited n -> Just n
      _ -> Nothing

-- Commands and records (C-P4.7-9) ---------------------------------------------------------

-- | A command's finish once it ran: how it ended, and its evidence.
ranFinish :: RunResult -> Store.Finish
ranFinish result =
  finishOf (commandEndingText (CommandRan (outcomeKind (resultOutcome result)))) result

{- | Why a command the Supervisor ran has no result. A program the runner
could not find is never a test result (DG-17 D-17.9); it is told apart here,
once, from the direct runner's refusal @executable-missing@.
-}
data CommandFailure
  = ProgramMissing
  | -- | any other refusal, an unknown result, or a step before the run that failed: its code
    CommandNotRun T.Text
  | {- | the run failed, and its finish could not be written either: the
    database's code, and the run's own failure, both kept. The invocation stays
    unfinished, so the next advance settles it ('settleUnfinished').
    -}
    FinishNotRecorded T.Text CommandFailure

-- | The failure's code; for an unrecorded finish, the database's code and then the run's.
commandFailureCode :: CommandFailure -> T.Text
commandFailureCode failure =
  case failure of
    ProgramMissing -> executableMissing
    CommandNotRun code -> code
    FinishNotRecorded code original -> code <> T.pack "-after-" <> commandFailureCode original

executableMissing :: T.Text
executableMissing =
  T.pack "executable-missing"

programMissing :: Either CommandFailure a -> Bool
programMissing result =
  case result of
    Left ProgramMissing -> True
    _ -> False

{- | A command the Supervisor runs in a workspace (command limits, the
verification profile), recorded as an invocation before it runs and finished
after. Left: the runner refused it or its result is unknown (finished
@runner-failed@).
-}
runCommand :: DatabaseRuntime -> Engine -> Store.TransactionRow -> Stage -> T.Text -> Workspace -> [T.Text] -> IO (Either CommandFailure RunResult)
runCommand runtime engine row stage what workspace argv = do
  invocation <- newIdentity
  started <-
    db runtime $ do
      Store.insertInvocation (invocationRow row invocation stage what (runnerName (engineRunner engine)) (T.pack "supervisor") argv)
      pure (Right ())
  case started of
    Left code -> pure (Left (CommandNotRun code))
    Right () -> do
      ran <- try (runnerRun (engineRunner engine) workspace ProfileVerify (roleLimits RoleCommand) argv [])
      let
        -- A finish that cannot be written is the failure (its code); the invocation stays
        -- unfinished and the next advance settles it ('settleUnfinished').
        failed failure = do
          finished <- db runtime (Right <$> Store.finishInvocation invocation (emptyFinish (commandEndingText CommandRunnerFailed)))
          pure (Left (either (`FinishNotRecorded` failure) (const failure) finished))
      case ran of
        Left (_ :: IOException) -> failed (CommandNotRun (T.pack "runner-exception"))
        Right (Left (RunnerRefused code))
          | code == executableMissing -> failed ProgramMissing
          | otherwise -> failed (CommandNotRun code)
        Right (Left (RunnerUncertain code)) -> failed (CommandNotRun code)
        Right (Right result) -> do
          finished <- db runtime (Right <$> Store.finishInvocation invocation (ranFinish result))
          pure (either (Left . CommandNotRun) (const (Right result)) finished)

-- | A command's run, with a failure as its code (where only the code is kept).
runCommandCode :: DatabaseRuntime -> Engine -> Store.TransactionRow -> Stage -> T.Text -> Workspace -> [T.Text] -> IO (Either T.Text RunResult)
runCommandCode runtime engine row stage what workspace argv =
  either (Left . commandFailureCode) Right <$> runCommand runtime engine row stage what workspace argv

-- | The body of the latest record of a kind.
latestRecord :: RecordKind -> [Store.RecordRow] -> Maybe T.Text
latestRecord kind records =
  case L.reverse [Store.recordRowBody r | r <- records, Store.recordRowKind r == kind] of
    body : _ -> Just body
    [] -> Nothing

-- | The task's title and what done looks like.
taskTexts :: DatabaseRuntime -> Store.TransactionRow -> IO (Either T.Text (T.Text, T.Text))
taskTexts runtime row = do
  task <- db runtime (fromMaybe (Left (T.pack "unknown-task")) <$> findTaskIn (Store.txRowTask row))
  pure ((\v -> (taskTitle v, taskAcceptance v)) <$> task)

-- | The Ticket, the discovery, the reproduction record and earlier feedback records.
gathered :: DatabaseRuntime -> Store.TransactionRow -> IO (Either T.Text ((T.Text, T.Text), Json, T.Text, [T.Text], [Store.RecordRow]))
gathered runtime row = do
  ticket <- taskTexts runtime row
  records <- db runtime (Right <$> Store.transactionRecords (Store.txRowId row))
  pure $ do
    t <- ticket
    rs <- records
    d <- maybe (Left (T.pack "discovery-missing")) Right (latestRecord RecordDiscovery rs >>= recordedDiscovery)
    reproduction <- maybe (Left (T.pack "reproduction-missing")) Right (latestRecord RecordReproduction rs)
    let
      feedback = [Store.recordRowBody r | r <- rs, Store.recordRowKind r `L.elem` [RecordBaseline, RecordFinding, RecordCandidateRejected]]
    Right (t, discoveryJson d, reproduction, feedback, rs)

-- Candidate (C-P4.7-9 S1) -----------------------------------------------------------------

{- | S1: the Planner's Contract and candidate tests, checked, then each test
run by the Supervisor at the basis with all the tests added and classified
('classifyTest'). See C-P4.7-9 S1 for every refusal.
-}
candidateStage :: DatabaseRuntime -> Engine -> Store.TransactionRow -> IO (Either T.Text TxInput)
candidateStage runtime engine row =
  case Store.txRowBasis row of
    Nothing -> settle runtime row (SupervisorFailed (T.pack "basis-missing")) [] id
    Just basis -> do
      g <- gathered runtime row
      -- R-P6.6-9: the kind is read before anything runs.
      kindRead <- workKindOf runtime row
      case (g, kindRead) of
        (Left code, _) -> settle runtime row (SupervisorFailed code) [] id
        (_, Left code) -> pure (Left code)
        (Right ((title, acceptance), discovery, reproduction, feedback, _), Right kind) -> do
          let
            context =
              renderJson $
                JObject
                  [ (T.pack "role", string (roleName Planner))
                  , (T.pack "stage", string (stageName StageCandidate))
                  , (T.pack "ticket", JObject [(T.pack "title", string title), (T.pack "what_done_looks_like", string acceptance)])
                  , (T.pack "basis", string basis)
                  , (T.pack "discovery", discovery)
                  , (T.pack "reproduction", JRaw reproduction)
                  , (T.pack "feedback", JArray (fmap JRaw feedback))
                  , (T.pack "answer", JObject [(T.pack "file", string (T.pack "result.json")), (T.pack "kind", string (T.pack "candidate"))])
                  ]
          invoked <- invokeRecorded runtime engine row Planner StageCandidate basis [] [] context
          case invoked of
            Left code -> pure (Left code)
            Right (Left input) -> settle runtime row input [] id
            Right (Right (AnswerCandidate c, entries, workspace, _)) -> examine kind basis (title, acceptance) c entries workspace
            Right (Right _) -> settle runtime row (RoleFailed (T.pack "answer-invalid wrong-stage")) [] id
 where
  examine kind basis (title, acceptance) c entries workspace = do
    cited <- citationsHold (workspaceTree workspace) entries (L.concatMap criterionCitations (candidateCriteria c))
    unusable <- traverse (unusablePath (workspaceTree workspace) entries . testPath) (candidateTests c)
    let
      candidateRecord = (RecordCandidate, candidateJson c)
      rejected code = settle runtime row (CandidateRejected code) [candidateRecord, (RecordCandidateRejected, record refusalSchema (Refusal code))] id
      paths = fmap testPath (candidateTests c)
    case () of
      _
        | not (L.all (quoteGrounded [title, acceptance] . criterionTicketQuote) (candidateCriteria c)) -> rejected (T.pack "criterion-not-grounded")
        | not cited -> rejected (T.pack "citation-outside-source")
        | not (L.all protectedPathValid paths) -> rejected (T.pack "test-path-unsupported")
        | L.or unusable || L.any (foldsOnto entries paths) paths -> rejected (T.pack "test-path-unusable")
        -- R-P6.6-1: a non-behavioural change's frozen tests are tests, never a program file brought in through the freeze.
        | policyNonBehavioural (workPolicy kind) && not (L.all ((== PathTests) . pathClassOf) paths) -> rejected (T.pack "test-path-not-test")
        | otherwise -> baseline kind basis c entries [candidateRecord]
  baseline kind basis c entries records = do
    runs <- traverse (baselineRun basis c) (candidateTests c)
    let
      missing = L.any programMissing runs
      outcomes = rights runs
    case () of
      _
        | missing || L.any (\(_, r, _) -> resultOutcome r == Exited 127) outcomes ->
            settle runtime row (VerificationInconclusive (haltCodeText (HaltFixed FixedVerificationEnvironmentMissing))) (records <> [(RecordBaseline, b) | (_, _, b) <- outcomes]) id
        | otherwise ->
            case sequenceA runs of
              Left failure -> settle runtime row (SupervisorFailed (commandFailureCode failure)) records id
              Right classified -> do
                let
                  bodies = records <> [(RecordBaseline, body) | (_, _, body) <- classified]
                  existingFailed =
                    L.or [cls == GreenCandidateFailed && unchangedAtBasis entries t | (t, (cls, _, _)) <- L.zip (candidateTests c) classified]
                  classes = [cls | (cls, _, _) <- classified]
                case () of
                  _
                    | existingFailed -> settle runtime row RegressionFailed bodies id
                    -- C-P6.6 G5 b: a refactor or a documentation change keeps behaviour; its tests are all green.
                    | policyTestFirst (workPolicy kind) == GreenOnly -> settle runtime row (CandidateCharacterized classes) bodies id
                    | otherwise -> settle runtime row (CandidateClassified classes) bodies id
  baselineRun basis c t = do
    ws <- workspaceAt engine row basis (testFiles c)
    case ws of
      Left code -> pure (Left (CommandNotRun code))
      Right (workspace, _) -> do
        ran <- runCommand runtime engine row StageCandidate (T.pack "baseline") workspace (testArgv t)
        pure $ do
          r <- ran
          let
            cls = classifyTest (testExpectation t) (testPath t) (testSignature t) (resultOutcome r) (decodeLenient (resultStdout r)) (decodeLenient (resultStderr r))
          Right (cls, r, baselineJson t cls (outcomeKind (resultOutcome r)) (tailOf (resultStdout r)) (tailOf (resultStderr r)))

{- | C-P4.R1 R-C2: a test path that, ignoring letter case, is (or passes
through) another spelling of a path of the basis or of another test — on a
case-insensitive disk the two would be one file.
-}
foldsOnto :: [TreeEntry] -> [T.Text] -> T.Text -> Bool
foldsOnto entries tests path =
  L.any clash (prefixes path)
 where
  spellings = Map.fromListWith (<>) [(T.toLower q, [q]) | q <- L.concatMap prefixes (fmap entryPath entries <> tests)]
  clash p = maybe False (L.any (/= p)) (Map.lookup (T.toLower p) spellings)
  prefixes p =
    let
      segments = T.splitOn (T.pack "/") p
    in
      [T.intercalate (T.pack "/") (L.take n segments) | n <- [1 .. L.length segments]]

-- | A test path that the basis already has as a link or a directory.
unusablePath :: FilePath -> [TreeEntry] -> T.Text -> IO Bool
unusablePath tree entries path =
  if L.any (\e -> entryPath e == path && entryMode e == ModeSymlink) entries
    then pure True
    else doesDirectoryExist (tree <> "/" <> T.unpack path)

-- Challenge before the freeze (C-P4.7-9 S2) ---------------------------------------------------

{- | S2: the challenger, read-only, on the basis with the candidate tests, given
the Ticket, the Contract, the discovery and the reproduction record — no
transcript. The Supervisor runs every mutant and demonstration itself;
'disposeFinding' decides from what it observed.
-}
challengeStage :: DatabaseRuntime -> Engine -> Store.TransactionRow -> IO (Either T.Text TxInput)
challengeStage runtime engine row =
  case Store.txRowBasis row of
    Nothing -> settle runtime row (SupervisorFailed (T.pack "basis-missing")) [] id
    Just basis -> do
      g <- gathered runtime row
      case g of
        Left code -> settle runtime row (SupervisorFailed code) [] id
        Right ((title, acceptance), discovery, reproduction, _, rs) ->
          case latestRecord RecordCandidate rs >>= recordedCandidate of
            Nothing -> settle runtime row (SupervisorFailed (T.pack "candidate-missing")) [] id
            Just c -> do
              let
                context =
                  renderJson $
                    JObject
                      [ (T.pack "role", string (roleName Challenger))
                      , (T.pack "stage", string (stageName StageChallengePre))
                      , (T.pack "ticket", JObject [(T.pack "title", string title), (T.pack "what_done_looks_like", string acceptance)])
                      , (T.pack "basis", string basis)
                      , (T.pack "contract", candidateJson c)
                      , (T.pack "discovery", discovery)
                      , (T.pack "reproduction", JRaw reproduction)
                      , (T.pack "answer", JObject [(T.pack "file", string (T.pack "result.json")), (T.pack "kind", string (T.pack "challenge"))])
                      ]
              invoked <- invokeRecorded runtime engine row Challenger StageChallengePre basis (testFiles c) [] context
              case invoked of
                Left code -> pure (Left code)
                Right (Left input) -> settle runtime row input [] id
                Right (Right (AnswerChallenge ch, _, _, _)) -> dispose basis c (challengeFindings ch)
                Right (Right _) -> settle runtime row (RoleFailed (T.pack "answer-invalid wrong-stage")) [] id
 where
  dispose basis c findings = do
    judged <- traverse (judge basis c) findings
    case sequenceA judged of
      Left code -> settle runtime row (SupervisorFailed code) [] id
      Right results ->
        settle runtime row (ChallengeDisposed (fmap fst results)) [(RecordFinding, body) | (_, body) <- results] id
  judge basis c f = do
    run <- mutantRun basis c f
    pure $ do
      r <- run
      let
        grounded = findingRequirement f `L.elem` fmap criterionId (candidateCriteria c)
        disposition = disposeFinding grounded r (findingHint f)
      Right (disposition, findingJson f grounded r disposition)
  mutantRun basis c f
    | L.null (findingMutant f) = pure (Right NoMutant)
    | L.any ((`L.notElem` candidateAllowedPaths c) . filePath) (findingMutant f) = pure (Right MutantOutsideScope)
    | otherwise = do
        let
          mutant = [(filePath m, TE.encodeUtf8 (fileText m)) | m <- findingMutant f]
        ws <- workspaceAt engine row basis (testFiles c <> mutant)
        case ws of
          Left code -> pure (Left code)
          Right (workspace, _) -> do
            runs <- traverse (runCommandCode runtime engine row StageChallengePre (T.pack "mutant") workspace . testArgv) (candidateTests c)
            case sequenceA runs of
              Left code -> pure (Left code)
              Right results
                | L.any ((/= Exited 0) . resultOutcome) results -> pure (Right MutantKilled)
                | otherwise ->
                    case findingDemonstration f of
                      Nothing -> pure (Right (MutantSurvived False))
                      Just demo -> do
                        shown <- runCommandCode runtime engine row StageChallengePre (T.pack "demonstration") workspace (checkArgv demo)
                        pure $ do
                          r <- shown
                          Right (MutantSurvived (reproduces demo (resultOutcome r) (decodeLenient (resultStdout r)) (decodeLenient (resultStderr r))))

-- The freeze (C-P4.7-9 S3) -----------------------------------------------------------------

{- | S3: the Supervisor commits exactly the candidate tests on the work branch
on top of the basis (its identity, the basis's time plus one second, so a
retry makes the same commit), moves the branch from the basis by
compare-and-swap, and records the Contract and its digest. C-P4.R1 R-F1: the
commit is made first; a branch already at exactly that commit is an earlier
move whose step was not recorded, and the step is recorded; any other commit
is @branch-moved@.
-}
freezeStage :: DatabaseRuntime -> Store.TransactionRow -> IO (Either T.Text TxInput)
freezeStage runtime row = do
  records <- db runtime (Right <$> Store.transactionRecords (Store.txRowId row))
  let
    folder = T.unpack (Store.txRowFolder row)
    candidate = either (const Nothing) (latestRecord RecordCandidate >=> recordedCandidate) records
  case (Store.txRowBasis row, Store.txRowBranch row, candidate) of
    (Just basis, Just branch, Just c)
      | not (L.all (protectedPathValid . testPath) (candidateTests c)) -> settle runtime row (SupervisorFailed (T.pack "test-path-unsupported")) [] id
      | otherwise -> do
          head' <- branchHead folder branch
          time <- commitTime folder basis
          case (head', time) of
            (Left code, _) -> settle runtime row (SupervisorFailed code) [] id
            (Right Nothing, _) -> settle runtime row (SupervisorFailed (T.pack "branch-missing")) [] id
            (_, Left code) -> settle runtime row (SupervisorFailed code) [] id
            (Right (Just h), Right t) -> do
              let
                changes = [Change (testPath x) (Just (ModeFile, TE.encodeUtf8 (testContent x))) | x <- candidateTests c]
                message =
                  T.pack "Lockstep: frozen tests\n\nLockstep-Work-Order: "
                    <> identityText (Store.txRowWorkOrder row)
                    <> T.pack "\nLockstep-Transaction: "
                    <> identityText (Store.txRowId row)
                    <> T.pack "\n"
              committed <- commitChanges folder basis changes (CommitMeta message (t + 1))
              case committed of
                Left code -> settle runtime row (SupervisorFailed code) [] id
                Right freeze
                  | h == basis -> do
                      moved <- advanceBranch folder branch basis freeze
                      case moved of
                        Left code -> settle runtime row (SupervisorFailed code) [] id
                        Right () -> frozen basis branch freeze c
                  | h == freeze -> frozen basis branch freeze c
                  | otherwise -> settle runtime row (SupervisorFailed (T.pack "branch-moved")) [] id
    _ -> settle runtime row (SupervisorFailed (T.pack "candidate-missing")) [] id
 where
  frozen basis branch freeze c = do
    let
      contract = frozenContract basis freeze c
      digest = sha256Hex (TE.encodeUtf8 (renderJson contract))
    settle
      runtime
      row
      TestsFrozen
      [(RecordContract, contract), (RecordFreeze, record freezeSchema (FreezeRecord freeze branch digest))]
      (\r -> r {Store.txRowFreeze = Just freeze, Store.txRowContract = Just digest})

-- The implementer (C-P4.10-14 I1) ---------------------------------------------------------

{- | I1: one Implementer invocation on a Git-free snapshot of the freeze commit
(the protected tests mounted read-only by the container runner), then the
Supervisor's own comparison: refused, as one attempt, for a link, a special
file or a @.git@ (C-P4.4 G5), a change outside the allowed implementation
paths (@change-outside-scope@), any change to a protected test
(@protected-test-changed@), or no change at all (@no-change@). Otherwise the
Supervisor writes the candidate commit (its identity; on no branch) on top of
the freeze commit.
-}
implementStage :: DatabaseRuntime -> Engine -> Store.TransactionRow -> IO (Either T.Text TxInput)
implementStage runtime engine row = do
  records <- db runtime (Right <$> Store.transactionRecords (Store.txRowId row))
  ticket <- taskTexts runtime row
  case (records, ticket, Store.txRowFreeze row) of
    (Left code, _, _) -> pure (Left code)
    (_, Left code, _) -> settle runtime row (SupervisorFailed code) [] id
    (_, _, Nothing) -> settle runtime row (SupervisorFailed (T.pack "freeze-missing")) [] id
    (Right rs, Right (title, acceptance), Just freeze) ->
      case latestRecord RecordCandidate rs >>= recordedCandidate of
        Nothing -> settle runtime row (SupervisorFailed (T.pack "candidate-missing")) [] id
        Just c -> do
          let
            protected = fmap testPath (candidateTests c)
            feedback = [Store.recordRowBody r | r <- rs, Store.recordRowKind r `L.elem` [RecordImplementationRefused, RecordVerification, RecordPostFinding, RecordReview]]
            context =
              renderJson $
                JObject
                  [ (T.pack "role", string (roleName Implementer))
                  , (T.pack "stage", string (stageName StageImplement))
                  , (T.pack "ticket", JObject [(T.pack "title", string title), (T.pack "what_done_looks_like", string acceptance)])
                  , (T.pack "contract", JRaw (fromMaybe (T.pack "null") (latestRecord RecordContract rs)))
                  , (T.pack "allowed_paths", strings (candidateAllowedPaths c))
                  , (T.pack "protected_tests", strings protected)
                  , (T.pack "feedback", JArray (fmap JRaw feedback))
                  , (T.pack "answer", JObject [(T.pack "file", string (T.pack "result.json")), (T.pack "kind", string (T.pack "implementation"))])
                  ]
          invoked <- invokeRecorded runtime engine row Implementer StageImplement freeze [] protected context
          case invoked of
            Left code -> pure (Left code)
            Right (Left input) -> settle runtime row input [] id
            Right (Right (AnswerImplementation i, entries, workspace, invocation)) -> do
              found <- snapshotChanges entries (workspaceTree workspace)
              let
                refused code paths = settle runtime row (ImplementationRefused code) [(RecordImplementationRefused, record implementationRefusedSchema (Records.ImplementationRefused code paths (identityText invocation)))] id
              case found of
                Left code -> refused code []
                Right changes
                  | L.null changes -> refused (T.pack "no-change") []
                  | L.any ((`L.elem` protected) . changePath) changes -> refused (haltCodeText (HaltFixed FixedProtectedTestChanged)) (L.filter (`L.elem` protected) (fmap changePath changes))
                  | L.any ((`L.notElem` candidateAllowedPaths c) . changePath) changes -> refused (T.pack "change-outside-scope") (L.filter (`L.notElem` candidateAllowedPaths c) (fmap changePath changes))
                  | otherwise -> do
                      time <- commitTime (T.unpack (Store.txRowFolder row)) freeze
                      case time of
                        Left code -> settle runtime row (SupervisorFailed code) [] id
                        Right t -> do
                          let
                            attempt = Store.txRowAttempts row + 1
                            message =
                              T.pack "Fix: "
                                <> title
                                <> T.pack "\n\nLockstep-Work-Order: "
                                <> identityText (Store.txRowWorkOrder row)
                                <> T.pack "\nLockstep-Contract: "
                                <> fromMaybe T.empty (Store.txRowContract row)
                                <> T.pack "\nLockstep-Attempt: "
                                <> T.pack (show attempt)
                                <> T.pack "\n"
                          committed <- commitChanges (T.unpack (Store.txRowFolder row)) freeze changes (CommitMeta message (t + toInteger attempt))
                          case committed of
                            Left code -> refused code []
                            Right candidate ->
                              settle
                                runtime
                                row
                                Implemented
                                [
                                  ( RecordImplementation
                                  , record implementationSchema (ImplementationRecord (implementationSummary i) (fmap changePath changes) candidate (toInteger attempt) (identityText invocation))
                                  )
                                ]
                                (\r -> r {Store.txRowCandidate = Just candidate})
            Right (Right _) -> settle runtime row (RoleFailed (T.pack "answer-invalid wrong-stage")) [] id

-- Verification (C-P4.10-14 V1) -------------------------------------------------------------

{- | V1: the exact candidate commit, on a fresh snapshot: every protected test's
bytes there must be its frozen bytes (@protected-test-changed@ otherwise);
then every verification command and every frozen test runs. All pass →
passed. A program that is not there → @verification-environment-missing@; a
run that did not end normally → @verification-run-failed@ (both halt); any
other failure → failed (another attempt, if one is left).
-}
verifyStage :: DatabaseRuntime -> Engine -> Store.TransactionRow -> IO (Either T.Text TxInput)
verifyStage runtime engine row = do
  records <- db runtime (Right <$> Store.transactionRecords (Store.txRowId row))
  case (records, Store.txRowCandidate row) of
    (Left code, _) -> pure (Left code)
    (_, Nothing) -> settle runtime row (SupervisorFailed (T.pack "candidate-commit-missing")) [] id
    (Right rs, Just candidate) ->
      case latestRecord RecordCandidate rs >>= recordedCandidate of
        Nothing -> settle runtime row (SupervisorFailed (T.pack "candidate-missing")) [] id
        Just c -> do
          ws <- workspaceAt engine row candidate []
          case ws of
            Left code -> settle runtime row (SupervisorFailed code) [] id
            Right (workspace, entries)
              | not (L.all (unchangedAtBasis entries) (candidateTests c)) ->
                  settle runtime row (VerificationInconclusive (haltCodeText (HaltFixed FixedProtectedTestChanged))) [] id
              | otherwise -> do
                  let
                    commands = candidateVerification c <> fmap testArgv (candidateTests c)
                  runs <- traverse (\argv -> fmap ((,) argv) <$> runCommand runtime engine row StageVerify (T.pack "verification") workspace argv) commands
                  let
                    missing = L.any programMissing runs
                    results = rights runs
                    bodies = [(RecordVerification, record verificationSchema (VerificationRun argv (outcomeKind (resultOutcome r)) (exitOf (resultOutcome r)) (tailOf (resultStdout r)) (tailOf (resultStderr r)))) | (argv, r) <- results]
                    summary passed = (RecordVerificationSummary, record verificationSummarySchema (VerificationSummary candidate passed))
                  case () of
                    _
                      | missing || L.any ((== Exited 127) . resultOutcome . snd) results ->
                          settle runtime row (VerificationInconclusive (haltCodeText (HaltFixed FixedVerificationEnvironmentMissing))) (bodies <> [summary False]) id
                      | L.any isLeft runs || not (L.all (exited . resultOutcome . snd) results) ->
                          settle runtime row (VerificationInconclusive (haltCodeText (HaltFixed FixedVerificationRunFailed))) (bodies <> [summary False]) id
                      | L.all ((== Exited 0) . resultOutcome . snd) results ->
                          settle runtime row VerificationPassed (bodies <> [summary True]) id
                      | otherwise -> settle runtime row VerificationFailed (bodies <> [summary False]) id
 where
  exited outcome =
    case outcome of
      Exited _ -> True
      _ -> False
  exitOf outcome =
    case outcome of
      Exited n -> Just (toInteger n)
      _ -> Nothing

-- Challenge after the implementation (C-P4.10-14 C1) ----------------------------------------

{- | C1: the challenger again, read-only, on the exact candidate commit, given
the Ticket, the Contract, the change (paths and their new bytes) and the
verification results — never the Implementer's words. A finding's test is
added by the Supervisor to a fresh copy of the candidate and run: failing
with its signature is an observed counterexample. 'disposeFinding' decides
(a counterexample that does not appear is DISPROVED).
-}
challengePostStage :: DatabaseRuntime -> Engine -> Store.TransactionRow -> IO (Either T.Text TxInput)
challengePostStage runtime engine row = do
  records <- db runtime (Right <$> Store.transactionRecords (Store.txRowId row))
  ticket <- taskTexts runtime row
  case (records, ticket, Store.txRowCandidate row, Store.txRowFreeze row) of
    (Left code, _, _, _) -> pure (Left code)
    (_, Left code, _, _) -> settle runtime row (SupervisorFailed code) [] id
    (Right rs, Right (title, acceptance), Just candidate, Just _) ->
      case latestRecord RecordCandidate rs >>= recordedCandidate of
        Nothing -> settle runtime row (SupervisorFailed (T.pack "candidate-missing")) [] id
        Just c -> do
          let
            context =
              renderJson $
                JObject
                  [ (T.pack "role", string (roleName Challenger))
                  , (T.pack "stage", string (stageName StageChallengePost))
                  , (T.pack "ticket", JObject [(T.pack "title", string title), (T.pack "what_done_looks_like", string acceptance)])
                  , (T.pack "contract", JRaw (fromMaybe (T.pack "null") (latestRecord RecordContract rs)))
                  , (T.pack "candidate", string candidate)
                  , (T.pack "verification", JArray (fmap JRaw [Store.recordRowBody r | r <- rs, Store.recordRowKind r == RecordVerification]))
                  , (T.pack "answer", JObject [(T.pack "file", string (T.pack "result.json")), (T.pack "kind", string (T.pack "challenge"))])
                  ]
          invoked <- invokeRecorded runtime engine row Challenger StageChallengePost candidate [] [] context
          case invoked of
            Left code -> pure (Left code)
            Right (Left input) -> settle runtime row input [] id
            Right (Right (AnswerChallenge ch, entries, _, _)) -> do
              judged <- traverse (judge candidate c entries) (challengeFindings ch)
              case sequenceA judged of
                Left code -> settle runtime row (SupervisorFailed code) [] id
                Right results -> settle runtime row (ChallengeDisposed (fmap fst results)) [(RecordPostFinding, body) | (_, body) <- results] id
            Right (Right _) -> settle runtime row (RoleFailed (T.pack "answer-invalid wrong-stage")) [] id
    _ -> settle runtime row (SupervisorFailed (T.pack "candidate-commit-missing")) [] id
 where
  judge candidate c entries f = do
    let
      grounded = findingRequirement f `L.elem` fmap criterionId (candidateCriteria c)
    run <-
      case findingTest f of
        Nothing -> pure (Right NoMutant)
        Just (file, check)
          | filePath file `L.elem` fmap entryPath entries || filePath file `L.elem` candidateAllowedPaths c -> pure (Right MutantOutsideScope)
          | otherwise -> do
              ws <- workspaceAt engine row candidate [(filePath file, TE.encodeUtf8 (fileText file))]
              case ws of
                Left code -> pure (Left code)
                Right (workspace, _) -> do
                  ran <- runCommandCode runtime engine row StageChallengePost (T.pack "counterexample") workspace (checkArgv check)
                  pure $ do
                    r <- ran
                    Right $
                      if reproduces check (resultOutcome r) (decodeLenient (resultStdout r)) (decodeLenient (resultStderr r))
                        then MutantSurvived True
                        else MutantKilled
    pure $ do
      r <- run
      let
        disposition = disposeFinding grounded r (findingHint f)
      Right (disposition, findingJson f grounded r disposition)

-- Review (C-P4.10-14 R1) ------------------------------------------------------------------------

{- | R1: an independent Reviewer, read-only, on the exact candidate commit, given
the Ticket, the Contract, the change, the verification results and every
finding — not the Implementer's words. Its verdict decides; its words are
recorded. It cannot change anything (read-only profile; the Supervisor
compares nothing it could have written, because the candidate commit is
already fixed).
-}
reviewStage :: DatabaseRuntime -> Engine -> Store.TransactionRow -> IO (Either T.Text TxInput)
reviewStage runtime engine row = do
  records <- db runtime (Right <$> Store.transactionRecords (Store.txRowId row))
  ticket <- taskTexts runtime row
  case (records, ticket, Store.txRowCandidate row) of
    (Left code, _, _) -> pure (Left code)
    (_, Left code, _) -> settle runtime row (SupervisorFailed code) [] id
    (_, _, Nothing) -> settle runtime row (SupervisorFailed (T.pack "candidate-commit-missing")) [] id
    (Right rs, Right (title, acceptance), Just candidate) -> do
      scope <- changeScope (Store.txRowFolder row) (Store.txRowBasis row) candidate
      case scope of
        Left code -> settle runtime row (SupervisorFailed code) [] id
        Right (changed, tree) -> do
          let
            kinds = [RecordVerification, RecordVerificationSummary, RecordFinding, RecordPostFinding]
            context =
              renderJson $
                JObject
                  [ (T.pack "role", string (roleName Reviewer))
                  , (T.pack "stage", string (stageName StageReview))
                  , (T.pack "ticket", JObject [(T.pack "title", string title), (T.pack "what_done_looks_like", string acceptance)])
                  , (T.pack "contract", JRaw (fromMaybe (T.pack "null") (latestRecord RecordContract rs)))
                  , (T.pack "candidate", string candidate)
                  , (T.pack "freeze", string (fromMaybe T.empty (Store.txRowFreeze row)))
                  , -- S3: every file the change touches, tests included; the Reviewer reads them all.
                    (T.pack "change", JObject [(T.pack "basis", string (fromMaybe T.empty (Store.txRowBasis row))), (T.pack "files", strings changed)])
                  , (T.pack "evidence", JArray [JObject [(T.pack "kind", string (recordKindText (Store.recordRowKind r))), (T.pack "body", JRaw (Store.recordRowBody r))] | r <- rs, Store.recordRowKind r `L.elem` kinds])
                  , (T.pack "answer", JObject [(T.pack "file", string (T.pack "result.json")), (T.pack "kind", string (T.pack "review"))])
                  ]
          invoked <- invokeRecorded runtime engine row Reviewer StageReview candidate [] [] context
          case invoked of
            Left code -> pure (Left code)
            Right (Left input) -> settle runtime row input [] id
            Right (Right (AnswerReview r, _, _, invocation)) -> do
              stored <- db runtime (Right . L.find ((== invocation) . Store.invocationRowId) <$> Store.transactionInvocations (Store.txRowId row))
              case stored of
                Left code -> pure (Left code)
                Right found -> do
                  let
                    -- A provider-backed Reviewer must say what it read; the scripted test double need not.
                    required = maybe True ((/= T.pack "scripted") . Store.invocationRowAdapter) found
                    inspected = found >>= Store.invocationRowAnswer >>= fromRight Nothing . Roles.reviewInspected . TE.encodeUtf8
                    gap =
                      case reviewVerdict r of
                        Approve -> reviewScopeGap required changed tree inspected
                        _ -> Nothing
                    (verdict, reasons) =
                      case gap of
                        -- Within the answer's own limits: at most 20 reasons of at most 4000 characters.
                        Just g -> (NeedsHuman, L.take 19 (reviewReasons r) <> [T.take 4000 (T.pack "Lockstep: " <> g)])
                        Nothing -> (reviewVerdict r, reviewReasons r)
                    input =
                      case verdict of
                        Approve -> ReviewApproved
                        Reject -> ReviewRejected
                        NeedsHuman -> ReviewNeedsHuman
                  settle runtime row input [(RecordReview, record reviewSchema (ReviewRecord candidate verdict reasons (Just (identityText invocation))))] id
            Right (Right _) -> settle runtime row (RoleFailed (T.pack "answer-invalid wrong-stage")) [] id

{- | S3: the files the change touches from the basis to the candidate (added,
changed in bytes or mode, removed), and the files of the candidate tree.
-}
changeScope :: T.Text -> Maybe T.Text -> T.Text -> IO (Either T.Text ([T.Text], [T.Text]))
changeScope folder basis candidate =
  case basis of
    Nothing -> pure (Left (T.pack "basis-missing"))
    Just b -> do
      before <- treeEntries (T.unpack folder) b
      after <- treeEntries (T.unpack folder) candidate
      pure $ do
        (bs, _) <- before
        (as, _) <- after
        let
          keyed e = (entryPath e, entryBlob e <> T.pack " " <> treeModeText (entryMode e))
        Right (changedPaths (fmap keyed bs) (fmap keyed as), fmap entryPath as)

-- Acceptance (C-P4.10-14 A1) ------------------------------------------------------------------------

{- | A1: the Supervisor accepts only the exact commit that passed verification
and review in this attempt, with no confirmed or human-needing finding left
for it, the Engineer still owning the repository, and the work branch still
at the freeze commit; then it moves the branch to the candidate commit by
compare-and-swap. Anything else halts with its reason; nothing is pushed.
-}
acceptStage :: DatabaseRuntime -> Store.TransactionRow -> IO (Either T.Text TxInput)
acceptStage runtime row = do
  -- C-P6.7 V4: every accepted fix this one was built on must still count, or its basis is stale.
  stale <- db runtime (Right <$> staleBasis (Store.txRowId row))
  case stale of
    Left code -> pure (Left code)
    Right True -> settle runtime row (Invalidated (T.pack "basis-stale")) [] id
    Right False -> acceptChecked runtime row

-- | R-P6.7-9: whether a fix this one was built on is not yet the person's Done.
ancestorsNotDone :: TransactionId -> O.Orville Bool
ancestorsNotDone tx = do
  bases <- Dispatches.fixBasesOf tx
  L.or <$> traverse (fmap ((/= Just Done) . fmap Store.txRowState) . Store.findTransaction . Dispatches.fixBaseAncestor) bases

-- | Whether a recorded ancestor of the fix no longer counts (not accepted or done, or invalidated).
staleBasis :: TransactionId -> O.Orville Bool
staleBasis tx = do
  bases <- Dispatches.fixBasesOf tx
  L.or
    <$> traverse
      ( \b -> do
          ancestor <- Store.findTransaction (Dispatches.fixBaseAncestor b)
          invalid <- invalidationOf (Dispatches.fixBaseAncestor b)
          pure $
            case fmap Store.txRowState ancestor of
              Just Accepted -> isJust invalid
              Just Done -> False
              _ -> True
      )
      bases

acceptChecked :: DatabaseRuntime -> Store.TransactionRow -> IO (Either T.Text TxInput)
acceptChecked runtime row = do
  records <- db runtime (Right <$> Store.transactionRecords (Store.txRowId row))
  owned <-
    db runtime $ do
      facts <- Store.admissionFacts (Store.txRowWorkOrder row)
      case facts of
        Nothing -> pure (Left (T.pack "not-admitted"))
        Just f -> fmap Right (ownershipHolds (Store.factRepository f) (Store.factEngineer f) (T.unpack (Store.txRowFolder row)))
  case (records, owned, Store.txRowCandidate row, Store.txRowFreeze row, Store.txRowBranch row) of
    (Left code, _, _, _, _) -> pure (Left code)
    (_, Left code, _, _, _) -> pure (Left code)
    (_, Right (Left code), _, _, _) -> settle runtime row (SupervisorFailed code) [] id
    (Right rs, Right (Right ()), Just candidate, Just freeze, Just branch) -> do
      let
        verified = latestRecord RecordVerificationSummary rs
        reviewed = latestRecord RecordReview rs
        -- Read through the records' own schemas: the latest verification passed on this commit, and the latest review approved it.
        -- A latest record that does not read back is its own halt, never taken for "not passed" or "not approved".
        passedOn = L.any (\s -> summaryPassed s && summaryCommit s == candidate)
        approvedOn = L.any (\r -> Records.reviewVerdict r == Approve && Records.reviewCommit r == candidate)
      case (traverse (decodeText verificationSummarySchema) verified, traverse (decodeText reviewSchema) reviewed) of
        (Left _, _) -> settle runtime row (SupervisorFailed (T.pack "verification-record-unreadable")) [] id
        (_, Left _) -> settle runtime row (SupervisorFailed (T.pack "review-record-unreadable")) [] id
        (Right summary, Right review)
          | not (passedOn summary) -> settle runtime row (SupervisorFailed (T.pack "verification-not-passed")) [] id
          | not (approvedOn review) -> settle runtime row (SupervisorFailed (T.pack "review-not-approved")) [] id
          | otherwise -> do
              -- C-P6.6 G5 c: a documentation change is accepted only when its implementation changed documentation alone.
              kind <- workKindOf runtime row
              behaviour <-
                case kind of
                  Right k
                    -- R-P6.6-1: judged from the basis, so nothing comes in through the freeze; the frozen tests are at test paths.
                    | policyNonBehavioural (workPolicy k) ->
                        fmap (\(changed, _) -> if L.all (\p -> pathClassOf p `L.elem` [PathDocs, PathTests]) changed then Nothing else Just (T.pack "behaviour-in-documentation"))
                          <$> changeScope (Store.txRowFolder row) (Store.txRowBasis row) candidate
                  Right _ -> pure (Right Nothing)
                  Left code -> pure (Left code)
              moved <-
                case behaviour of
                  Left code -> pure (Left code)
                  Right (Just code) -> pure (Left code)
                  Right Nothing -> advanceBranch (T.unpack (Store.txRowFolder row)) branch freeze candidate
              case moved of
                Left code -> settle runtime row (SupervisorFailed code) [] id
                Right () -> do
                  -- R-P6.7-2: under the row lock, the fix and everything it was built on must still count.
                  let
                    stillValid = do
                      invalid <- invalidationOf (Store.txRowId row)
                      stale <- staleBasis (Store.txRowId row)
                      pure (invalid <|> (if stale then Just (T.pack "basis-stale") else Nothing))
                  accepted <-
                    applyInputGuarded
                      runtime
                      (Store.txRowId row)
                      (Store.txRowRevision row)
                      Supervisor
                      CommitAccepted
                      [(RecordAcceptance, record acceptanceSchema (AcceptanceRecord candidate branch freeze))]
                      (\r -> r {Store.txRowAccepted = Just candidate})
                      (pure ())
                      stillValid
                  case accepted of
                    Right _ -> pure (Right CommitAccepted)
                    -- The work branch already points at the candidate; that ref stays, and the fix is not accepted.
                    Left code
                      | code `L.elem` stopOnlyCodes -> settle runtime row (Invalidated code) [] id
                      | otherwise -> pure (Left code)
    _ -> settle runtime row (SupervisorFailed (T.pack "acceptance-inputs-missing")) [] id

-- Halts (E3) ---------------------------------------------------------------------------

{- | The open decision request for a halt, made once per halt record (its key
comes from the transaction and the record's sequence, so it is made again
with the same key and identity if a previous attempt was cut short).
-}
ensureRequest :: DatabaseRuntime -> Store.TransactionRow -> Stage -> T.Text -> IO (Either T.Text StoredRequest)
ensureRequest runtime row stage code = do
  records <- db runtime (Right <$> Store.transactionRecords (Store.txRowId row))
  case records of
    Left c -> pure (Left c)
    Right rs ->
      case haltKey row rs of
        Left c -> pure (Left c)
        Right (key, h) -> do
          opened <-
            openRequestAbout
              runtime
              key
              SenderSupervisor
              (Store.txRowWorkOrder row)
              RequestDetails
                { detailsEngineer = Store.txRowEngineer row
                , detailsContract = Store.txRowContract row
                , detailsChoices = Just (haltChoices stage code)
                , detailsQuestion = haltQuestion stage code
                , detailsEvidence = T.pack "Transaction " <> identityText (Store.txRowId row) <> T.pack ", record " <> T.pack (show (Store.recordRowSequence h)) <> T.pack ": " <> code
                , detailsAuthority = T.pack "Whether Lockstep tries this step again, accepts it as it is, or stops this bug fix."
                }
          case opened of
            Left _ -> pure (Left (T.pack "database-unavailable"))
            Right (Left c) -> pure (Left c)
            Right (Right request) ->
              -- Update 2 R6.3: any older request about this fix still open is superseded by this halt (kept, withdrawn).
              case parseIdentity (storedRequestId request) of
                Nothing -> pure (Right request)
                Just kept -> (request <$) <$> db runtime (Right <$> withdrawOpenIn (Store.txRowWorkOrder row) (Just kept) (Just (haltKeyPrefix row)) (WithdrawnSuperseded code))

-- | The key of the request for the latest halt record, and that record.
haltKey :: Store.TransactionRow -> [Store.RecordRow] -> Either T.Text (IdempotencyKey, Store.RecordRow)
haltKey row rs =
  case L.reverse [r | r <- rs, Store.recordRowKind r == RecordHalt] of
    [] -> Left (T.pack "halt-record-missing")
    h : _ ->
      either
        (const (Left (T.pack "halt-key-invalid")))
        (\key -> Right (key, h))
        (mkIdempotencyKey (haltKeyPrefix row <> T.pack (show (Store.recordRowSequence h))))

-- | The start of the key of every halt request of this transaction.
haltKeyPrefix :: Store.TransactionRow -> T.Text
haltKeyPrefix row =
  T.pack "halt-" <> T.filter (/= '-') (identityText (Store.txRowId row)) <> T.pack "-"

{- | C-P4.16: the request for a halted transaction's current halt, as it
stands (open or answered); Nothing when the transaction is not halted or
the request is not opened yet. Reads only.
-}
haltRequest :: DatabaseRuntime -> TransactionId -> IO (Either NotReadyReason (Maybe StoredRequest))
haltRequest runtime txId =
  whenReady runtime $ do
    found <- withDatabase runtime $ do
      row <- Store.findTransaction txId
      records <- Store.transactionRecords txId
      pure ((,) records <$> row)
    case found of
      Left reason -> pure (Left reason)
      Right (Just (rs, row))
        | Halted _ _ <- Store.txRowState row
        , Right (key, _) <- haltKey row rs ->
            requestByKey runtime key
      Right _ -> pure (Right Nothing)

{- | C-P4.15 H1: a person's binding answer to the current halt's own request
and the input it gives. Only an answered request carries one; C-P4.3 lets
only a person answer, once, at the request's revision.
-}
resumeOf :: StoredRequest -> Maybe (StoredRequest, T.Text, TxInput)
resumeOf request =
  case (T.unpack (storedState request), T.unpack <$> storedAnswer request) of
    ("answered", Just "retry") -> Just (request, T.pack "retry", HumanRetry)
    ("answered", Just "stop") -> Just (request, T.pack "stop", HumanStop)
    ("answered", Just "accept-non-reproduction") -> Just (request, T.pack "accept-non-reproduction", HumanAcceptNonReproduction)
    ("answered", Just "replan") -> Just (request, T.pack "replan", HumanReplan)
    _ -> Nothing

-- | The halt's question; S2: it names what each offered choice executes.
haltQuestion :: Stage -> T.Text -> T.Text
haltQuestion stage code =
  T.pack "Lockstep stopped this bug fix at the "
    <> stageName stage
    <> T.pack " step ("
    <> code
    <> T.pack "). What should happen next? "
    <> choicesExplained
 where
  choices = haltChoices stage code
  choicesExplained
    | T.pack "retry" `L.elem` choices = retryOperation stage
    | T.pack "replan" `L.elem` choices =
        T.pack "The reproduction did not show the bug; running the same command again would not change that. "
          <> T.pack "Replan runs the Planner's search for the cause again; going on without reproducing it still needs tests that fail because of the bug."
    | otherwise = T.pack "Running this step again could not change the outcome, so only stopping is offered."
