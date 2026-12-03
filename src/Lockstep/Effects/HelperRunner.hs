{- | The container runner's client in the service (contract C-P4.2 R4; DG-17
D-17.1(a)). It prepares a run directory under the helper's runner channel,
writes the argument vector and the protected paths, signs a request, and
waits for the helper's signed result. The container, its image, mounts,
options, network and limits are the helper's; nothing here can choose them.

A run with no result in time, or one the helper reports interrupted, has an
unknown outcome ('HelperNoResult', 'HelperInterrupted'); the caller must not
run it again by itself.
-}
module Lockstep.Effects.HelperRunner
  ( RunnerChannel
  , openRunnerChannel
  , runnerDirectory
  , PreparedRun (..)
  , prepareRun
  , HelperFailure (..)
  , helperFailureCode
  , submitRun
  , requestCancel
  , sendCancel
  , interpretResult
  , AttestExchange (..)
  , requestAttestation
  , resultLimitBytes
  ) where

import Control.Concurrent (threadDelay)
import Control.Exception (IOException, finally, try)
import Control.Monad (unless)
import Crypto.Hash (SHA256 (SHA256), hashWith)
import Crypto.Random (getRandomBytes)
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BS8
import Data.Char qualified as Char
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time.Clock.POSIX (getPOSIXTime)
import Flipstone.Prelude
import System.Directory (createDirectory, doesFileExist, removeFile, renameFile)
import System.IO (FilePath, IOMode (ReadMode), hClose, hFileSize, withFile)
import System.Posix.IO (OpenFileFlags (creat, exclusive), OpenMode (WriteOnly), defaultFileFlags, fdToHandle, openFd)
import Text.Read (readMaybe)
import Text.Show (Show)

import Lockstep.Effects.Process (RunResult (..))
import Lockstep.Foundation.ControlProtocol (ChannelKey, parseChannelKey, parseRequestId)
import Lockstep.Foundation.RunnerProtocol
  ( RunProfile
  , RunnerOp (..)
  , RunnerRequest (..)
  , RunnerResult (..)
  , decodeRunnerResult
  , encodeRunnerRequest
  , isRunName
  , resultField
  )
import Lockstep.Kernel.GitBasis (protectedPathValid)
import Lockstep.Kernel.Runner (RoleKind (RoleCommand), RunOutcome (..), RunSpec (..), Stream (..), checkSpec, roleLimits)

data RunnerChannel
  = RunnerChannel FilePath ChannelKey

runnerDirectory :: RunnerChannel -> FilePath
runnerDirectory (RunnerChannel dir _) =
  dir

-- | The channel at the directory the helper made (@LOCKSTEP_RUNNER_DIR@).
openRunnerChannel :: FilePath -> IO (Either T.Text RunnerChannel)
openRunnerChannel dir = do
  bytes <- try (BS.readFile (dir <> "/channel.key")) :: IO (Either IOException BS.ByteString)
  pure $
    case either (const Nothing) parseChannelKey bytes of
      Just key -> Right (RunnerChannel dir key)
      Nothing -> Left (T.pack "runner-unavailable")

data PreparedRun
  = PreparedRun
  { preparedName :: T.Text
  , preparedTree :: FilePath
  , preparedInput :: FilePath
  , preparedOutput :: FilePath
  }
  deriving (Eq, Show)

-- | A new run directory with empty @tree@, @input@ and @output@.
prepareRun :: RunnerChannel -> IO PreparedRun
prepareRun channel = do
  name <- randomHex
  let
    dir = runnerDirectory channel <> "/work/" <> T.unpack name
  createDirectory dir
  traverse_ (\d -> createDirectory (dir <> "/" <> d)) ["tree", "input", "output"]
  pure (PreparedRun name (dir <> "/tree") (dir <> "/input") (dir <> "/output"))

data HelperFailure
  = HelperRefused T.Text
  | HelperInterrupted
  | HelperNoResult
  | HelperResultInvalid T.Text
  | HelperRequestInvalid T.Text
  deriving (Eq, Show)

helperFailureCode :: HelperFailure -> T.Text
helperFailureCode failure =
  case failure of
    HelperRefused reason -> T.pack "helper-refused " <> reason
    HelperInterrupted -> T.pack "helper-interrupted"
    HelperNoResult -> T.pack "helper-no-result"
    HelperResultInvalid code -> T.pack "helper-result-invalid " <> code
    HelperRequestInvalid code -> T.pack "helper-request-invalid " <> code

