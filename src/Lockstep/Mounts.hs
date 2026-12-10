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
@error TAB path TAB reason@ for each folder; @ok@ is followed by @TAB git@, the
host device and inode of the Git directory in the folder (empty if it has
none), and @TAB name/identity@, the name and host device and inode of the one
directory in the folder where Lockstep is starting a repository
(@.lockstep-start-…@; empty if there is none). Only an answer to the current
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
  , renderFolders
  , readDesired
  , publishDesired
  , reaskCurrent
  , MountStatus (..)
  , Staged (..)
  , Decisions (..)
  , parseStatus
  , readDecisions
  ) where

import Control.Exception (IOException, try)
import Control.Monad (unless)
import Crypto.Random (getRandomBytes)
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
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
import Lockstep.Data.Repository (Access, GitIdentity (..), MountGeneration (..), accessToText)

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

{- | Publishes the folder list (read from committed records) as a new request
when the current one does not serve it: the folders differ, or some
repository awaits a request newer than the current one (the given generation,
the newest any repository awaits; that request is then numbered with it).
Otherwise nothing is written, so publishing again changes nothing. A request
for other folders alone is numbered by the given action.
-}
publishDesired :: MonadIO m => FilePath -> MountGeneration -> m MountGeneration -> [MountRequest] -> m ()
publishDesired stateDirectory awaited nextGeneration requests = do
  current <- liftIO (readDesired stateDirectory)
  let
    behind =
      case current of
        Just (request, _) -> requestGeneration request < awaited
        Nothing -> awaited > MountGeneration 0
    unchanged =
      case current of
        Just (_, folders) -> folders == renderFolders requests
        Nothing -> False
  unless (unchanged && not behind) $ do
    generation <- if behind then pure awaited else nextGeneration
    liftIO (writeDesired stateDirectory generation (renderFolders requests))

{- | Asks the launcher again about the folders it was last asked about, no
others, when some repository awaits a request newer than the current one (the
given generation, the newest any repository awaits): the new request is
numbered with it. For when the folder list may not change now (applying a
change restarts the service), yet a project's folder must be measured afresh:
that project's folder is in the list unchanged, so its answer is a fresh one;
a project whose folder is changing is answered about its old place only, so it
is not shared as its records now say. Otherwise nothing is written.
-}
reaskCurrent :: MonadIO m => FilePath -> MountGeneration -> m ()
reaskCurrent stateDirectory awaited = do
  current <- liftIO (readDesired stateDirectory)
  for_ current $ \(request, folders) ->
    when (requestGeneration request < awaited) $
      liftIO (writeDesired stateDirectory awaited folders)

-- | Replaces @mounts.desired@ in one step with a new request of the generation for the folder lines.
writeDesired :: FilePath -> MountGeneration -> T.Text -> IO ()
writeDesired stateDirectory generation folders = do
  request <- newRequestId generation
  let
    target = stateDirectory <> "/mounts.desired"
    partial = target <> "." <> T.unpack (requestIdText request) <> ".partial"
  BS.writeFile partial (TE.encodeUtf8 (T.pack "request\t" <> requestIdText request <> T.pack "\n" <> folders))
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

{- | What the launcher decided about one folder: shared (with the host
identity of the Git directory in it, if it had one, and of the repository
Lockstep is starting there, if there was one), or refused.
-}
data MountStatus
  = MountReady (Maybe GitIdentity) (Maybe Staged)
  | MountRefused T.Text
  deriving (Eq)

{- | A repository being started in the folder ('Lockstep.Effects.GitSupervisor.stageRepository'):
the name of its directory and that directory's host identity.
-}
data Staged
  = Staged T.Text GitIdentity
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
    identity text =
      if T.null text then Nothing else Just (GitIdentity text)
    staged text =
      case T.breakOnEnd (T.pack "/") text of
        (name, value) | not (T.null name) && not (T.null value) -> Just (Staged (T.dropEnd 1 name) (GitIdentity value))
        _ -> Nothing
    entry line =
      case T.splitOn (T.pack "\t") line of
        [state, path] | state == T.pack "ok" -> withPath path (MountReady Nothing Nothing)
        [state, path, git]
          | state == T.pack "ok" ->
              withPath path (MountReady (identity git) Nothing)
        [state, path, git, starting]
          | state == T.pack "ok" ->
              withPath path (MountReady (identity git) (staged starting))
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
