{-# LANGUAGE OverloadedStrings #-}

{- | A deterministic machinery for the Supervisor's integration tests.

Its "VMs" are directories of this machine, and every workspace operation is
the real guest executor (@runtime/vm/guest-exec@) run on them: restore,
collect, ignored files, fetch. Checks run with bash in the verifier's
directory and report their real exit status. Only the roles are scripted:
each invocation takes the next step scripted for its role, which may change
the workspace as a role's tools would, and answers as the provider would.
-}
module Lockstep.Support.Engine
  ( Fixture (..)
  , newFixture
  , fixtureMachinery
  , Step
  , script
  , answering
  , answeringCostly
  , writing
  , unreadableAnswer
  , waitingForCancel
  , providerFailure
  , promptsTo
  , contractJson
  , implementerJson
  , reviewJson
  , workspace
  ) where

import Control.Concurrent (threadDelay)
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
import Text.Show (show)

import Lockstep.Effects.Process (RunResult (..), newCancel, runDirect, runDirectInput)
import Lockstep.Effects.Provider (RoleRequest (..))
import Lockstep.Engine.Machinery (Machinery (..), Place (..), RoleEnding (..), RoleResult (..))
import Lockstep.Engine.Prompts (implementerSystem, plannerSystem)
import Lockstep.Kernel.Engineering (Role (..), Usage (..))
import Lockstep.Kernel.Identity (ProjectId (..), identityText)
import Lockstep.Kernel.Runner (Limits (..), RunOutcome (..), RunSpec (..), runnerEnvironment)

-- | What one invocation does: given its workspace and the cancel question, it ends somehow.
type Step = FilePath -> (Maybe Usage -> IO Bool) -> IO RoleResult

data Fixture
  = Fixture
  { fixtureRoot :: FilePath
  , fixtureSteps :: IORef [(Role, Step)]
  , fixturePrompts :: IORef [(Role, T.Text)]
  , fixtureVerifiers :: IORef Int
  -- ^ how many times a fresh verifier was made
  , fixtureAbandoned :: IORef [T.Text]
  , fixtureGuest :: FilePath
  }

newFixture :: FilePath -> IO Fixture
newFixture root = do
  createDirectoryIfMissing True root
  guest <- makeAbsolute "runtime/vm/guest-exec"
  Fixture root <$> newIORef [] <*> newIORef [] <*> newIORef 0 <*> newIORef [] <*> pure guest

-- | Adds steps for roles, taken in order (each role's own steps in the order given).
script :: Fixture -> [(Role, Step)] -> IO ()
script fixture steps =
  atomicModifyIORef' (fixtureSteps fixture) (\s -> (s <> steps, ()))

-- | The prompts the role was given, in order.
promptsTo :: Fixture -> Role -> IO [T.Text]
promptsTo fixture role =
  fmap snd . L.filter ((== role) . fst) <$> readIORef (fixturePrompts fixture)

workspace :: Fixture -> Place -> FilePath
workspace fixture place =
  fixtureRoot fixture <> case place of
    DevelopmentOf project -> "/dev-" <> T.unpack (identityText project)
    Verifier -> "/verify"

fixtureMachinery :: Fixture -> Machinery
fixtureMachinery fixture =
  Machinery
    { holdDevelopment = const (pure (Right ()))
    , releaseDevelopment = const (pure ())
    , acquireVerifier = do
        removePathForcibly (workspace fixture Verifier)
        atomicModifyIORef' (fixtureVerifiers fixture) (\n -> (n + 1, ()))
        pure (Right ())
    , releaseVerifier = removePathForcibly (workspace fixture Verifier)
    , restoreIn = \place frames -> do
        result <- guest place ["--restore"] (Just frames)
        pure (() <$ result)
    , collectFrom = \place -> guest place ["--collect"] Nothing
    , ignoredIn = \place -> either (const []) (T.lines . TE.decodeUtf8With lenientDecode) <$> guest place ["--ignored"] Nothing
    , checkIn = \command seconds -> do
        createDirectoryIfMissing True (workspace fixture Verifier)
        run ["timeout", "--kill-after=10", show seconds, "bash", "-c", "cd " <> workspace fixture Verifier <> " && " <> T.unpack command] Nothing
    , fetchFrom = \path -> guest Verifier ["--fetch", T.unpack path] Nothing
    , invoke = \place request shouldCancel -> do
        let
          role
            | requestSystem request == plannerSystem = Planner
            | requestSystem request == implementerSystem = Implementer
            | otherwise = Reviewer
        atomicModifyIORef' (fixturePrompts fixture) (\p -> (p <> [(role, requestPrompt request)], ()))
        next <-
          atomicModifyIORef' (fixtureSteps fixture) $ \steps ->
            case L.break ((== role) . fst) steps of
              (before, (_, s) : after) -> (before <> after, Just s)
              _ -> (steps, Nothing)
        case next of
          Just s -> s (workspace fixture place) shouldCancel
          Nothing -> pure (RoleResult (RoleFailed ("the test scripted no step for the " <> T.pack (show role))) Nothing [])
    , abandonInvocation = \name -> atomicModifyIORef' (fixtureAbandoned fixture) (\a -> (a <> [name], ()))
    }
 where
  guest place args input = do
    let
      directory = workspace fixture place
    createDirectoryIfMissing True directory
    result <- run (["python3", fixtureGuest fixture] <> args <> ["--workspace", directory]) input
    pure $ case result of
      Right r | resultOutcome r == Exited 0 -> Right (resultStdout r)
      Right r -> Left (T.pack (show (resultOutcome r)) <> ": " <> TE.decodeUtf8With lenientDecode (resultStderr r))
      Left reason -> Left reason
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
  pure (RoleResult (RoleAnswered value) (Just usage) ["answered"])

-- | Answers at once, reporting this many output tokens.
answeringCostly :: Int -> Aeson.Value -> Step
answeringCostly tokens value _ _ =
  pure (RoleResult (RoleAnswered value) (Just (Usage 0 tokens 0 0)) ["answered"])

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
      if stop then pure (RoleResult RoleCancelled (Just usage) []) else threadDelay 100000 >> loop
  loop

-- | The provider could not run the role.
providerFailure :: T.Text -> Step
providerFailure reason _ _ =
  pure (RoleResult (RoleFailed reason) Nothing [])

contractJson :: [(T.Text, T.Text)] -> [(T.Text, T.Text)] -> Maybe T.Text -> Aeson.Value
contractJson checks tests artifact =
  Aeson.object $
    [ "summary" .= ("Do the work." :: T.Text)
    , "scope" .= (["everything"] :: [T.Text])
    , "requirements" .= (["it works"] :: [T.Text])
    , "acceptance" .= (["the checks pass", "bad input is refused"] :: [T.Text])
    , "tests" .= [Aeson.object ["path" .= p, "content" .= c] | (p, c) <- tests]
    , "checks" .= [Aeson.object ["name" .= n, "command" .= c] | (n, c) <- checks]
    , "notes" .= ("" :: T.Text)
    ]
      <> maybe [] (\a -> ["artifact" .= a]) artifact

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