{- | Submits a prepared run and waits up to the given seconds for its result.
Protected paths are relative to the tree; the helper mounts each read-only.
-}
submitRun :: RunnerChannel -> PreparedRun -> RunProfile -> [T.Text] -> [T.Text] -> Int -> IO (Either HelperFailure RunResult)
submitRun channel prepared profile argv protected waitSeconds =
  case checkSpec (RunSpec argv (T.pack "/work/tree") [] (roleLimits RoleCommand)) of
    Left code -> pure (Left (HelperRequestInvalid code))
    Right _
      | not (L.all validProtected protected) -> pure (Left (HelperRequestInvalid (T.pack "protected-invalid")))
      | otherwise -> do
          let
            dir = runnerDirectory channel <> "/work/" <> T.unpack (preparedName prepared)
            argvBytes = BS.concat [TE.encodeUtf8 a <> BS8.pack "\NUL" | a <- argv]
          -- Nothing is sent yet: a failure here is a refusal, not an unknown outcome.
          written <-
            try $ do
              BS.writeFile (dir <> "/argv") argvBytes
              unless (L.null protected) (BS.writeFile (dir <> "/protected") (TE.encodeUtf8 (T.unlines protected)))
          sent <-
            case written of
              Left (_ :: IOException) -> pure (Left (HelperRequestInvalid (T.pack "run-files-unwritable")))
              Right () -> send channel (RunOp profile) (preparedName prepared) (Just (sha256Hex argvBytes))
          case sent of
            Left failure -> pure (Left failure)
            Right rid -> do
              result <- awaitResult channel rid (waitSeconds * 10)
              case result of
                Left failure -> pure (Left failure)
                Right r -> do
                  out <- readOrEmpty (dir <> "/stdout")
                  err <- readOrEmpty (dir <> "/stderr")
                  pure (interpretResult r out err)

{- | C-P4.R2 R2-W: asks the helper to stop the run and does not wait for its
answer (for a caller that is itself being stopped).
-}
sendCancel :: RunnerChannel -> T.Text -> IO ()
sendCancel channel name =
  void (send channel CancelOp name Nothing)

-- | Asks the helper to stop the run; its own result then reports @cancelled@.
requestCancel :: RunnerChannel -> T.Text -> IO (Either HelperFailure ())
requestCancel channel name = do
  sent <- send channel CancelOp name Nothing
  case sent of
    Left failure -> pure (Left failure)
    Right rid -> do
      result <- awaitResult channel rid 100
      pure $ case result of
        Left failure -> Left failure
        Right r
          | runnerOutcome r == T.pack "ok" -> Right ()
          | otherwise -> Left (HelperRefused (runnerReason r))

{- | Phase 6 Update 8C (R1): one host-boundary attestation asked of the helper:
a fresh challenge, signed like every request; the helper's signed answer, with
the challenge it must repeat. Waits up to the given tenths of a second. The
answer is only read here; 'Lockstep.Effects.HostBoundary.helperAttestation'
decides what it shows.
-}
data AttestExchange
  = AttestExchange
  { exchangeChallenge :: T.Text
  , exchangeResult :: RunnerResult
  }
  deriving (Eq, Show)

requestAttestation :: RunnerChannel -> Int -> IO (Either HelperFailure AttestExchange)
requestAttestation channel ticks = do
  challenge <- randomHex
  sent <- send channel AttestOp challenge Nothing
  case sent of
    Left failure -> pure (Left failure)
    Right rid -> do
      answer <- awaitResult channel rid ticks
      -- Asked every engine pass: its answer is removed once read (the helper never answers an id twice), and a request
      -- left unanswered is withdrawn, so a restarted helper does not work through a backlog (review P11).
      void (try (removeFile (runnerDirectory channel <> "/results/" <> T.unpack rid <> ".res")) :: IO (Either IOException ()))
      void (try (removeFile (runnerDirectory channel <> "/requests/" <> T.unpack rid <> ".rreq")) :: IO (Either IOException ()))
      pure (AttestExchange challenge <$> answer)

-- | The largest signed result the service reads (a result is a few short lines); a larger file is invalid.
resultLimitBytes :: Integer
resultLimitBytes =
  16384

send :: RunnerChannel -> RunnerOp -> T.Text -> Maybe T.Text -> IO (Either HelperFailure T.Text)
send (RunnerChannel dir key) op name digest = do
  ridText <- randomHex
  now <- getPOSIXTime
  case parseRequestId ridText of
    Nothing -> pure (Left (HelperRequestInvalid (T.pack "request-id")))
    Just rid
      | not (isRunName name) -> pure (Left (HelperRequestInvalid (T.pack "run-name")))
      | otherwise -> do
          let
            bytes = encodeRunnerRequest key (RunnerRequest rid (floor now) op name digest)
            temporary = dir <> "/requests/." <> T.unpack ridText
          -- Made 0600 from the start; the request exists for the helper only once renamed.
          placed <-
            try $ do
              fd <- openFd temporary WriteOnly defaultFileFlags {creat = Just 0o600, exclusive = True}
              h <- fdToHandle fd
              BS.hPut h bytes `finally` hClose h
              renameFile temporary (dir <> "/requests/" <> T.unpack ridText <> ".rreq")
          pure $ case placed of
            Left (_ :: IOException) -> Left (HelperRequestInvalid (T.pack "request-unwritable"))
            Right () -> Right ridText

