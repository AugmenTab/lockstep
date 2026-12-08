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
  , Machinery (..)
  , liveMachinery
  ) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (modifyMVar_, newMVar, putMVar, readMVar, takeMVar)
import Control.Monad (unless)
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text qualified as T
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
  , invocationEnding
  , pendingToolCalls
  , prepareRun
  , readStream
  )
import Lockstep.Effects.Vm
  ( VmName
  , Workspace (..)
  , cancelToolCall
  , collectWorkspace
  , developmentSpec
  , developmentVm
  , fetchFile
  , ignoredOutputs
  , requestVms
  , restoreWorkspace
  , runCheck
  , toolCall
  , verifierSpec
  , verifierVm
  , vmStarted
  , vmsAnswered
  , waitReachable
  )
import Lockstep.Kernel.Engineering (Usage)
import Lockstep.Kernel.Identity (ProjectId)

-- | Where a role works: the project's development VM, or the clean verifier.
data Place
  = DevelopmentOf ProjectId
  | Verifier
  deriving (Eq)

-- | How a role's invocation ended, as the Supervisor tells them apart.
data RoleEnding
  = -- | a structured answer (not yet checked against the role's schema)
    RoleAnswered Aeson.Value
  | -- | the provider finished without a structured answer
    RoleMalformed T.Text
  | RoleCancelled
  | RoleTimedOut
  | -- | the provider stopped while it ran: what happened is unknown
    RoleUncertain T.Text
  | -- | the provider could not run it (not signed in, a usage limit, an error)
    RoleFailed T.Text

data RoleResult
  = RoleResult
  { roleEnding :: RoleEnding
  , roleUsage :: Maybe Usage
  , roleActivity :: [T.Text]
  }

data Machinery
  = Machinery
  { holdDevelopment :: ProjectId -> IO (Either T.Text ())
  -- ^ the project's development VM, started and reachable
  , releaseDevelopment :: ProjectId -> IO ()
  , acquireVerifier :: IO (Either T.Text ())
  -- ^ the installation's verifier, newly started from the clean image, for this caller alone
  , releaseVerifier :: IO ()
  -- ^ stops it (its disk is discarded) and lets the next caller have it
  , restoreIn :: Place -> BS.ByteString -> IO (Either T.Text ())
  , collectFrom :: Place -> IO (Either T.Text BS.ByteString)
  , ignoredIn :: Place -> IO [T.Text]
  , checkIn :: T.Text -> Int -> IO (Either T.Text RunResult)
  -- ^ a check's command in the verifier, within the seconds given
  , fetchFrom :: T.Text -> IO (Either T.Text BS.ByteString)
  -- ^ a file of the verifier's workspace
  , invoke :: Place -> RoleRequest -> (Maybe Usage -> IO Bool) -> IO RoleResult
  {- ^ runs the role, its tools in the place, until it ends; asked with the
  usage so far whether to cancel it
  -}
  , abandonInvocation :: T.Text -> IO ()
  -- ^ cancels an invocation a previous service left running
  }

-- | The VMs the service wants, and the launcher request that says so.
data Wanted
  = Wanted
  { wantedProjects :: Set.Set ProjectId
  , wantedVerifier :: Bool
  , wantedRequest :: T.Text
  }

{- | The real machinery: VMs through the launcher (@vms.desired@), tools and
checks over SSH, roles through the provider container's exchange. Every VM
not wanted is stopped at once (nothing runs while no run is active).
-}
liveMachinery :: FilePath -> IO Machinery
liveMachinery stateDirectory = do
  first <- requestVms stateDirectory []
  wanted <- newMVar (Wanted Set.empty False first)
  verifierLock <- newMVar ()
  let
    publish change =
      modifyMVar_ wanted $ \w -> do
        let
          next = change w
          specs = fmap developmentSpec (Set.toList (wantedProjects next)) <> [verifierSpec | wantedVerifier next]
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
    stoppedAll = do
      let
        loop n = do
          request <- wantedRequest <$> readMVar wanted
          answered <- vmsAnswered stateDirectory request
          if answered || n <= (0 :: Int) then pure answered else threadDelay 1000000 >> loop (n - 1)
      loop 600
  pure
    Machinery
      { holdDevelopment = \project -> do
          publish (\w -> w {wantedProjects = Set.insert project (wantedProjects w)})
          started (developmentVm project)
      , releaseDevelopment = \project ->
          publish (\w -> w {wantedProjects = Set.delete project (wantedProjects w)})
      , acquireVerifier = do
          takeMVar verifierLock
          -- A verifier still running from before is stopped first: its disk is discarded.
          publish (\w -> w {wantedVerifier = False})
          answered <- stoppedAll
          result <-
            if not answered
              then pure (Left (T.pack "The launcher did not answer. Is ./lockstep running?"))
              else do
                publish (\w -> w {wantedVerifier = True})
                started verifierVm
          case result of
            Left _ -> do
              publish (\w -> w {wantedVerifier = False})
              putMVar verifierLock ()
            Right () -> pure ()
          pure result
      , releaseVerifier = do
          publish (\w -> w {wantedVerifier = False})
          putMVar verifierLock ()
      , restoreIn = uncurry restoreWorkspace . located
      , collectFrom = uncurry collectWorkspace . located
      , ignoredIn = uncurry ignoredOutputs . located
      , checkIn = runCheck verifierVm
      , fetchFrom = fetchFile verifierVm
      , invoke = invokeLive
      , abandonInvocation = cancelInvocation
      }

located :: Place -> (VmName, Workspace)
located place =
  case place of
    DevelopmentOf project -> (developmentVm project, DevelopmentWorkspace)
    Verifier -> (verifierVm, CheckWorkspace)

{- | One invocation through the exchange. Each tool call the bridge writes is
checked against the role's tools here, then run in the place's VM on its own
thread (a call the bridge cancels is ended there too); the answer goes back
through the exchange. Ends when the invoker writes how the CLI ended.
-}
invokeLive :: Place -> RoleRequest -> (Maybe Usage -> IO Bool) -> IO RoleResult
invokeLive place request shouldCancel = do
  prepared <- prepareRun request
  case prepared of
    Left reason -> pure (RoleResult (RoleFailed reason) Nothing [])
    Right () -> do
      inFlight <- newIORef Map.empty
      cancelled <- newIORef False
      loop inFlight cancelled
 where
  name = requestExchange request
  (vm, workspace) = located place
  loop :: IORef (Map.Map Int (Async.Async ())) -> IORef Bool -> IO RoleResult
  loop inFlight cancelled = do
    calls <- pendingToolCalls name
    running <- readIORef inFlight
    for_ calls $ \call ->
      case Map.lookup (callSequence call) running of
        Just job
          | callCancelled call -> do
              cancelToolCall vm workspace (callSequence call)
              Async.cancel job
        Just _ -> pure ()
        Nothing
          | callCancelled call -> answerToolCall name (callSequence call) (HostRefused (T.pack "cancelled")) BS.empty
          | callOperation call `L.notElem` requestTools request ->
              answerToolCall name (callSequence call) (HostRefused (T.pack "This role does not have that tool.")) BS.empty
          | otherwise -> do
              job <- Async.async (runTool call)
              atomicModifyIORef' inFlight (\m -> (Map.insert (callSequence call) job m, ()))
    ending <- invocationEnding name
    case ending of
      Just how -> do
        jobs <- readIORef inFlight
        for_ (Map.elems jobs) Async.cancel
        stream <- readStream name
        pure (RoleResult (endingOf how stream) (streamUsage stream) (streamActivity stream))
      Nothing -> do
        alreadyCancelled <- readIORef cancelled
        unless alreadyCancelled $ do
          stream <- readStream name
          stop <- shouldCancel (streamUsage stream)
          when stop $ do
            cancelInvocation name
            atomicModifyIORef' cancelled (const (True, ()))
        threadDelay 400000
        loop inFlight cancelled
  runTool call = do
    let
      seconds = if callOperation call == T.pack "exec" then 600 else 60
    result <- toolCall vm workspace (callOperation call) seconds (callRequest call)
    case result of
      Right body -> answerToolCall name (callSequence call) HostCompleted body
      Left reason -> answerToolCall name (callSequence call) (HostFailed reason) BS.empty

endingOf :: Ending -> Stream -> RoleEnding
endingOf how stream =
  case how of
    EndedCancelled -> RoleCancelled
    EndedTimedOut -> RoleTimedOut
    EndedLost -> RoleUncertain (T.pack "The provider stopped while the role was running.")
    EndedUnknown -> RoleUncertain (T.pack "How the provider ended could not be read.")
    EndedRefused detail -> RoleFailed (T.pack "The provider refused the request: " <> detail)
    EndedExited code ->
      case (streamAnswer stream, streamResult stream) of
        (Just answer, _) -> RoleAnswered answer
        (Nothing, Just subtype)
          | subtype == T.pack "success" -> RoleMalformed (T.pack "The role finished without a structured answer.")
          | T.pack "structured" `T.isInfixOf` subtype -> RoleMalformed (T.pack "The role could not give an answer of the required shape (" <> subtype <> T.pack ").")
          | otherwise -> RoleFailed (T.pack "The provider ended with " <> subtype <> T.pack ": " <> T.take 600 (streamResultText stream))
        (Nothing, Nothing) ->
          RoleFailed (T.pack "The provider exited (" <> T.pack (show code) <> T.pack ") without a result. Check the provider's sign-in in Settings.")
