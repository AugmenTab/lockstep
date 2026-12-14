{- | Reads a folder into a 'FolderInventory' (R4 non-Git adoption): every
entry under it, sorted by path, never following a link and never looking
into a directory whose content is left out whole ('descends') or that holds
a repository of its own. Lockstep's own starting directories are not the
folder's and are not listed. Nothing is written.

Each entry the first commit may hold is read for what Git would commit of it
('EntryContent': a file's bytes and executable bit, a link's target), so the
owner's review is bound to contents; what is left out is never read.

Past 'maxEntries' entries, or once the files to commit hold more than
'maxIncludedBytes', the walk stops and the inventory is incomplete. A folder
that cannot be read is an error.
-}
module Lockstep.Effects.Inventory
  ( readInventory
  ) where

import Control.Exception (IOException, try)
import Data.ByteString qualified as BS
import Data.List qualified as L
import Data.Maybe (isJust, mapMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import System.Directory (listDirectory)
import System.IO (FilePath)
import System.Posix.Files (fileMode, fileSize, getSymbolicLinkStatus, intersectFileModes, isDirectory, isRegularFile, isSymbolicLink, nullFileMode, ownerExecuteMode, readSymbolicLink)
import Text.Show (show)

import Lockstep.Effects.GitSupervisor (blobId)
import Lockstep.Kernel.Inventory (EntryContent (..), EntryKind (..), FolderInventory (..), InventoryEntry (..), descends, leftOut, maxEntries, maxIncludedBytes)

readInventory :: FilePath -> IO (Either T.Text FolderInventory)
readInventory root = do
  walked <- try (walk 0 0 [] [T.empty])
  pure $ case walked of
    Left (e :: IOException) -> Left (T.pack "Lockstep could not read the folder: " <> T.take 200 (T.pack (show e)))
    Right (entries, complete) -> Right (FolderInventory (L.sort entries) complete)
 where
  {- Directories still to read (relative paths, the folder itself as empty);
  entries found so far, newest first; how many, and the bytes of the files to
  commit among them. -}
  walk :: Int -> Integer -> [InventoryEntry] -> [T.Text] -> IO ([InventoryEntry], Bool)
  walk count bytes found pending =
    case pending of
      _ | count > maxEntries || bytes > maxIncludedBytes -> pure (L.take maxEntries (L.reverse found), False)
      [] -> pure (found, True)
      dir : rest -> do
        names <- listDirectory (absolute dir)
        read' <- traverse (entryOf dir . T.pack) (L.filter (not . ours) names)
        (bytes', withContents) <- contents bytes (fmap fst read')
        walk (count + L.length read') bytes' (L.reverse withContents <> found) (rest <> mapMaybe snd read')
  ours name = ".lockstep-start-" `L.isPrefixOf` name
  absolute rel = if T.null rel then root else root <> "/" <> T.unpack rel
  joined dir name = if T.null dir then name else dir <> T.pack "/" <> name
  -- The included entries' contents, in order, until the files to commit pass the bound (the rest are not read).
  contents :: Integer -> [InventoryEntry] -> IO (Integer, [InventoryEntry])
  contents bytes entries =
    case entries of
      [] -> pure (bytes, [])
      entry : rest
        | bytes > maxIncludedBytes || isJust (leftOut entry) -> do
            (total, others) <- contents bytes rest
            pure (total, entry : others)
        | otherwise -> do
            content <- contentOf entry
            (total, others) <- contents (bytes + entryBytes entry) rest
            pure (total, entry {entryContent = content} : others)
  contentOf :: InventoryEntry -> IO (Maybe EntryContent)
  contentOf entry =
    let
      path = absolute (entryPath entry)
    in
      case entryKind entry of
        PlainFile -> do
          status <- getSymbolicLinkStatus path
          bytes <- BS.readFile path
          pure (Just (EntryContent (blobId bytes) (intersectFileModes (fileMode status) ownerExecuteMode /= nullFileMode)))
        Link -> do
          target <- readSymbolicLink path
          pure (Just (EntryContent (blobId (TE.encodeUtf8 (T.pack target))) False))
        _ -> pure Nothing
  -- The entry, and the directory to read next if it is looked into.
  entryOf :: T.Text -> T.Text -> IO (InventoryEntry, Maybe T.Text)
  entryOf dir name = do
    let
      rel = joined dir name
    status <- getSymbolicLinkStatus (absolute rel)
    case () of
      _
        | isSymbolicLink status -> pure (InventoryEntry rel Link 0 False Nothing, Nothing)
        | isRegularFile status -> pure (InventoryEntry rel PlainFile (toInteger (fileSize status)) False Nothing, Nothing)
        | isDirectory status -> do
            nested <- try (getSymbolicLinkStatus (absolute rel <> "/.git"))
            let
              repository = either (\(_ :: IOException) -> False) (const True) nested
            pure $
              if repository || not (descends name)
                then (InventoryEntry rel Folder 0 repository Nothing, Nothing)
                else (InventoryEntry rel Folder 0 False Nothing, Just rel)
        | otherwise -> pure (InventoryEntry rel Special 0 False Nothing, Nothing)