awaitResult :: RunnerChannel -> T.Text -> Int -> IO (Either HelperFailure RunnerResult)
awaitResult (RunnerChannel dir key) rid ticks = do
  let
    path = dir <> "/results/" <> T.unpack rid <> ".res"
    loop n = do
      -- The helper places a result whole (rename); a read that fails is retried until the time is up.
      read' <- try (doesFileExist path >>= \present -> if present then Just <$> readBounded path else pure Nothing)
      case read' of
        Right (Just Nothing) -> pure (Left (HelperResultInvalid (T.pack "too-large")))
        Right (Just (Just bytes)) ->
          pure $ case decodeRunnerResult key bytes of
            Left _ -> Left (HelperResultInvalid (T.pack "unsigned"))
            Right r
              | runnerResultId r /= rid -> Left (HelperResultInvalid (T.pack "wrong-id"))
              | otherwise -> Right r
        Right Nothing -> next n
        Left (_ :: IOException) -> next n
    next n =
      if n <= 0
        then pure (Left HelperNoResult)
        else threadDelay 100000 >> loop (n - 1 :: Int)
  loop ticks

-- | The file's bytes, or nothing when it is larger than 'resultLimitBytes' (never read whole then).
readBounded :: FilePath -> IO (Maybe BS.ByteString)
readBounded path =
  withFile path ReadMode $ \h -> do
    size <- hFileSize h
    if size > resultLimitBytes
      then pure Nothing
      else Just <$> BS.hGet h (fromIntegral size)

{- | The run's result from the signed result and the two captured streams,
whose digests must match the signed ones.
-}
interpretResult :: RunnerResult -> BS.ByteString -> BS.ByteString -> Either HelperFailure RunResult
interpretResult result out err =
  case runnerOutcome result of
    o | o == T.pack "refused" -> Left (HelperRefused (runnerReason result))
    o | o == T.pack "interrupted" -> Left HelperInterrupted
    o -> do
      outcome <- outcomeOf o
      outBytes <- number "stdout-bytes"
      errBytes <- number "stderr-bytes"
      if resultField (T.pack "stdout-sha256") result /= Just (sha256Hex out)
        || resultField (T.pack "stderr-sha256") result /= Just (sha256Hex err)
        then Left (HelperResultInvalid (T.pack "output-digest"))
        else
          Right
            RunResult
              { resultOutcome = outcome
              , resultStdout = out
              , resultStderr = err
              , resultStdoutBytes = outBytes
              , resultStderrBytes = errBytes
              , resultMillis = fromIntegral (max 0 (runnerFinished result - runnerStarted result) * 1000)
              , resultDescendantsKilled = False
              }
 where
  number :: String -> Either HelperFailure Int
  number name =
    maybe (Left (HelperResultInvalid (T.pack name))) Right (resultField (T.pack name) result >>= readMaybe . T.unpack)
  limits :: Maybe (Int, Int)
  limits =
    case fmap T.words (resultField (T.pack "limits") result) of
      Just [_, o, e] -> (,) <$> readMaybe (T.unpack o) <*> readMaybe (T.unpack e)
      _ -> Nothing
  outcomeOf o
    | o == T.pack "exited" = Exited <$> number "exit"
    | o == T.pack "timed-out" = Right TimedOut
    | o == T.pack "cancelled" = Right Cancelled
    | o == T.pack "launch-failed" = Right (LaunchFailed (T.pack "container"))
    -- C-P4.L L3: the code the helper's egress boundary gave, a short lower-case word.
    | o == T.pack "provider-stopped" =
        case resultField (T.pack "provider-stop") result of
          Just code
            | not (T.null code) && T.length code <= 40 && T.all (\c -> Char.isAsciiLower c || c == '-') code ->
                Right (ProviderStopped code)
          _ -> Left (HelperResultInvalid (T.pack "provider-stop"))
    | o == T.pack "output-limit" = do
        outBytes <- number "stdout-bytes"
        case limits of
          Just (outLimit, _) | outBytes > (outLimit :: Int) -> Right (OutputLimit Stdout)
          Just _ -> Right (OutputLimit Stderr)
          Nothing -> Left (HelperResultInvalid (T.pack "limits"))
    | otherwise = Left (HelperResultInvalid (T.pack "outcome"))

-- | C-P4.R1 R-P1: the Kernel's one rule for protected paths.
validProtected :: T.Text -> Bool
validProtected =
  protectedPathValid

readOrEmpty :: FilePath -> IO BS.ByteString
readOrEmpty path =
  fromRight BS.empty <$> (try (BS.readFile path) :: IO (Either IOException BS.ByteString))

sha256Hex :: BS.ByteString -> T.Text
sha256Hex bytes =
  TE.decodeLatin1 (convertToBase Base16 (hashWith SHA256 bytes))

randomHex :: IO T.Text
randomHex = do
  bytes <- getRandomBytes 16 :: IO BS.ByteString
  pure (TE.decodeLatin1 (convertToBase Base16 bytes))
