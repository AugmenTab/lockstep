{- | The service's side of the provider container (@runtime/provider/invoker@).

The two share only the exchange volume. An invocation is a directory there
that the service prepares and the invoker claims: it runs the pinned Claude
Code CLI with the owner's subscription sign-in, which never leaves the
provider container, and writes the CLI's event stream and how it ended. The
CLI's only tools are the tool bridge's, whose requests the service answers
('pendingToolCalls', 'answerToolCall') by running them in a VM. The service
never starts a model call anywhere else, and never with another account.
-}
module Lockstep.Effects.Provider
  ( exchangeRoot
  , RoleRequest (..)
  , prepareRun
  , prepareStatus
  , prepareLogin
  , sendLoginCode
  , cancelInvocation
  , Ending (..)
  , endingConfirmed
  , invocationEnding
  , Stream (..)
  , readStream
  , ToolCall (..)
  , pendingToolCalls
  , HostOutcome (..)
  , answerToolCall
  , rawOutput
  , removeInvocation
  ) where

import Control.Exception (IOException, try)
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BS8
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Scientific qualified as Scientific
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Vector qualified as Vector
import Flipstone.Prelude
import System.Directory (createDirectory, doesFileExist, listDirectory, removeDirectoryRecursive, renameFile)
import System.IO (FilePath)
import System.Posix.Files (setFileMode)
import Text.Read (readMaybe)
import Text.Show (show)

import Lockstep.Kernel.Engineering (Effort, Model, Reported (..), Usage (..), effortText, modelText)

exchangeRoot :: FilePath
exchangeRoot =
  "/exchange/invocations"

directory :: T.Text -> FilePath
directory name =
  exchangeRoot <> "/" <> T.unpack name

-- | What one role's invocation runs with: all of it recorded with the invocation.
data RoleRequest
  = RoleRequest
  { requestExchange :: T.Text
  , requestModel :: Model
  , requestEffort :: Maybe Effort
  , requestTools :: [T.Text]
  , requestSchema :: Aeson.Value
  , requestSystem :: T.Text
  , requestPrompt :: T.Text
  , requestTimeoutSeconds :: Int
  }

