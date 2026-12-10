{- | What the Supervisor ("Lockstep.Engine") does outside the database: the
VMs it holds, the workspaces it restores and collects, the checks it runs and
the role invocations it makes. 'liveMachinery' is the real one (the launcher's
VMs, the provider container's exchange); tests give the engine their own,
deterministic one, so every rule of the Supervisor runs the same either way.
-}
module Lockstep.Engine.Machinery
  ( Place (..)
  , RoleEnding (..)
  , RoleResult (..)
  , Ended (..)
  , Checkpoint (..)
  , Machinery (..)
  , liveMachinery
  , Deadlines (..)
  , liveDeadlines
  , invokeLive
  , endingOf
  , placeAccounts
  , roleAccount
  , confirmProviderEnded
  ) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (modifyMVar_, newMVar, putMVar, readMVar, takeMVar)
import Control.Exception (finally, onException)
import Control.Monad (unless)
import Crypto.Random (getRandomBytes)
import Data.Aeson qualified as Aeson
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import GHC.Clock (getMonotonicTimeNSec)
import System.IO (FilePath)
import Text.Show (show)
import UnliftIO.Async qualified as Async

import Lockstep.Effects.Process (RunResult)
import Lockstep.Effects.Provider
  ( Ending (..)
  , HostOutcome (..)
  , RoleRequest (..)
  , Stream (..)
  , ToolCall (..)
  , answerToolCall
  , cancelInvocation
  , endingConfirmed
  , invocationEnding
  , pendingToolCalls
  , prepareRun
  , readStream
  )
import Lockstep.Effects.Vm
  ( Account (..)
  , VmAllocation
  , VmName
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

-- | Where a role works: the project's development VM, or the clean verifier.
data Place
  = DevelopmentOf ProjectId
  | Verifier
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
  | {- | the invocation, or a process it started, could not be confirmed ended:
    it is quarantined until it is ('confirmEnded')
    -}
    RoleUnsettled T.Text

data RoleResult
  = RoleResult
  { roleEnding :: RoleEnding
  , roleUsage :: Reported
  , roleActivity :: [T.Text]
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
  }

data Machinery
  = Machinery
  { holdDevelopment :: ProjectId -> IO (Either T.Text ())
  -- ^ the project's development VM, started and reachable
  , releaseDevelopment :: ProjectId -> IO ()
  , acquireVerifier :: IO (Either T.Text ())
  {- ^ the installation's verifier, confirmed stopped and then newly started
  from the clean image (it holds this start's token), for this caller alone
  -}
  , releaseVerifier :: IO (Either T.Text ())
  -- ^ stops it (its disk is discarded), confirmed, and lets the next caller have it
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
  , checkIn :: T.Text -> Int -> IO (Either T.Text RunResult)
  -- ^ a check's command in the verifier, within the seconds given, its processes ended after
  , fetchFrom :: T.Text -> IO (Either T.Text BS.ByteString)
  -- ^ a file of the verifier's workspace
  , invoke :: Place -> RoleRequest -> (Maybe Usage -> IO Bool) -> IO RoleResult
  {- ^ runs the role, its tools in the place as its account, until it ends
  (or its deadline); asked with the usage so far whether to cancel it. Every
  process of the role is ended before it returns, or it says RoleUnsettled.
  -}
  , confirmEnded :: Place -> T.Text -> IO Ended
  {- ^ ends an invocation found running or unsettled (after a restart): the
  provider is told to cancel it and must say it ended, and every process of
  the place's role accounts is ended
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
  deriving (Eq)

-- | The VMs the service wants, and the launcher request that says so.
data Wanted
  = Wanted
  { wantedProjects :: Set.Set ProjectId
  , wantedVerifier :: Maybe T.Text
  -- ^ the token of the verifier's current start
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
not wanted is stopped at once (nothing runs while no run is active).
-}
liveMachinery :: VmAllocation -> FilePath -> IO Machinery
liveMachinery allocation stateDirectory = do
  first <- requestVms stateDirectory []
  wanted <- newMVar (Wanted Set.empty Nothing first)
  verifierLock <- newMVar ()
  let
    publish change =
      modifyMVar_ wanted $ \w -> do
        let
          next = change w
          specs = fmap (developmentSpec allocation) (Set.toList (wantedProjects next)) <> [verifierSpec allocation t | Just t <- [wantedVerifier next]]
        request <- requestVms stateDirectory specs
        pure next {wantedRequest = request}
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
    -- The launcher answered a request that does not want the VM, and did not fail to stop it.
    confirmedStopped name = do
      answer <- answered
      pure $ case answer of
        Left reason -> Left reason
        Right a ->
          case L.lookup (vmNameText name) (answerStopFailures a) of
            Just reason -> Left (T.pack "The VM " <> vmNameText name <> T.pack " could not be stopped: " <> reason)
            Nothing -> Right ()
    verifierStopped = do
      publish (\w -> w {wantedVerifier = Nothing})
      confirmedStopped verifierVm
    {- Every process of the place's role accounts ended: ended by the guest, or
    gone with the VM, which the launcher confirms is not running. -}
    placeSettled place = do
      settled <- settleAccounts (vmOf place) (placeAccounts place)
      case settled of
        Right () -> pure (Right ())
        Left reason -> do
          w <- readMVar wanted
          let
            stillWanted =
              case place of
                DevelopmentOf project -> Set.member project (wantedProjects w)
                Verifier -> isJust (wantedVerifier w)
          if stillWanted
            then pure (Left reason)
            else confirmedStopped (vmOf place)
    freshVerifier = do
      token <- TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 16 :: IO BS.ByteString)
      publish (\w -> w {wantedVerifier = Just token})
      reached <- started verifierVm
      case reached of
        Left reason -> pure (Left reason)
        Right () -> do
          said <- vmInstance verifierVm
          pure $ case said of
            Right t | t == token -> Right ()
            Right _ -> Left (T.pack "The verifier that answered is not the one just started.")
            Left reason -> Left (T.pack "The verifier could not be confirmed fresh: " <> reason)
  pure
    Machinery
      { holdDevelopment = \project -> do
          publish (\w -> w {wantedProjects = Set.insert project (wantedProjects w)})
          started (developmentVm project)
      , releaseDevelopment = \project ->
          publish (\w -> w {wantedProjects = Set.delete project (wantedProjects w)})
      , acquireVerifier = do
          takeMVar verifierLock
          -- A verifier still running from before is stopped first, confirmed: its disk is discarded.
          result <- (verifierStopped >>= either (pure . Left) (const freshVerifier)) `onException` putMVar verifierLock ()
          case result of
            Left _ -> do
              _ <- verifierStopped
              putMVar verifierLock ()
            Right () -> pure ()
          pure result
      , releaseVerifier =
          verifierStopped `finally` putMVar verifierLock ()
      , restoreIn = \place -> restoreWorkspace (vmOf place) (workspaceOf place)
      , collectFrom = \place -> collectWorkspace (vmOf place) (workspaceOf place)
      , generatedIn = \place -> generatedOutputs (vmOf place) (workspaceOf place)
      , cleanIn = \place -> cleanWorkspace (vmOf place) (workspaceOf place)
      , intactIn = \place -> workspaceIntact (vmOf place) (workspaceOf place)
      , programsAt = programsIn . vmOf
      , checkIn = runCheck verifierVm
      , fetchFrom = fetchFile verifierVm
      , invoke = invokeLive liveDeadlines
      , confirmEnded = \place name -> do
          provider <- confirmProviderEnded liveDeadlines name
          guest <- placeSettled place
          stream <- readStream name
          pure (Ended (provider && isRight guest) (streamUsage stream))
      , reached = const (pure ())
      }

vmOf :: Place -> VmName
vmOf place =
  case place of
    DevelopmentOf project -> developmentVm project
    Verifier -> verifierVm

workspaceOf :: Place -> Workspace
workspaceOf place =
  case place of
    DevelopmentOf _ -> DevelopmentWorkspace
    Verifier -> CheckWorkspace

-- | Every role account that may have processes in the place.
placeAccounts :: Place -> [Account]
placeAccounts place =
  case place of
    DevelopmentOf _ -> [Engineer, Checker]
    Verifier -> [Checker]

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
confirmProviderEnded :: Deadlines -> T.Text -> IO Bool
confirmProviderEnded deadlines name = do
  already <- invocationEnding name
  if maybe False endingConfirmed already
    then pure True
    else do
      cancelInvocation name
      waitEnding deadlines name (deadlineConfirm deadlines)

waitEnding :: Deadlines -> T.Text -> Int -> IO Bool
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
invokeLive deadlines place request shouldCancel = do
  prepared <- prepareRun request
  case prepared of
    -- Never handed to the provider: nothing was used.
    Left reason -> pure (RoleResult (RoleFailed reason) (ReportedFinal noUsage) [])
    Right () -> do
      inFlight <- newIORef Map.empty
      cancelled <- newIORef False
      start <- getMonotonicTimeNSec
      let
        deadline = start + fromIntegral (requestTimeoutSeconds request + deadlineGrace deadlines) * 1000000000
        stopAll = do
          jobs <- readIORef inFlight
          for_ (Map.elems jobs) Async.cancel
          settleAccounts vm (placeAccounts place)
      outcome <- loop deadline inFlight cancelled `onException` (cancelInvocation name >> stopAll)
      settled <- stopAll
      stream <- readStream name
      let
        ending =
          case (outcome, settled) of
            (Nothing, _) -> RoleUnsettled (T.pack "The provider did not confirm that the invocation and every process it started ended, even after it was cancelled.")
            (Just _, Left reason) -> RoleUnsettled (T.pack "A process the role started could not be confirmed ended (" <> reason <> T.pack ").")
            (Just how, Right ()) -> endingOf how stream
      pure (RoleResult ending (streamUsage stream) (streamActivity stream))
 where
  name = requestExchange request
  vm = vmOf place
  workspace = workspaceOf place
  account = roleAccount (requestTools request)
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
              _ <- cancelToolCall vm account name (callSequence call)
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
    let
      seconds = if callOperation call == T.pack "exec" then 600 else 60
    result <- toolCall vm workspace account name (callOperation call) seconds (callRequest call)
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
    EndedRefused detail -> RoleFailed (T.pack "The provider refused the request: " <> detail)
    EndedExited code
      | code /= 0 ->
          RoleFailed
            ( T.pack "The provider exited with status "
                <> T.pack (show code)
                <> maybe (T.pack " without a result") (\subtype -> T.pack " (" <> subtype <> T.pack ")") (streamResult stream)
                <> T.pack "; nothing it said is used. Check the provider's sign-in in Settings."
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
