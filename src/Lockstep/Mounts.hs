{- | The folders the service may see, agreed with the launcher through two files
in the state directory.

The service publishes a request in @mounts.desired@: a first line
@request TAB id@, then one line per authorized project folder,
@access TAB intent TAB path@, where access is @rw@ or @ro@ and intent is
@create@ (a new project's folder, which the launcher may create) or @adopt@
(an existing folder, which must already exist). Every request has a fresh id;
asking again for the same folders (after a refusal, to try again) is a new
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
  , renderDesired
  , Refresh (..)
  , publishDesired
  , readDesired
  , MountStatus (..)
  , Decisions (..)
  , parseStatus
  , readDecisions
  ) where

import Control.Exception (IOException, try)
import Control.Monad (unless)
import Crypto.Random (getRandomBytes)
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import System.Directory (renameFile)
import System.IO (FilePath)

import Lockstep.Data.HostPath (HostPath, hostPathFromText, hostPathToText)
import Lockstep.Data.Repository (Access, accessToText)

data MountIntent
  = MountCreate
  | MountAdopt
  deriving (Eq)

data MountRequest
  = MountRequest
  { mountPath :: HostPath
  , mountAccess :: Access
  , mountIntent :: MountIntent
  }

-- | One publication of the folder list: 32 hexadecimal characters.
newtype RequestId
  = RequestId T.Text
  deriving (Eq)

requestIdText :: RequestId -> T.Text
requestIdText (RequestId t) =
  t

newRequestId :: IO RequestId
newRequestId =
  RequestId . TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 16 :: IO BS.ByteString)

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
      T.intercalate (T.pack "\t") [accessToText (mountAccess request), intentText (mountIntent request), hostPathToText (mountPath request)]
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

{- | Publishes the folder list as a new request, unless it is unchanged and
'IfChanged' was asked (a restart of the service then asks for nothing new).
-}
publishDesired :: FilePath -> Refresh -> [MountRequest] -> IO ()
publishDesired stateDirectory refresh requests = do
  current <- readDesired stateDirectory
  let
    unchanged = maybe False ((== renderFolders requests) . snd) current
  unless (refresh == IfChanged && unchanged) $ do
    request <- newRequestId
    let
      target = stateDirectory <> "/mounts.desired"
      partial = target <> "." <> T.unpack (requestIdText request) <> ".partial"
    BS.writeFile partial (TE.encodeUtf8 (renderDesired request requests))
    renameFile partial target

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

-- | The launcher's answer to the current request, if it has answered it.
data Decisions
  = Undecided
  | Decided (Map.Map HostPath MountStatus)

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
          Decided decisions
    _ -> Undecided

headerLine :: T.Text -> Maybe (T.Text, T.Text)
headerLine contents =
  case T.breakOn (T.pack "\n") contents of
    (first, rest) | not (T.null rest) -> Just (first, T.drop 1 rest)
    _ -> Nothing

requestHeader :: T.Text -> Maybe RequestId
requestHeader line =
  case T.splitOn (T.pack "\t") line of
    [key, value] | key == T.pack "request" && not (T.null value) -> Just (RequestId value)
    _ -> Nothing