-- | A directory and file the provider (its own user, the exchange's group) can use.
makeShared :: FilePath -> IO ()
makeShared path = do
  createDirectory path
  setFileMode path 0o2770

writeShared :: FilePath -> BS.ByteString -> IO ()
writeShared path bytes = do
  BS.writeFile (path <> ".partial") bytes
  setFileMode (path <> ".partial") 0o660
  renameFile (path <> ".partial") path

-- | The request is written last: the invoker claims only a complete invocation.
prepare :: T.Text -> [(FilePath, BS.ByteString)] -> Aeson.Value -> IO (Either T.Text ())
prepare name files request = do
  made <- try $ do
    makeShared (directory name)
    for_ files $ \(file, bytes) -> writeShared (directory name <> "/" <> file) bytes
    writeShared (directory name <> "/request.json") (LBS.toStrict (Aeson.encode request))
  pure $ case made of
    Left (e :: IOException) -> Left (T.pack "the exchange could not be written: " <> T.take 200 (T.pack (show e)))
    Right () -> Right ()

prepareRun :: RoleRequest -> IO (Either T.Text ())
prepareRun request = do
  let
    name = requestExchange request
  channel <- try $ do
    makeShared (directory name)
    makeShared (directory name <> "/channel")
    makeShared (directory name <> "/channel/requests")
    makeShared (directory name <> "/channel/results")
  case channel of
    Left (e :: IOException) -> pure (Left (T.pack "the exchange could not be written: " <> T.take 200 (T.pack (show e))))
    Right () -> do
      made <- try $ do
        writeShared (directory name <> "/prompt.txt") (TE.encodeUtf8 (requestPrompt request))
        writeShared
          (directory name <> "/request.json")
          ( LBS.toStrict . Aeson.encode . Aeson.object $
              [ (Key.fromString "v", Aeson.Number 1)
              , (Key.fromString "kind", Aeson.String (T.pack "run"))
              , (Key.fromString "model", Aeson.String (modelText (requestModel request)))
              , (Key.fromString "tools", Aeson.toJSON (requestTools request))
              , (Key.fromString "schema", requestSchema request)
              , (Key.fromString "system", Aeson.String (requestSystem request))
              , (Key.fromString "timeout_seconds", Aeson.toJSON (requestTimeoutSeconds request))
              ]
                <> [(Key.fromString "effort", Aeson.String (effortText e)) | Just e <- [requestEffort request]]
          )
      pure $ case made of
        Left (e :: IOException) -> Left (T.pack "the exchange could not be written: " <> T.take 200 (T.pack (show e)))
        Right () -> Right ()

-- | @claude auth status --json@ in the provider container.
prepareStatus :: T.Text -> IO (Either T.Text ())
prepareStatus name =
  prepare name [] (simple "status" 60)

-- | @claude auth login --claudeai@; the page shows what it prints and sends the owner's code.
prepareLogin :: T.Text -> IO (Either T.Text ())
prepareLogin name =
  prepare name [] (simple "login" 900)

simple :: String -> Int -> Aeson.Value
simple kind timeout =
  Aeson.object
    [ (Key.fromString "v", Aeson.Number 1)
    , (Key.fromString "kind", Aeson.String (T.pack kind))
    , (Key.fromString "timeout_seconds", Aeson.toJSON timeout)
    ]

sendLoginCode :: T.Text -> T.Text -> IO ()
sendLoginCode name code =
  writeShared (directory name <> "/code") (TE.encodeUtf8 (T.strip code))

-- | Asks the invoker to stop the invocation's process group.
cancelInvocation :: T.Text -> IO ()
cancelInvocation name =
  void (try (writeShared (directory name <> "/cancel") (BS8.pack "cancel\n")) :: IO (Either IOException ()))

-- | How the invoker says an invocation ended (@exit.json@).
data Ending
  = EndedExited Int
  | EndedCancelled
  | EndedTimedOut
  | -- | the provider container stopped while it ran: the process is gone, its effect unknown
    EndedLost
  | EndedRefused T.Text
  | {- | an @exit.json@ that cannot be read, or does not say the invocation's
    processes are gone (@"settled": true@): not proof that it ended
    -}
    EndedUnknown
  deriving (Eq)

{- | Whether the ending proves the invocation ended: the invoker read it and
said every process it started is gone (R2-B6). An unreadable receipt proves
nothing.
-}
endingConfirmed :: Ending -> Bool
endingConfirmed ending =
  ending /= EndedUnknown

-- | Nothing while it runs (or has not been claimed yet).
invocationEnding :: T.Text -> IO (Maybe Ending)
invocationEnding name = do
  let
    path = directory name <> "/exit.json"
  exists <- doesFileExist path
  if not exists
    then pure Nothing
    else do
      bytes <- BS.readFile path
      pure . Just $ case Aeson.decodeStrict bytes of
        Just (Aeson.Object o)
          | KeyMap.lookup (Key.fromString "settled") o == Just (Aeson.Bool True) ->
              case textAt "outcome" o of
                Just t
                  | t == T.pack "exited" -> maybe EndedUnknown EndedExited (intAt "code" o)
                  | t == T.pack "cancelled" -> EndedCancelled
                  | t == T.pack "timed-out" -> EndedTimedOut
                  | t == T.pack "lost" -> EndedLost
                  | t == T.pack "refused" -> EndedRefused (fromMaybe T.empty (textAt "detail" o))
                _ -> EndedUnknown
        _ -> EndedUnknown

-- | What the CLI's stream says so far.
data Stream
  = Stream
  { streamUsage :: Reported
  {- ^ the result's total if it has one (final), else the sum over the
  messages reported so far (partial: at least that much), else none
  -}
  , streamAnswer :: Maybe Aeson.Value
  -- ^ the structured answer of a successful result
  , streamResult :: Maybe T.Text
  -- ^ the result's subtype (@success@, @error_max_turns@, …)
  , streamResultText :: T.Text
  , streamActivity :: [T.Text]
  -- ^ the latest steps, most recent last
  }

{- | The stream-json events: each assistant message's usage (counted once per
message, the last report of it), the tools it called, and the result.
-}
readStream :: T.Text -> IO Stream
readStream name = do
  let
    path = directory name <> "/events.jsonl"
  exists <- doesFileExist path
  bytes <- if exists then BS.readFile path else pure BS.empty
  let
    events = mapMaybe Aeson.decodeStrict (BS8.lines bytes)
    objects = [o | Aeson.Object o <- events]
    messages = Map.fromList [(i, u) | o <- objects, textAt "type" o == Just (T.pack "assistant"), Just m <- [objectAt "message" o], Just i <- [textAt "id" m], Just u <- [usageOf m]]
    results = [o | o <- objects, textAt "type" o == Just (T.pack "result")]
    final = case L.reverse results of
      r : _ -> Just r
      [] -> Nothing
    summed = if Map.null messages then Nothing else Just (L.foldl' add (Usage 0 0 0 0) (Map.elems messages))
    add (Usage a b c d) (Usage a' b' c' d') = Usage (a + a') (b + b') (c + c') (d + d')
  pure
    Stream
      { streamUsage = maybe (maybe ReportedNone ReportedPartial summed) ReportedFinal (final >>= usageOf)
      , streamAnswer = final >>= \r -> if textAt "subtype" r == Just (T.pack "success") then KeyMap.lookup (Key.fromString "structured_output") r else Nothing
      , streamResult = final >>= textAt "subtype"
      , streamResultText = fromMaybe T.empty (final >>= textAt "result")
      , streamActivity = L.reverse (L.take 30 (L.reverse (L.concatMap activityOf objects)))
      }

-- | One step a person can follow: the text the model wrote, and each tool it called.
activityOf :: Aeson.Object -> [T.Text]
activityOf o
  | textAt "type" o == Just (T.pack "assistant") =
      [ line
      | Just m <- [objectAt "message" o]
      , Just (Aeson.Array content) <- [KeyMap.lookup (Key.fromString "content") m]
      , Aeson.Object c <- Vector.toList content
      , line <- case textAt "type" c of
          Just t | t == T.pack "text" -> [T.take 300 (T.strip (fromMaybe T.empty (textAt "text" c)))]
          Just t | t == T.pack "tool_use" -> [T.pack "Tool: " <> fromMaybe T.empty (textAt "name" c) <> T.pack " " <> T.take 200 (inputOf c)]
          _ -> []
      , not (T.null line)
      ]
  | otherwise = []
 where
  inputOf c =
    maybe T.empty (TE.decodeUtf8With lenientDecode . LBS.toStrict . Aeson.encode) (KeyMap.lookup (Key.fromString "input") c)

usageOf :: Aeson.Object -> Maybe Usage
usageOf o = do
  u <- objectAt "usage" o
  input <- intAt "input_tokens" u
  output <- intAt "output_tokens" u
  pure (Usage input output (fromMaybe 0 (intAt "cache_creation_input_tokens" u)) (fromMaybe 0 (intAt "cache_read_input_tokens" u)))

objectAt :: String -> Aeson.Object -> Maybe Aeson.Object
objectAt key o =
  case KeyMap.lookup (Key.fromString key) o of
    Just (Aeson.Object inner) -> Just inner
    _ -> Nothing

textAt :: String -> Aeson.Object -> Maybe T.Text
textAt key o =
  case KeyMap.lookup (Key.fromString key) o of
    Just (Aeson.String t) -> Just t
    _ -> Nothing

intAt :: String -> Aeson.Object -> Maybe Int
intAt key o =
  case KeyMap.lookup (Key.fromString key) o of
    Just (Aeson.Number n) -> Scientific.toBoundedInteger n
    _ -> Nothing

-- | A tool call the bridge wrote and the service has not answered.
data ToolCall
  = ToolCall
  { callSequence :: Int
  , callOperation :: T.Text
  , callRequest :: BS.ByteString
  -- ^ the request as written, passed to the VM unchanged
  , callCancelled :: Bool
  }

pendingToolCalls :: T.Text -> IO [ToolCall]
pendingToolCalls name = do
  let
    requests = directory name <> "/channel/requests"
    results = directory name <> "/channel/results"
  listed <- try (listDirectory requests)
  answered <- either (\(_ :: IOException) -> []) id <$> try (listDirectory results)
  case listed of
    Left (_ :: IOException) -> pure []
    Right names -> do
      let
        numbered = L.sort [n | f <- names, Just n <- [sequenceOf f]]
        open = [n | n <- numbered, (show n <> ".json") `L.notElem` answered]
      -- A request that cannot be read names no operation, so it is refused.
      (`traverse` open) $ \n -> do
        bytes <- BS.readFile (requests <> "/" <> show n <> ".json")
        cancelled <- doesFileExist (requests <> "/" <> show n <> ".cancel")
        pure $ case Aeson.decodeStrict bytes of
          Just (Aeson.Object o) | Just op <- textAt "op" o, intAt "seq" o == Just n -> ToolCall n op bytes cancelled
          _ -> ToolCall n T.empty bytes cancelled
 where
  sequenceOf file =
    case T.splitOn (T.pack ".") (T.pack file) of
      [stem, ext] | ext == T.pack "json" -> readMaybe (T.unpack stem)
      _ -> Nothing

-- | The service's own judgement of a tool call, written ahead of the VM's answer.
data HostOutcome
  = HostCompleted
  | HostRefused T.Text
  | HostFailed T.Text

answerToolCall :: T.Text -> Int -> HostOutcome -> BS.ByteString -> IO ()
answerToolCall name sequenceNumber outcome body = do
  let
    (word, detail) =
      case outcome of
        HostCompleted -> (T.pack "completed", T.empty)
        HostRefused d -> (T.pack "refused", d)
        HostFailed d -> (T.pack "failed", d)
    header =
      Aeson.object
        [ (Key.fromString "seq", Aeson.toJSON sequenceNumber)
        , (Key.fromString "host_outcome", Aeson.String word)
        , (Key.fromString "host_detail", Aeson.String detail)
        ]
  writeShared
    (directory name <> "/channel/results/" <> show sequenceNumber <> ".json")
    (LBS.toStrict (Aeson.encode header) <> BS8.pack "\n" <> body)

-- | What a status or sign-in invocation printed: its standard output, then its standard error.
rawOutput :: T.Text -> IO T.Text
rawOutput name = do
  let
    read' file = do
      exists <- doesFileExist (directory name <> "/" <> file)
      if exists then TE.decodeUtf8With lenientDecode . BS.take 65536 <$> BS.readFile (directory name <> "/" <> file) else pure T.empty
  out <- read' "events.jsonl"
  err <- read' "stderr.txt"
  pure (out <> err)

-- | An ended invocation's directory (its evidence is already recorded).
removeInvocation :: T.Text -> IO ()
removeInvocation name =
  void (try (removeDirectoryRecursive (directory name)) :: IO (Either IOException ()))
