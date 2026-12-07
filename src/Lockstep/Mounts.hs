{- | The folders the service may see, agreed with the launcher through two files
in the state directory.

The service writes @mounts.desired@: one line per authorized project folder,
@access TAB intent TAB path@, where access is @rw@ or @ro@ and intent is
@create@ (a new project's folder, which the launcher may create) or @adopt@
(an existing folder, which must already exist). The launcher checks every path
again on the host, writes @mounts.status@ (@ok TAB path@ or
@error TAB path TAB reason@) and recreates the service's container with exactly
the folders it accepted. Paths never contain tabs or line breaks
('Lockstep.Data.HostPath' refuses control characters).
-}
module Lockstep.Mounts
  ( MountRequest (..)
  , MountIntent (..)
  , renderDesired
  , writeDesired
  , MountStatus (..)
  , parseStatus
  , readStatus
  ) where

import Control.Exception (IOException, try)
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

-- | The desired list, one line per folder, ordered by path.
renderDesired :: [MountRequest] -> T.Text
renderDesired requests =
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

-- | Replaces @mounts.desired@ in one step, so the launcher never reads half a list.
writeDesired :: FilePath -> [MountRequest] -> IO ()
writeDesired stateDirectory requests = do
  let
    target = stateDirectory <> "/mounts.desired"
    partial = target <> ".partial"
  BS.writeFile partial (TE.encodeUtf8 (renderDesired requests))
  renameFile partial target

-- | What the launcher decided about one folder.
data MountStatus
  = MountReady
  | MountRefused T.Text
  deriving (Eq)

-- | The launcher's decisions by folder; lines it cannot read are ignored.
parseStatus :: T.Text -> Map.Map HostPath MountStatus
parseStatus contents =
  let
    entry line =
      case T.splitOn (T.pack "\t") line of
        [state, path] | state == T.pack "ok" -> withPath path MountReady
        state : path : reason | state == T.pack "error" -> withPath path (MountRefused (T.intercalate (T.pack " ") reason))
        _ -> Nothing
    withPath path status =
      either (const Nothing) (\p -> Just (p, status)) (hostPathFromText Nothing path)
  in
    Map.fromList (mapMaybe entry (T.lines contents))

-- | @mounts.status@; nothing decided yet when it does not exist.
readStatus :: FilePath -> IO (Map.Map HostPath MountStatus)
readStatus stateDirectory = do
  contents <- try (BS.readFile (stateDirectory <> "/mounts.status"))
  pure $ case contents of
    Left (_ :: IOException) -> Map.empty
    Right bytes -> parseStatus (TE.decodeUtf8With lenientDecode bytes)
