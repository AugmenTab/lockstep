{- | The folders the service may see, agreed with the launcher through two files
in the state directory.

The service publishes a request in @mounts.desired@: a first line
@request TAB id@, then one line per authorized project folder,
@access TAB intent TAB grant TAB path@. Access is @rw@ or @ro@; intent is
@create@ (a new project's folder, which the launcher may create the first time
it is authorized) or @adopt@ (an existing folder, which must already exist);
grant names one authorization of the folder (the launcher binds it to the
directory it found, and refuses another directory at that path until the
folder is authorized again). A request's id is its generation (requests are
numbered in the order they are made, by a database sequence), a dash and
random characters; asking again for the same folders (to try again) is a new
request. The file is replaced in one step (written under a name of its own,
then renamed), so the launcher never reads half of one.

The launcher answers in @mounts.status@: @request TAB id@ (the request it
decided, from the copy it took), then @ok TAB path@ or
@error TAB path TAB reason@ for each folder. Only an answer to the current
request counts; an answer to an older one is ignored. Paths never contain tabs
or line breaks ('Lockstep.Data.HostPath' refuses control characters).
-}
module Lockstep.Mounts
  ( MountRequest (..)
  , MountIntent (..)
  , RequestId
  , requestIdText
  , requestGeneration
  , parseRequestId
  , renderDesired
  , Refresh (..)
  , publishDesired
  , MountStatus (..)
  , Decisions (..)
  , parseStatus
  , readDecisions
  ) where

import Control.Exception (IOException, try)
import Crypto.Random (getRandomBytes)
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Text.Read qualified as TR
import Flipstone.Prelude
import System.Directory (renameFile)
import System.IO (FilePath)
import Text.Show (show)

import Lockstep.Data.HostPath (HostPath, hostPathFromText, hostPathToText)
import Lockstep.Data.Repository (Access, MountGeneration (..), accessToText)

data MountIntent
  = MountCreate
  | MountAdopt
  deriving (Eq)

data MountRequest
  = MountRequest
  { mountPath :: HostPath
  , mountAccess :: Access
  , mountIntent :: MountIntent
  , mountGrant :: T.Text
  }

-- | One publication of the folder list: its generation and 32 hexadecimal characters.
data RequestId
  = RequestId MountGeneration T.Text
  deriving (Eq)

requestGeneration :: RequestId -> MountGeneration
requestGeneration (RequestId generation _) =
  generation

requestIdText :: RequestId -> T.Text
requestIdText (RequestId (MountGeneration n) nonce) =
  T.pack (show n) <> T.pack "-" <> nonce

parseRequestId :: T.Text -> Maybe RequestId
parseRequestId text =
  case T.breakOn (T.pack "-") text of
    (number, rest)
      | Right (n, leftover) <- TR.decimal number
      , T.null leftover
      , Just nonce <- T.stripPrefix (T.pack "-") rest
      , not (T.null nonce) ->
          Just (RequestId (MountGeneration n) nonce)
    _ -> Nothing

newRequestId :: MountGeneration -> IO RequestId
newRequestId generation =
  RequestId generation . TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 16 :: IO BS.ByteString)

-- | The folder lines, one per folder, ordered by path.
renderFolders :: [MountRequest] -> T.Text
renderFolders requests =
  let
    intentText intent =
      T.pack $
        case intent of
          MountCreate -> "create"
          MountAdopt -> "adopt"
    line request =
      T.intercalate
        (T.pack "\t")
        [accessToText (mountAccess request), intentText (mountIntent request), mountGrant request, hostPathToText (mountPath request)]
  in
    T.concat (fmap ((<> T.pack "\n") . line) (L.sortOn (hostPathToText . mountPath) requests))

renderDesired :: RequestId -> [MountRequest] -> T.Text
renderDesired request requests =
  T.pack "request\t" <> requestIdText request <> T.pack "\n" <> renderFolders requests

-- | Whether publishing asks again when the folders have not changed.
data Refresh
  = -- | Publish only if the folders differ from the current request's.
    IfChanged
  | -- | Publish a new request even for the same folders (trying again).
    AskAgain
  deriving (Eq)

{- | Publishes the folder list as a new request numbered by the given action,
unless it is unchanged and 'IfChanged' was asked (a restart of the service
then asks for nothing new). The current request's generation.
-}
publishDesired :: MonadIO m => FilePath -> Refresh -> m MountGeneration -> [MountRequest] -> m MountGeneration
publishDesired stateDirectory refresh nextGeneration requests = do
  current <- liftIO (readDesired stateDirectory)
  case current of
    Just (request, folders)
      | refresh == IfChanged && folders == renderFolders requests -> pure (requestGeneration request)
    _ -> do
      generation <- nextGeneration
      liftIO $ do
        request <- newRequestId generation
        let
          target = stateDirectory <> "/mounts.desired"
          partial = target <> "." <> T.unpack (requestIdText request) <> ".partial"
        BS.writeFile partial (TE.encodeUtf8 (renderDesired request requests))
        renameFile partial target
      pure generation

-- | The current request's id and its folder lines.
readDesired :: FilePath -> IO (Maybe (RequestId, T.Text))
readDesired stateDirectory = do
  contents <- try (BS.readFile (stateDirectory <> "/mounts.desired"))
  pure $ case contents of
    Left (_ :: IOException) -> Nothing
    Right bytes -> do
      (first, rest) <- headerLine (TE.decodeUtf8With lenientDecode bytes)
      request <- requestHeader first
      pure (request, rest)

-- | What the launcher decided about one folder.
data MountStatus
  = MountReady
  | MountRefused T.Text
  deriving (Eq)

-- | The launcher's answer to the current request, if it has answered it, and the request's generation.
data Decisions
  = Undecided
  | Decided MountGeneration (Map.Map HostPath MountStatus)

{- | The request the answer is for and the decisions by folder; lines it
cannot read are ignored. Nothing without a request line.
-}
parseStatus :: T.Text -> Maybe (RequestId, Map.Map HostPath MountStatus)
parseStatus contents = do
  (first, rest) <- headerLine contents
  request <- requestHeader first
  let
    entry line =
      case T.splitOn (T.pack "\t") line of
        [state, path] | state == T.pack "ok" -> withPath path MountReady
        state : path : reason | state == T.pack "error" -> withPath path (MountRefused (T.intercalate (T.pack " ") reason))
        _ -> Nothing
    withPath path status =
      either (const Nothing) (\p -> Just (p, status)) (hostPathFromText Nothing path)
  pure (request, Map.fromList (mapMaybe entry (T.lines rest)))

-- | The launcher's decisions, when @mounts.status@ answers the request in @mounts.desired@.
readDecisions :: FilePath -> IO Decisions
readDecisions stateDirectory = do
  desired <- readDesired stateDirectory
  contents <- try (BS.readFile (stateDirectory <> "/mounts.status")) :: IO (Either IOException BS.ByteString)
  pure $ case (desired, contents) of
    (Just (current, _), Right bytes)
      | Just (answered, decisions) <- parseStatus (TE.decodeUtf8With lenientDecode bytes)
      , answered == current ->
          Decided (requestGeneration current) decisions
    _ -> Undecided

headerLine :: T.Text -> Maybe (T.Text, T.Text)
headerLine contents =
  case T.breakOn (T.pack "\n") contents of
    (first, rest) | not (T.null rest) -> Just (first, T.drop 1 rest)
    _ -> Nothing

requestHeader :: T.Text -> Maybe RequestId
requestHeader line =
  case T.splitOn (T.pack "\t") line of
    [key, value] | key == T.pack "request" -> parseRequestId value
    _ -> Nothing
