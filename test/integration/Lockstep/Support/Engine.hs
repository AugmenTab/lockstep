{-# LANGUAGE OverloadedStrings #-}

{- | A deterministic machinery for the Supervisor's integration tests.

Its "VMs" are directories of this machine (in the test container), and every
workspace operation is the real guest executor (@runtime/vm/guest-exec@) run
on them as the VM runs it: restore, the integrity check and the list of
generated files as root; collection as @engineer@; checks and fetches as
@check@ (by @setpriv@), so a check cannot change the candidate here either.
Checks report their real exit status. Only the roles are scripted: each
invocation takes the next step scripted for its role, which may change the
workspace as a role's tools would, and answers as the provider would.
-}
module Lockstep.Support.Engine
  ( Fixture (..)
  , newFixture
  , fixtureMachinery
  , holdAt
  , releaseHold
  , throughExchange
  , Step
  , script
  , answering
  , answeringCostly
  , answeringUnmetered
  , writing
  , unreadableAnswer
  , waitingForCancel
  , providerFailure
  , unsettledEnd
  , promptsTo
  , ContractSpec (..)
  , contract
  , contractJson
  , implementerJson
  , reviewJson
  , ruledJson
  , workspace
  ) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (MVar, modifyMVar_, newMVar, putMVar, takeMVar, withMVar)
import Control.Exception (bracket_)
import Control.Monad (unless)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import System.Directory (createDirectoryIfMissing, makeAbsolute, removePathForcibly)
import System.FilePath (takeDirectory)
import System.IO (FilePath)
import System.Posix.Files (setFileMode)
import Text.Show (show)

import Lockstep.Bard (bardSystem)
import Lockstep.Effects.Process (RunResult (..), newCancel, runDirect, runDirectInput)
import Lockstep.Effects.Provider (Exchange (..), RoleRequest (..), Stream (..), ToolCall (..), endingConfirmed, endingCost, endingUsage, invocationEnding, invocationStarted, prepareRun, readStream)
import Lockstep.Effects.Vm (Account (..), foundPrograms, transferArtifact)
import Lockstep.Engine.Machinery (Checkpoint (..), CommitView (..), Deadlines (..), Ended (..), Machinery (..), Place (..), RoleEnding (..), RoleResult (..), Settle (..), ToolPlace (..), confirmProviderEnded, converseLive, endingOf, invokeWith, recoveredUsage, roleAccount)
import Lockstep.Engine.Prompts (implementerSystem, plannerSystem)
import Lockstep.Kernel.Engineering (Reported (..), Role (..), Usage (..), noUsage)
import Lockstep.Kernel.Identity (ProjectId (..), identityText)
import Lockstep.Kernel.Runner (Limits (..), RunOutcome (..), RunSpec (..), runnerEnvironment)

-- | What one invocation does: given its workspace and the cancel question, it ends somehow.
type Step = FilePath -> (Maybe Usage -> IO Bool) -> IO RoleResult

data Fixture
  = Fixture
  { fixtureRoot :: FilePath
  , fixtureSteps :: IORef [(Role, Step)]
  , fixturePrompts :: IORef [(Role, T.Text)]
  , fixtureTools :: IORef [(Role, [T.Text])]
  -- ^ the tools each invocation was given
  , fixtureVerifiers :: IORef Int
  -- ^ how many times a fresh verifier was made
  , fixtureEnded :: IORef [T.Text]
  -- ^ the invocations the Supervisor asked to confirm ended, in order
  , fixtureConfirms :: IORef Bool
  -- ^ whether such an end is confirmed (the provider and the VM say so)
  , fixtureHoldAt :: IORef (Maybe Checkpoint)
  -- ^ a checkpoint the Supervisor is held at, once, until its thread is stopped
  , fixtureHeld :: IORef Bool
  -- ^ whether it reached that checkpoint
  , fixtureGuest :: FilePath
  , fixtureExchange :: IORef Bool
  {- ^ whether roles go through the real exchange to the real invoker
  ('throughExchange') instead of the script
  -}
  , fixtureSlots :: IORef [(Int, T.Text)]
  -- ^ each verifier slot's VM, by the lease token it was started for
  , fixtureSettles :: IORef [Settle]
  -- ^ where each invocation's end was confirmed ('confirmEnded'), in order
  , fixtureDevelopmentStop :: IORef (Either T.Text ())
  -- ^ what stopping a development VM answers (a launcher that could not stop it, or confirmed it)
  , fixtureDevelopmentStops :: IORef Int
  -- ^ how many development VM stops were asked for
  , fixtureAccounts :: AccountsLock
  {- ^ every place shares this container's role accounts, which a VM has to
  itself: what ends their processes waits until no other place's are running
  -}
  , fixtureReleased :: IORef Bool
  -- ^ whether the held checkpoint was let go ('releaseHold'); never, a service stopped there
  , fixtureViews :: IORef [CommitView]
  -- ^ the commit views conversations were given, in order
  }

{- | The fixture's places are directories in one container, so the role
accounts are shared: a restore, clean or settle in one place would end
another place's processes, as it never could between VMs. What ends them
holds this exclusively; any other process of theirs holds it shared.
-}
data AccountsLock
  = AccountsLock
  { accountsGate :: MVar ()
  , accountsRunning :: MVar Int
  , accountsIdle :: MVar ()
  }

newAccountsLock :: IO AccountsLock
newAccountsLock =
  AccountsLock <$> newMVar () <*> newMVar 0 <*> newMVar ()

-- | Runs beside the other places' processes, never beside what ends them.
sharedAccounts :: AccountsLock -> IO a -> IO a
sharedAccounts lock =
  bracket_ enter leave
 where
  enter =
    withMVar (accountsGate lock) $ \_ ->
      modifyMVar_ (accountsRunning lock) $ \n -> do
        when (n == 0) (takeMVar (accountsIdle lock))
        pure (n + 1)
  leave =
    modifyMVar_ (accountsRunning lock) $ \n -> do
      when (n == 1) (putMVar (accountsIdle lock) ())
      pure (n - 1)

-- | Runs once no other place's process is running, and alone.
exclusiveAccounts :: AccountsLock -> IO a -> IO a
exclusiveAccounts lock action =
  withMVar (accountsGate lock) $ \_ ->
    withMVar (accountsIdle lock) (const action)

{- | The fixture's VMs live under the directory, which is made traversable
(as @/srv/lockstep@ is in a VM) so the role accounts reach their workspaces.
-}
newFixture :: FilePath -> IO Fixture
newFixture root = do
  createDirectoryIfMissing True root
  setFileMode root 0o755
  guest <- makeAbsolute "runtime/vm/guest-exec"
  Fixture root
    <$> newIORef []
    <*> newIORef []
    <*> newIORef []
    <*> newIORef 0
    <*> newIORef []
    <*> newIORef True
    <*> newIORef Nothing
    <*> newIORef False
    <*> pure guest
    <*> newIORef False
    <*> newIORef []
    <*> newIORef []
    <*> newIORef (Right ())
    <*> newIORef 0
    <*> newAccountsLock
    <*> newIORef False
    <*> newIORef []

{- | From now on every role goes through the real exchange
('Lockstep.Effects.Provider.exchangeRoot') to whatever invoker serves it, and
an invocation's end is confirmed by the real cancellation
('confirmProviderEnded'). An invocation is only watched until it ends: when
the service is stopped, nothing cancels it, as when its process is killed.
-}
throughExchange :: Fixture -> IO ()
throughExchange fixture =
  atomicModifyIORef' (fixtureExchange fixture) (const (True, ()))

-- | Short deadlines for the real exchange in tests.
exchangeDeadlines :: Deadlines
exchangeDeadlines =
  Deadlines {deadlineGrace = 5, deadlineConfirm = 20, deadlinePoll = 200000}

-- | Adds steps for roles, taken in order (each role's own steps in the order given).
script :: Fixture -> [(Role, Step)] -> IO ()
script fixture steps =
  atomicModifyIORef' (fixtureSteps fixture) (\s -> (s <> steps, ()))

{- | Holds the Supervisor at the checkpoint the next time it reaches it: as a
service stopped there, unless the test lets it go ('releaseHold').
-}
holdAt :: Fixture -> Checkpoint -> IO ()
holdAt fixture checkpoint = do
  atomicModifyIORef' (fixtureHeld fixture) (const (False, ()))
  atomicModifyIORef' (fixtureReleased fixture) (const (False, ()))
  atomicModifyIORef' (fixtureHoldAt fixture) (const (Just checkpoint, ()))

-- | Lets the Supervisor held at its checkpoint go on.
releaseHold :: Fixture -> IO ()
releaseHold fixture =
  atomicModifyIORef' (fixtureReleased fixture) (const (True, ()))

-- | The prompts the role was given, in order.
promptsTo :: Fixture -> Role -> IO [T.Text]
promptsTo fixture role =
  fmap snd . L.filter ((== role) . fst) <$> readIORef (fixturePrompts fixture)

workspace :: Fixture -> Place -> FilePath
workspace fixture place =
  fixtureRoot fixture <> case place of
    DevelopmentOf project -> "/dev-" <> T.unpack (identityText project)
    Verifier slot -> "/verify-" <> show slot

fixtureMachinery :: Fixture -> Machinery
fixtureMachinery fixture =
  Machinery
    { holdDevelopment = \_ _ -> pure (Right ())
    , releaseDevelopment = \_ -> do
        atomicModifyIORef' (fixtureDevelopmentStops fixture) (\n -> (n + 1, ()))
        readIORef (fixtureDevelopmentStop fixture)
    , acquireVerifier = \slot token -> do
        removePathForcibly (workspace fixture (Verifier slot))
        atomicModifyIORef' (fixtureVerifiers fixture) (\n -> (n + 1, ()))
        atomicModifyIORef' (fixtureSlots fixture) (\s -> ((slot, token) : L.filter ((/= slot) . fst) s, ()))
        pure (Right ())
    , releaseVerifier = \slot token -> do
        current <- L.lookup slot <$> readIORef (fixtureSlots fixture)
        -- Only this lease's start of the slot is stopped: a later lease's VM is never touched.
        if maybe False (/= token) current
          then pure (Right ())
          else do
            settled <- exclusive (asRoot ["--settle", "check"] Nothing)
            removePathForcibly (workspace fixture (Verifier slot))
            atomicModifyIORef' (fixtureSlots fixture) (\s -> (L.filter ((/= slot) . fst) s, ()))
            pure (() <$ settled)
    , restoreIn = \place frames -> do
        let
          directory = workspace fixture place
          mode =
            case place of
              DevelopmentOf _ -> ["--restore", "--workspace", directory, "--owner", "engineer"]
              Verifier _ -> ["--restore", "--protect", "--workspace", directory]
        createDirectoryIfMissing True directory
        result <- exclusive (asRoot mode (Just frames))
        pure (() <$ result)
    , collectFrom = \place -> shared (guest (Just "engineer") ["--collect", "--workspace", workspace fixture place] Nothing)
    , generatedIn = \place -> either (const []) (T.lines . TE.decodeUtf8With lenientDecode) <$> asRoot ["--generated", "--workspace", workspace fixture place] Nothing
    , cleanIn = \place keep ->
        fmap (T.lines . TE.decodeUtf8With lenientDecode) <$> exclusive (asRoot (["--clean", "--workspace", workspace fixture place] <> L.concatMap (\k -> ["--keep", T.unpack k]) keep) Nothing)
    , intactIn = \place -> do
        result <- run ["python3", fixtureGuest fixture, "--intact", "--workspace", workspace fixture place] Nothing
        pure $ case result of
          Right r
            | resultOutcome r == Exited 0 -> Right []
            | resultOutcome r == Exited 5 -> Right (T.lines (TE.decodeUtf8With lenientDecode (resultStdout r)))
          other -> Left (either id (T.pack . show . resultOutcome) other)
    , programsAt = \_ programs ->
        fmap (foundPrograms . TE.decodeUtf8With lenientDecode) <$> asRoot ("--which" : fmap T.unpack programs) Nothing
    , checkIn = \slot command seconds -> do
        result <- shared (as (Just "check") ["timeout", "--kill-after=10", show seconds, "bash", "-c", "cd " <> workspace fixture (Verifier slot) <> " && " <> T.unpack command] Nothing)
        settled <- exclusive (asRoot ["--settle", "check"] Nothing)
        pure (either (\reason -> Left ("the check's processes could not be ended: " <> reason)) (const result) settled)
    , fetchFrom = \slot path output -> shared (transferArtifact "/usr/bin/setpriv" ["--reuid=check", "--regid=check", "--init-groups", "--", "python3", fixtureGuest fixture, "--fetch", T.unpack path, "--workspace", workspace fixture (Verifier slot)] output)
    , invoke = \place request shouldCancel -> do
        live <- readIORef (fixtureExchange fixture)
        case live of
          True
            | exchangeRuntime (requestExchange request) == "codex" ->
                let
                  user = case roleAccount (requestTools request) of
                    Engineer -> "engineer"
                    Checker -> "check"
                  runTool exchange call =
                    shared
                      ( guest
                          (Just user)
                          [ "--workspace"
                          , workspace fixture place
                          , "--invocation"
                          , T.unpack (exchangeName exchange)
                          , "--op"
                          , T.unpack (callOperation call)
                          , "--limit-seconds"
                          , "10"
                          , "--output-limit"
                          , "65536"
                          ]
                          (Just (callRequest call))
                      )
                in
                  invokeWith exchangeDeadlines (ToolPlace runTool (\_ _ -> pure ()) (pure (Right ()))) request shouldCancel
          True -> exchanged request
          False -> scripted (roleOf request) (workspace fixture place) request shouldCancel
    , converse = \view request shouldCancel -> do
        atomicModifyIORef' (fixtureViews fixture) (\v -> (v <> [view], ()))
        live <- readIORef (fixtureExchange fixture)
        -- Through the exchange, its tools are answered from the commit as in production.
        if live then converseLive exchangeDeadlines view request shouldCancel else scripted (if requestSystem request == bardSystem then Bard else Conversation) (viewRepository view) request shouldCancel
    , confirmEnded = \target name -> do
        atomicModifyIORef' (fixtureEnded fixture) (\a -> (a <> [exchangeName name], ()))
        atomicModifyIORef' (fixtureSettles fixture) (\a -> (a <> [target], ()))
        live <- readIORef (fixtureExchange fixture)
        if live
          then do
            -- Through the exchange, what it used is read as the service reads it ('recoveredUsage').
            confirmed <- confirmProviderEnded exchangeDeadlines name
            (used, cost) <- recoveredUsage name confirmed
            pure (Ended confirmed used cost)
          else (\confirmed -> Ended confirmed ReportedNone Nothing) <$> readIORef (fixtureConfirms fixture)
    , wantRuntimes = \_ -> pure ()
    , runtimeReady = \_ -> pure (Right ())
    , reached = \checkpoint -> do
        hold <- atomicModifyIORef' (fixtureHoldAt fixture) $ \armed ->
          if armed == Just checkpoint then (Nothing, True) else (armed, False)
        when hold $ do
          atomicModifyIORef' (fixtureHeld fixture) (const (True, ()))
          -- Held as a service stopped at this moment is (until its thread is stopped), unless let go.
          let
            waitForRelease = do
              released <- readIORef (fixtureReleased fixture)
              unless released (threadDelay 100000 >> waitForRelease)
          waitForRelease
    }
 where
  shared :: IO a -> IO a
  shared = sharedAccounts (fixtureAccounts fixture)
  exclusive :: IO a -> IO a
  exclusive = exclusiveAccounts (fixtureAccounts fixture)
  -- Through the exchange, watched until the invoker says how it ended (a receipt that is no proof leaves it unsettled).
  exchanged request = do
    prepared <- prepareRun request
    case prepared of
      Left reason -> pure (RoleResult (RoleFailed reason) (ReportedFinal noUsage) [] Nothing)
      Right () -> do
        let
          name = requestExchange request
          watch = do
            ending <- invocationEnding name
            stream <- readStream name
            started <- invocationStarted name
            case ending of
              Nothing -> threadDelay 200000 >> watch
              Just how
                | endingConfirmed how -> pure (RoleResult (endingOf how stream) (endingUsage how started (streamUsage stream)) (streamActivity stream) (endingCost how started (streamCostMicros stream)))
                | otherwise -> pure (RoleResult (RoleUnsettled "the provider's receipt is no proof that it ended") (streamUsage stream) (streamActivity stream) (streamCostMicros stream))
        watch
  roleOf request
    | requestSystem request == plannerSystem = Planner
    | requestSystem request == implementerSystem = Implementer
    | otherwise = Reviewer
  scripted role directory request shouldCancel = do
    atomicModifyIORef' (fixturePrompts fixture) (\p -> (p <> [(role, requestPrompt request)], ()))
    atomicModifyIORef' (fixtureTools fixture) (\p -> (p <> [(role, requestTools request)], ()))
    next <-
      atomicModifyIORef' (fixtureSteps fixture) $ \steps ->
        case L.break ((== role) . fst) steps of
          (before, (_, s) : after) -> (before <> after, Just s)
          _ -> (steps, Nothing)
    case next of
      Just s -> s directory shouldCancel
      Nothing -> pure (RoleResult (RoleFailed ("the test scripted no step for the " <> T.pack (show role))) (ReportedFinal noUsage) [] Nothing)
  asRoot =
    guest Nothing
  guest account args input = do
    result <- as account (["python3", fixtureGuest fixture] <> args) input
    pure $ case result of
      Right r | resultOutcome r == Exited 0 -> Right (resultStdout r)
      Right r -> Left (T.pack (show (resultOutcome r)) <> ": " <> TE.decodeUtf8With lenientDecode (resultStderr r))
      Left reason -> Left reason
  -- As root (this test's own user), or as the account, as sudo -u makes it in the VM.
  as account argv =
    run (maybe argv (\a -> ["setpriv", "--reuid=" <> a, "--regid=" <> a, "--init-groups", "--"] <> argv) account)
  run argv input = do
    cancel <- newCancel
    let
      spec =
        RunSpec
          { runArgv = fmap T.pack argv
          , runDirectory = "/"
          , runEnvironment = runnerEnvironment "/tmp"
          , runLimits = Limits {limitWallMillis = 120000, limitStdoutBytes = 64 * 1048576, limitStderrBytes = 262144}
          }
    maybe (runDirect cancel spec) (runDirectInput cancel spec) input

usage :: Usage
usage =
  Usage 1000 200 0 0

-- | Answers at once with this value.
answering :: Aeson.Value -> Step
answering value _ _ =
  pure (RoleResult (RoleAnswered value) (ReportedFinal usage) ["answered"] Nothing)

-- | Answers at once, reporting this many output tokens.
answeringCostly :: Int -> Aeson.Value -> Step
answeringCostly tokens value _ _ =
  pure (RoleResult (RoleAnswered value) (ReportedFinal (Usage 0 tokens 0 0)) ["answered"] Nothing)

-- | Answers at once, the provider reporting no usage.
answeringUnmetered :: Aeson.Value -> Step
answeringUnmetered value _ _ =
  pure (RoleResult (RoleAnswered value) ReportedNone ["answered"] Nothing)

-- | Writes the files into the workspace (as the Implementer's tools would), then answers.
writing :: [(FilePath, T.Text)] -> Aeson.Value -> Step
writing files value directory cancel = do
  for_ files $ \(path, content) -> do
    let
      full = directory <> "/" <> path
    createDirectoryIfMissing True (takeDirectory full)
    BS.writeFile full (TE.encodeUtf8 content)
  answering value directory cancel

-- | An answer that is not of the role's shape.
unreadableAnswer :: Step
unreadableAnswer =
  answering (Aeson.object ["unexpected" .= True])

-- | Runs until the Supervisor cancels it (a person's Stop or Pause), as a long invocation would.
waitingForCancel :: IORef Bool -> Step
waitingForCancel started _ shouldCancel = do
  atomicModifyIORef' started (const (True, ()))
  let
    loop = do
      stop <- shouldCancel (Just usage)
      -- Cancelled before its result: only part of its usage was reported.
      if stop then pure (RoleResult RoleCancelled (ReportedPartial usage) [] Nothing) else threadDelay 100000 >> loop
  loop

-- | The provider could not run the role (its result says so, and that nothing was used).
providerFailure :: T.Text -> Step
providerFailure reason _ _ =
  pure (RoleResult (RoleFailed reason) (ReportedFinal noUsage) [] Nothing)

-- | The invocation's end could not be confirmed (the provider, or a process it started, did not stop).
unsettledEnd :: Step
unsettledEnd _ _ =
  pure (RoleResult (RoleUnsettled "a process of the role did not end") (ReportedPartial usage) [] Nothing)

{- | A Contract as a test writes it. With protected tests, its one
requirement (fulfilling the Work Unit's first criterion) is a behavior change
with a positive and a negative case, both shown by the first check and
encoded by every test; without, it is not a behavior change. The scope names
the files the Implementer may change.
-}
data ContractSpec
  = ContractSpec
  { specChecks :: [(T.Text, T.Text)]
  , specTests :: [(T.Text, T.Text)]
  , specArtifact :: Maybe T.Text
  , specScope :: [T.Text]
  , specSupersessions :: [(T.Text, T.Text)]
  , specFulfils :: [T.Text]
  , specFailsWith :: Maybe T.Text
  {- ^ the failure the behavior check (the first, when there are tests)
  states. Nothing: its command is given as written, followed by printing
  @not done: NAME@ when it fails, and that is the failure it states
  -}
  , specOutputs :: [(T.Text, [T.Text])]
  -- ^ what a check (by name) builds for later checks
  }

contract :: [(T.Text, T.Text)] -> [(T.Text, T.Text)] -> [T.Text] -> ContractSpec
contract checks tests scope =
  ContractSpec
    { specChecks = checks
    , specTests = tests
    , specArtifact = Nothing
    , specScope = scope
    , specSupersessions = []
    , specFulfils = ["W1"]
    , specFailsWith = Nothing
    , specOutputs = []
    }

contractJson :: ContractSpec -> Aeson.Value
contractJson spec =
  Aeson.object $
    [ "summary" .= ("Do the work." :: T.Text)
    , "requirements" .= [Aeson.object ["id" .= ("R1" :: T.Text), "text" .= ("it works" :: T.Text), "behavior" .= behavior, "fulfils" .= specFulfils spec]]
    , "cases"
        .= [ Aeson.object ["id" .= ("A1" :: T.Text), "requirement" .= ("R1" :: T.Text), "polarity" .= ("positive" :: T.Text), "text" .= ("the checks pass" :: T.Text)]
           , Aeson.object ["id" .= ("A2" :: T.Text), "requirement" .= ("R1" :: T.Text), "polarity" .= ("negative" :: T.Text), "text" .= ("bad input is refused" :: T.Text)]
           ]
    , "tests" .= [Aeson.object ["path" .= p, "content" .= c, "covers" .= cases] | (p, c) <- specTests spec]
    , "checks" .= [Aeson.object (checkPairs (i == (0 :: Int)) n c <> outputsOf n) | (i, (n, c)) <- L.zip [0 ..] (specChecks spec)]
    , "scope" .= specScope spec
    , "notes" .= ("" :: T.Text)
    , "supersessions" .= [Aeson.object ["obligation" .= o, "justification" .= j] | (o, j) <- specSupersessions spec]
    ]
      <> maybe [] (\a -> ["artifact" .= a]) (specArtifact spec)
 where
  behavior = not (L.null (specTests spec))
  cases = ["A1", "A2"] :: [T.Text]
  outputsOf name =
    maybe [] (\outputs -> ["outputs" .= outputs]) (L.lookup name (specOutputs spec))
  checkPairs first name command
    | first && behavior =
        case specFailsWith spec of
          Just stated -> ["name" .= name, "command" .= command, "covers" .= cases, "fails_with" .= stated]
          Nothing ->
            [ "name" .= name
            , "command" .= ("( " <> command <> " ) || { echo 'not done: " <> name <> "'; exit 1; }")
            , "covers" .= cases
            , "fails_with" .= ("not done: " <> name)
            ]
    | first = ["name" .= name, "command" .= command, "covers" .= cases]
    | otherwise = ["name" .= name, "command" .= command, "covers" .= ([] :: [T.Text])]

implementerJson :: T.Text -> T.Text -> Aeson.Value
implementerJson outcome detail =
  Aeson.object ["outcome" .= outcome, "summary" .= ("I did it." :: T.Text), "detail" .= detail]

reviewJson :: T.Text -> [T.Text] -> Aeson.Value
reviewJson verdict blocking =
  Aeson.object
    [ "verdict" .= verdict
    , "summary" .= ("Reviewed." :: T.Text)
    , "findings" .= [Aeson.object ["severity" .= ("blocking" :: T.Text), "detail" .= b] | b <- blocking]
    ]

-- | An accepting review that rules on the Contract's numbered refinements: (number, upheld, reason).
ruledJson :: [(Int, Bool, T.Text)] -> Aeson.Value
ruledJson rulings =
  Aeson.object
    [ "verdict" .= ("accept" :: T.Text)
    , "summary" .= ("Reviewed." :: T.Text)
    , "findings" .= ([] :: [Aeson.Value])
    , "refinements" .= [Aeson.object ["refinement" .= n, "upheld" .= upheld, "reason" .= reason] | (n, upheld, reason) <- rulings]
    ]
