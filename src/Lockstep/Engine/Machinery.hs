{- | What the Supervisor ("Lockstep.Engine") does outside the database: the
VMs it holds, the workspaces it restores and collects, the checks it runs and
the role invocations it makes. 'liveMachinery' is the real one (the launcher's
VMs, the provider container's exchange); tests give the engine their own,
deterministic one, so every rule of the Supervisor runs the same either way.
-}
module Lockstep.Engine.Machinery
  ( Place (..)
  , Settle (..)
  , RoleEnding (..)
  , RoleResult (..)
  , Ended (..)
  , Checkpoint (..)
  , Machinery (..)
  , liveMachinery
  , Deadlines (..)
  , liveDeadlines
  , invokeWith
  , ToolPlace (..)
  , invokeLive
  , converseLive
  , CommitView (..)
  , endingOf
  , placeAccounts
  , roleAccount
  , confirmProviderEnded
  , recoveredUsage
  ) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (modifyMVar_, newMVar, readMVar)
import Control.Exception (onException)
import Control.Monad (mfilter, unless)
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Text qualified as T
import Flipstone.Prelude
import GHC.Clock (getMonotonicTimeNSec)
import System.IO (FilePath, Handle)
import Text.Show (show)
import UnliftIO.Async qualified as Async

import Lockstep.Effects.CommitView (CommitView (..), viewTool)
import Lockstep.Effects.Process (RunResult)
import Lockstep.Effects.Provider
  ( Ending (..)
  , Exchange (..)
  , HostOutcome (..)
  , RoleRequest (..)
  , Stream (..)
  , ToolCall (..)
  , answerToolCall
  , cancelInvocation
  , endingConfirmed
  , endingCost
  , endingUsage
  , invocationEnding
  , invocationStarted
  , pendingToolCalls
  , prepareRun
  , readStream
  )
import Lockstep.Effects.Runtimes (requestRuntimes, runtimeState)
import Lockstep.Effects.Vm
  ( Account (..)
  , ArtifactFailure
  , VmAllocation
  , VmName
  , VmSpec (..)
  , VmsAnswer (..)
  , Workspace (..)
  , cancelToolCall
  , cleanWorkspace
  , collectWorkspace
  , developmentSpec
  , developmentVm
  , fetchFile
  , generatedOutputs
  , programsIn
  , requestVms
  , restoreWorkspace
  , runCheck
  , settleAccounts
  , toolCall
  , verifierSpec
  , verifierVm
  , vmInstance
  , vmNameText
  , vmStarted
  , vmsAnswer
  , waitReachable
  , workspaceIntact
  )
import Lockstep.Kernel.Engineering (Reported (..), Usage, noUsage, reportedUsage)
import Lockstep.Kernel.Identity (ProjectId)
import Lockstep.Kernel.Provider (Runtime)

-- | Where a role works: the project's development VM, or a clean verifier slot (1 or 2) its run leases.
data Place
  = DevelopmentOf ProjectId
  | Verifier Int
  deriving (Eq)

-- | How a role's invocation ended, as the Supervisor tells them apart.
data RoleEnding
  = -- | a structured answer of a successful run (not yet checked against the role's schema)
    RoleAnswered Aeson.Value
  | -- | the provider finished without a structured answer
    RoleMalformed T.Text
  | RoleCancelled
  | RoleTimedOut
  | -- | the provider stopped while it ran: what happened is unknown
    RoleUncertain T.Text
  | -- | the provider could not run it (not signed in, a usage limit, an error)
    RoleFailed T.Text
  | RoleIntegration T.Text (Maybe T.Text) -- trusted receipt and any independent failure to settle the place
  | {- | the invocation, or a process it started, could not be confirmed ended:
    it is quarantined until it is ('confirmEnded')
    -}
    RoleUnsettled T.Text

data RoleResult
  = RoleResult
  { roleEnding :: RoleEnding
  , roleUsage :: Reported
  , roleActivity :: [T.Text]
  , roleCostMicros :: Maybe Int64
  -- ^ what the CLI said it cost (a metered Claude Code account's), in millionths of a dollar
  }

-- | What is known about an invocation that is being ended after the fact.
data Ended
  = Ended
  { endedConfirmed :: Bool
  {- ^ the provider said it ended with every process it started gone, and no
  process of its role is left in the VM
  -}
  , endedUsage :: Reported
  -- ^ what its stream reported
  , endedCostMicros :: Maybe Int64
  }

{- | Where the processes of an invocation being ended after the fact may be:
the project's development VM; the verifier slot's VM as started for one lease
(its token), and never another lease's start of the slot; or nowhere any more
(its verifier was confirmed stopped), so only the provider must confirm it.
-}
data Settle
  = SettleDevelopment ProjectId
  | SettleVerifier Int T.Text
  | SettleProvider
  deriving (Eq)

data Machinery
  = Machinery
  { holdDevelopment :: ProjectId -> VmAllocation -> IO (Either T.Text ())
  -- ^ the project's development VM, of this size, started and reachable
  , releaseDevelopment :: ProjectId -> IO (Either T.Text ())
  -- ^ stops the project's development VM (its disk is kept): once the launcher confirms it is not running
  , acquireVerifier :: Int -> T.Text -> IO (Either T.Text ())
  {- ^ the verifier slot, confirmed stopped and then newly started from the
  clean image for the lease (it holds the lease's token), for its holder alone
  (the lease is the database's, 'Lockstep.Capacity')
  -}
  , releaseVerifier :: Int -> T.Text -> IO (Either T.Text ())
  {- ^ stops the slot's VM as started for this lease (its disk is discarded),
  once the launcher confirms it is not running; a later lease's start of the
  slot is never stopped by it
  -}
  , restoreIn :: Place -> BS.ByteString -> IO (Either T.Text ())
  -- ^ every role process of the place ended, then exactly these files, as the baseline
  , collectFrom :: Place -> IO (Either T.Text BS.ByteString)
  , generatedIn :: Place -> IO [T.Text]
  , cleanIn :: Place -> [T.Text] -> IO (Either T.Text [T.Text])
  -- ^ what is not of the baseline removed, but these outputs: what it removed
  , intactIn :: Place -> IO (Either T.Text [T.Text])
  -- ^ the baseline's files changed or removed since it was restored
  , programsAt :: Place -> [T.Text] -> IO (Either T.Text [(T.Text, Bool)])
  -- ^ which of the programs the place's image provides (the readiness check)
  , checkIn :: Int -> T.Text -> Int -> IO (Either T.Text RunResult)
  -- ^ a check's command in the verifier slot, within the seconds given, its processes ended after
  , fetchFrom :: Int -> T.Text -> Handle -> IO (Either ArtifactFailure (Int64, T.Text))
  -- ^ a file of the verifier slot's workspace
  , invoke :: Place -> RoleRequest -> (Maybe Usage -> IO Bool) -> IO RoleResult
  {- ^ runs the role, its tools in the place as its account, until it ends
  (or its deadline); asked with the usage so far whether to cancel it. Every
  process of the role is ended before it returns, or it says RoleUnsettled.
  -}
  , converse :: CommitView -> RoleRequest -> (Maybe Usage -> IO Bool) -> IO RoleResult
  {- ^ the Engineer's conversation (R4): as 'invoke', its read, list and
  search answered from the commit's Git objects; nothing runs in a VM
  -}
  , wantRuntimes :: [Runtime] -> IO ()
  {- ^ asks for exactly these accounts' runtimes (every account connected or
  with an invocation not known to have ended): the launcher starts each and
  stops every other one
  -}
  , runtimeReady :: Runtime -> IO (Either T.Text ())
  -- ^ whether the account's runtime is running, or why nothing is sent on it yet
  , confirmEnded :: Settle -> Exchange -> IO Ended
  {- ^ ends an invocation found running or unsettled (after a restart): the
  provider is told to cancel it and must say it ended, and every process of
  the role accounts is ended where it worked ('Settle'), or that VM is
  confirmed stopped
  -}
  , reached :: Checkpoint -> IO ()
  {- ^ the Supervisor is at the checkpoint: nothing in production; a test may
  hold it there to stop the service at exactly that moment
  -}
  }

-- | Moments a stop of the service must be recoverable from (R2 carry-forward), for tests to stop it at.
data Checkpoint
  = -- | in the acceptance transaction, before the development branch is moved
    BeforeBranchMove
  | -- | in the acceptance transaction, the branch moved, not yet recorded
    AfterBranchMove
  | -- | a conversation reply's model call settled, its answer not yet published (R4)
    ReplySettled
  | -- | the Bard's invocation admitted and recorded, its model call not yet made (R5)
    BardAdmitted
  deriving (Eq)

-- | The VMs the service wants, and the launcher request that says so.
data Wanted
  = Wanted
  { wantedProjects :: Map.Map ProjectId VmAllocation
  , wantedVerifiers :: Map.Map Int T.Text
  -- ^ each verifier slot in use, with its lease's token (its current start)
  , wantedConfirm :: [VmName]
  {- ^ each VM not wanted that the service needs the launcher to say is
  stopped, even one it never made (a slot's first lease, a VM reserved just
  before the service stopped)
  -}
  , wantedRequest :: T.Text
  }

-- | How long the live machinery waits for the provider.
data Deadlines
  = Deadlines
  { deadlineGrace :: Int
  -- ^ seconds past the request's own timeout before the Supervisor cancels it itself
  , deadlineConfirm :: Int
  -- ^ seconds the provider has to confirm a cancellation
  , deadlinePoll :: Int
  -- ^ microseconds between looks at the exchange
  }

liveDeadlines :: Deadlines
liveDeadlines =
  Deadlines {deadlineGrace = 120, deadlineConfirm = 60, deadlinePoll = 400000}

{- | The real machinery: VMs through the launcher (@vms.desired@), tools and
checks over SSH, roles through the provider container's exchange. Every VM
not wanted is stopped at once (nothing runs while no run is active). Each
request names every VM wanted now, so one project's VM, or one verifier
slot, coming or going never stops another's: a verifier named again with the
same lease token is left running ("runtime/vm/vms.sh").
-}
liveMachinery :: VmAllocation -> FilePath -> IO Machinery
liveMachinery allocation stateDirectory = do
  first <- requestVms stateDirectory [] []
  wanted <- newMVar (Wanted Map.empty Map.empty [] first)
  let
    publish change =
      modifyMVar_ wanted $ \w -> do
        let
          next = change w
          specs =
            [developmentSpec size project | (project, size) <- Map.toList (wantedProjects next)]
              <> [verifierSpec allocation slot token | (slot, token) <- Map.toList (wantedVerifiers next)]
          -- A VM wanted again is no longer one to confirm stopped.
          confirm = L.filter (`L.notElem` fmap specName specs) (L.nub (wantedConfirm next))
        request <- requestVms stateDirectory specs confirm
        pure next {wantedConfirm = confirm, wantedRequest = request}
    started name = do
      deadline <- (+ 600000000000) <$> getMonotonicTimeNSec
      let
        loop = do
          request <- wantedRequest <$> readMVar wanted
          answer <- vmStarted stateDirectory request name
          now <- getMonotonicTimeNSec
          case answer of
            Right True -> waitReachable name 600
            Left reason -> pure (Left (T.pack "The VM could not be started: " <> reason))
            Right False
              | now > deadline -> pure (Left (T.pack "The launcher did not start the VM in time. Is ./lockstep running?"))
              | otherwise -> threadDelay 1000000 >> loop
      loop
    -- The launcher's answer to the current request, which stops every VM not wanted.
    answered = do
      let
        loop n = do
          request <- wantedRequest <$> readMVar wanted
          answer <- vmsAnswer stateDirectory request
          case answer of
            Just a -> pure (Right a)
            Nothing
              | n <= (0 :: Int) -> pure (Left (T.pack "The launcher did not answer. Is ./lockstep running?"))
              | otherwise -> threadDelay 1000000 >> loop (n - 1)
      loop 600
    {- The VM is no longer wanted (the change), and the launcher answered a
    request that names it to confirm by saying it is not running (stopped now,
    already, or never made): its absence from the answer, or a stop that
    failed, is no proof. -}
    stopping name change = do
      publish (\w -> let next = change w in next {wantedConfirm = name : wantedConfirm next})
      answer <- answered
      pure $ case answer of
        Left reason -> Left reason
        Right a ->
          case (L.lookup (vmNameText name) (answerStopFailures a), vmNameText name `L.elem` answerStopped a) of
            (Just reason, _) -> Left (T.pack "The VM " <> vmNameText name <> T.pack " could not be stopped: " <> reason)
            (Nothing, True) -> Right ()
            (Nothing, False) -> Left (T.pack "The launcher did not confirm that the VM " <> vmNameText name <> T.pack " is stopped.")
    confirmedStopped name = stopping name id
    -- Whatever runs in the slot is stopped: only for the lease that holds it now, before its own start.
    slotStopped slot =
      stopping (verifierVm slot) (\w -> w {wantedVerifiers = Map.delete slot (wantedVerifiers w)})
    {- The lease's start of the slot is stopped. A later lease's start is never
    touched: it was made only after the slot's earlier VM was confirmed stopped
    ('acquireVerifier'), so this lease's is gone already. -}
    leaseStopped slot token = do
      w <- readMVar wanted
      case Map.lookup slot (wantedVerifiers w) of
        Just other | other /= token -> pure (Right ())
        _ -> slotStopped slot
    {- Every process of the development VM's role accounts ended: ended by the
    guest, or gone with the VM, which the launcher confirms is not running. -}
    developmentSettled project = do
      settled <- settleAccounts (developmentVm project) (placeAccounts (DevelopmentOf project))
      case settled of
        Right () -> pure (Right ())
        Left reason -> do
          w <- readMVar wanted
          if Map.member project (wantedProjects w)
            then pure (Left reason)
            else confirmedStopped (developmentVm project)
    {- The processes of the lease's start of the slot: ended there only once the
    VM that answers says it is that start; when the slot is not wanted for the
    lease, its VM must be confirmed stopped. Another lease's start is never
    touched. -}
    leaseSettled slot token = do
      w <- readMVar wanted
      case Map.lookup slot (wantedVerifiers w) of
        Just current
          | current /= token -> pure (Left (T.pack "The verifier slot holds another lease's VM now; nothing of it is ended."))
          | otherwise -> do
              said <- vmInstance (verifierVm slot)
              case said of
                Right t | t == token -> settleAccounts (verifierVm slot) (placeAccounts (Verifier slot))
                Right _ -> pure (Left (T.pack "The VM that answers in the verifier slot is not this lease's; nothing of it is ended."))
                Left reason -> pure (Left reason)
        Nothing -> confirmedStopped (verifierVm slot)
    freshVerifier slot token = do
      publish (\w -> w {wantedVerifiers = Map.insert slot token (wantedVerifiers w)})
      reached <- started (verifierVm slot)
      case reached of
        Left reason -> pure (Left reason)
        Right () -> do
          said <- vmInstance (verifierVm slot)
          pure $ case said of
            Right t | t == token -> Right ()
            Right _ -> Left (T.pack "The verifier that answered is not the one just started for this lease.")
            Left reason -> Left (T.pack "The verifier could not be confirmed fresh: " <> reason)
  pure
    Machinery
      { holdDevelopment = \project size -> do
          publish (\w -> w {wantedProjects = Map.insert project size (wantedProjects w)})
          started (developmentVm project)
      , releaseDevelopment = \project ->
          stopping (developmentVm project) (\current -> current {wantedProjects = Map.delete project (wantedProjects current)})
      , acquireVerifier = \slot token -> do
          -- A verifier still running there from before is stopped first, confirmed: its disk is discarded.
          result <- (slotStopped slot >>= either (pure . Left) (const (freshVerifier slot token))) `onException` slotStopped slot
          case result of
            Left _ -> void (slotStopped slot)
            Right () -> pure ()
          pure result
      , releaseVerifier = leaseStopped
      , restoreIn = \place -> restoreWorkspace (vmOf place) (workspaceOf place)
      , collectFrom = \place -> collectWorkspace (vmOf place) (workspaceOf place)
      , generatedIn = \place -> generatedOutputs (vmOf place) (workspaceOf place)
      , cleanIn = \place -> cleanWorkspace (vmOf place) (workspaceOf place)
      , intactIn = \place -> workspaceIntact (vmOf place) (workspaceOf place)
      , programsAt = programsIn . vmOf
      , checkIn = runCheck . verifierVm
      , fetchFrom = fetchFile . verifierVm
      , invoke = invokeLive liveDeadlines
      , converse = converseLive liveDeadlines
      , wantRuntimes = requestRuntimes stateDirectory
      , runtimeReady = runtimeState stateDirectory
      , confirmEnded = \target exchange -> do
          provider <- confirmProviderEnded liveDeadlines exchange
          guest <-
            case target of
              SettleDevelopment project -> developmentSettled project
              SettleVerifier slot token -> leaseSettled slot token
              SettleProvider -> pure (Right ())
          (usage, cost) <- recoveredUsage exchange provider
          pure (Ended (provider && isRight guest) usage cost)
      , reached = const (pure ())
      }

{- | What an invocation settled after a stop used and cost: classified as the
live path classifies it ('invokeWith'). Only an ending the provider
confirmed, with its own record of whether the CLI started, makes a refusal
known to have used and cost nothing; a missing start record alone proves
nothing (an unconfirmed ending keeps the stream's report, which may be none).
-}
recoveredUsage :: Exchange -> Bool -> IO (Reported, Maybe Int64)
recoveredUsage exchange providerConfirmed = do
  stream <- readStream exchange
  how <- if providerConfirmed then invocationEnding exchange else pure Nothing
  cliStarted <- invocationStarted exchange
  let
    confirmed = mfilter endingConfirmed how
  pure
    ( maybe (streamUsage stream) (\h -> endingUsage h cliStarted (streamUsage stream)) confirmed
    , maybe (streamCostMicros stream) (\h -> endingCost h cliStarted (streamCostMicros stream)) confirmed
    )

vmOf :: Place -> VmName
vmOf place =
  case place of
    DevelopmentOf project -> developmentVm project
    Verifier slot -> verifierVm slot

workspaceOf :: Place -> Workspace
workspaceOf place =
  case place of
    DevelopmentOf _ -> DevelopmentWorkspace
    Verifier _ -> CheckWorkspace

-- | Every role account that may have processes in the place.
placeAccounts :: Place -> [Account]
placeAccounts place =
  case place of
    DevelopmentOf _ -> [Engineer, Checker]
    Verifier _ -> [Checker]

{- | The account a role's tools run as: the one that may change the workspace
only for a role given a tool that changes it (R2-B4); every other role reads
as @check@.
-}
roleAccount :: [T.Text] -> Account
roleAccount tools =
  if L.any (`L.elem` fmap T.pack ["write", "edit", "exec"]) tools then Engineer else Checker

{- | Tells the provider to cancel the invocation and waits for it to say the
invocation ended, every process it started gone ('endingConfirmed'): whether
it did, in time. A receipt that does not say so (unreadable, or not settled)
is no proof, so it is waited past, and the invocation stays unconfirmed until
the provider confirms it or its container is started anew (the invoker then
records what was running as lost: nothing of it survives a new container).
-}
confirmProviderEnded :: Deadlines -> Exchange -> IO Bool
confirmProviderEnded deadlines name = do
  already <- invocationEnding name
  if maybe False endingConfirmed already
    then pure True
    else do
      cancelInvocation name
      waitEnding deadlines name (deadlineConfirm deadlines)

waitEnding :: Deadlines -> Exchange -> Int -> IO Bool
waitEnding deadlines name seconds = do
  start <- getMonotonicTimeNSec
  let
    limit = start + fromIntegral seconds * 1000000000
    loop = do
      ending <- invocationEnding name
      now <- getMonotonicTimeNSec
      case ending of
        Just how | endingConfirmed how -> pure True
        _
          | now > limit -> pure False
          | otherwise -> threadDelay (deadlinePoll deadlines) >> loop
  loop

{- | One invocation through the exchange. Each tool call the bridge writes is
checked against the role's tools here, then run in the place's VM as the
role's account on its own thread (a call the bridge cancels is ended there
too); the answer goes back through the exchange. Ends when the invoker writes
how the CLI ended, or the Supervisor's own deadline (the request's timeout and
a grace) passes and it cancels the invocation itself. Whatever ends it, even
an exception: no new call is dispatched, every call still running is ended,
and every process of the place's role accounts is ended; an invocation whose
end the provider did not confirm, or whose processes could not be ended, is
'RoleUnsettled'.
-}
invokeLive :: Deadlines -> Place -> RoleRequest -> (Maybe Usage -> IO Bool) -> IO RoleResult
invokeLive deadlines place request =
  invokeWith
    deadlines
    ToolPlace
      { placeRun = \exchange call -> do
          let
            seconds = if callOperation call == T.pack "exec" then 600 else 60
          toolCall vm (workspaceOf place) account (exchangeName exchange) (callOperation call) seconds (callRequest call)
      , placeCancel = \exchange sequenceNumber -> void (cancelToolCall vm account (exchangeName exchange) sequenceNumber)
      , placeSettle = settleAccounts vm (placeAccounts place)
      }
    request
 where
  vm = vmOf place
  account = roleAccount (requestTools request)

{- | A conversation's invocation (R4): its tools are answered by Lockstep from
one commit's Git objects on the host ('viewTool'); it has no VM and no
process of its own to end.
-}
converseLive :: Deadlines -> CommitView -> RoleRequest -> (Maybe Usage -> IO Bool) -> IO RoleResult
converseLive deadlines view =
  invokeWith
    deadlines
    ToolPlace
      { placeRun = \_ call -> Right <$> viewTool view (callOperation call) (callRequest call)
      , placeCancel = \_ _ -> pure ()
      , placeSettle = pure (Right ())
      }

-- | Where an invocation's tool calls run, and how its processes are ended.
data ToolPlace
  = ToolPlace
  { placeRun :: Exchange -> ToolCall -> IO (Either T.Text BS.ByteString)
  , placeCancel :: Exchange -> Int -> IO ()
  , placeSettle :: IO (Either T.Text ())
  }

invokeWith :: Deadlines -> ToolPlace -> RoleRequest -> (Maybe Usage -> IO Bool) -> IO RoleResult
invokeWith deadlines place request shouldCancel = do
  prepared <- prepareRun request
  case prepared of
    -- Never handed to the provider: nothing was used.
    Left reason -> pure (RoleResult (RoleFailed reason) (ReportedFinal noUsage) [] Nothing)
    Right () -> do
      inFlight <- newIORef Map.empty
      cancelled <- newIORef False
      start <- getMonotonicTimeNSec
      let
        deadline = start + fromIntegral (requestTimeoutSeconds request + deadlineGrace deadlines) * 1000000000
        stopAll = do
          jobs <- readIORef inFlight
          for_ (Map.elems jobs) Async.cancel
          placeSettle place
      outcome <- loop deadline inFlight cancelled `onException` (cancelInvocation name >> stopAll)
      settled <- stopAll
      stream <- readStream name
      started <- invocationStarted name
      let
        ending =
          case (outcome, settled) of
            (Nothing, _) -> RoleUnsettled (T.pack "The provider did not confirm that the invocation and every process it started ended, even after it was cancelled.")
            (Just (EndedIntegration detail), Left reason) -> RoleIntegration detail (Just reason)
            (Just _, Left reason) -> RoleUnsettled (T.pack "A process the role started could not be confirmed ended (" <> reason <> T.pack ").")
            (Just how, Right ()) -> endingOf how stream
        usage = maybe (streamUsage stream) (\how -> endingUsage how started (streamUsage stream)) outcome
        cost = maybe (streamCostMicros stream) (\how -> endingCost how started (streamCostMicros stream)) outcome
      pure (RoleResult ending usage (streamActivity stream) cost)
 where
  name = requestExchange request
  {- Just how the invoker says it ended, every process gone; Nothing if it
  never said so, even once cancelled (a receipt that is no proof is cancelled
  and waited past at once, as the deadline would). -}
  loop :: Word64 -> IORef (Map.Map Int (Async.Async ())) -> IORef Bool -> IO (Maybe Ending)
  loop deadline inFlight cancelled = do
    ending <- invocationEnding name
    now <- getMonotonicTimeNSec
    case ending of
      Just how | endingConfirmed how -> pure (Just how)
      _
        | isJust ending || now > deadline -> do
            confirmed <- confirmProviderEnded deadlines name
            if confirmed then invocationEnding name else pure Nothing
        | otherwise -> do
            stopping <- readIORef cancelled
            dispatch inFlight stopping
            unless stopping $ do
              stream <- readStream name
              stop <- shouldCancel (reportedUsage (streamUsage stream))
              when stop $ do
                cancelInvocation name
                atomicModifyIORef' cancelled (const (True, ()))
            threadDelay (deadlinePoll deadlines)
            loop deadline inFlight cancelled
  dispatch inFlight stopping = do
    calls <- pendingToolCalls name
    running <- readIORef inFlight
    for_ calls $ \call ->
      case Map.lookup (callSequence call) running of
        Just job
          | callCancelled call -> do
              placeCancel place name (callSequence call)
              Async.cancel job
        Just _ -> pure ()
        Nothing
          | callCancelled call || stopping -> answerToolCall name (callSequence call) (HostRefused (T.pack "cancelled")) BS.empty
          | callOperation call `L.notElem` requestTools request ->
              answerToolCall name (callSequence call) (HostRefused (T.pack "This role does not have that tool.")) BS.empty
          | otherwise -> do
              job <- Async.async (runTool call)
              atomicModifyIORef' inFlight (\m -> (Map.insert (callSequence call) job m, ()))
  runTool call = do
    result <- placeRun place name call
    case result of
      Right body -> answerToolCall name (callSequence call) HostCompleted body
      Left reason -> answerToolCall name (callSequence call) (HostFailed reason) BS.empty

{- | How the Supervisor judges the invoker's ending (R2-B6): an answer counts
only from a CLI that exited 0 with a successful result; any other exit, even
with an answer-shaped result, is a failure.
-}
endingOf :: Ending -> Stream -> RoleEnding
endingOf how stream =
  case how of
    EndedCancelled -> RoleCancelled
    EndedTimedOut -> RoleTimedOut
    EndedLost -> RoleUncertain (T.pack "The provider stopped while the role was running.")
    EndedUnknown -> RoleUncertain (T.pack "How the provider ended could not be read.")
    EndedIntegration detail -> RoleIntegration detail Nothing
    EndedRefused detail -> RoleFailed (T.pack "The provider refused the request: " <> detail)
    EndedExited code
      | code /= 0 ->
          RoleFailed
            ( T.pack "The provider exited with status "
                <> T.pack (show code)
                -- The result's subtype is left out: a refused call can still say "success".
                <> maybe (T.pack " without a result") (const T.empty) (streamResult stream)
                <> T.pack "; nothing it said is used. Check the provider's sign-in in Settings."
                <> (if T.null (streamResultText stream) then T.empty else T.pack " It said: " <> T.take 600 (streamResultText stream))
            )
    EndedExited _ ->
      case (streamAnswer stream, streamResult stream) of
        (Just answer, Just subtype) | subtype == T.pack "success" -> RoleAnswered answer
        (_, Just subtype)
          | subtype == T.pack "success" -> RoleMalformed (T.pack "The role finished without a structured answer.")
          | T.pack "structured" `T.isInfixOf` subtype -> RoleMalformed (T.pack "The role could not give an answer of the required shape (" <> subtype <> T.pack ").")
          | otherwise -> RoleFailed (T.pack "The provider ended with " <> subtype <> T.pack ": " <> T.take 600 (streamResultText stream))
        (_, Nothing) ->
          RoleFailed (T.pack "The provider exited without a result. Check the provider's sign-in in Settings.")
