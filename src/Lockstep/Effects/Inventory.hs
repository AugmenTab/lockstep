{- | Reads a folder into a 'FolderInventory' (R4 non-Git adoption): every
entry under it, sorted by path, never following a link and never looking
into a directory whose content is left out whole ('descends') or that holds
a repository of its own. Lockstep's own starting directories are not the
folder's and are not listed. Nothing is written.

Past 'maxEntries' entries the walk stops and the inventory is incomplete. A
folder that cannot be read is an error.
-}
module Lockstep.Effects.Inventory
  ( readInventory
  ) where

import Control.Exception (IOException, try)
import Data.List qualified as L
import Data.Maybe (mapMaybe)
import Data.Text qualified as T
import Flipstone.Prelude
import System.Directory (listDirectory)
import System.IO (FilePath)
import System.Posix.Files (fileSize, getSymbolicLinkStatus, isDirectory, isRegularFile, isSymbolicLink)
import Text.Show (show)

import Lockstep.Kernel.Inventory (EntryKind (..), FolderInventory (..), InventoryEntry (..), descends, maxEntries)

readInventory :: FilePath -> IO (Either T.Text FolderInventory)
readInventory root = do
  walked <- try (walk 0 [] [T.empty])
  pure $ case walked of
    Left (e :: IOException) -> Left (T.pack "Lockstep could not read the folder: " <> T.take 200 (T.pack (show e)))
    Right (entries, complete) -> Right (FolderInventory (L.sort entries) complete)
 where
  -- Directories still to read (relative paths, the folder itself as empty); entries found so far, newest first.
  walk :: Int -> [InventoryEntry] -> [T.Text] -> IO ([InventoryEntry], Bool)
  walk count found pending =
    case pending of
      _ | count > maxEntries -> pure (L.take maxEntries (L.reverse found), False)
      [] -> pure (found, True)
      dir : rest -> do
        names <- listDirectory (absolute dir)
        read' <- traverse (entryOf dir . T.pack) (L.filter (not . ours) names)
        walk (count + L.length read') (L.reverse (fmap fst read') <> found) (rest <> mapMaybe snd read')
  ours name = ".lockstep-start-" `L.isPrefixOf` name
  absolute rel = if T.null rel then root else root <> "/" <> T.unpack rel
  joined dir name = if T.null dir then name else dir <> T.pack "/" <> name
  -- The entry, and the directory to read next if it is looked into.
  entryOf :: T.Text -> T.Text -> IO (InventoryEntry, Maybe T.Text)
  entryOf dir name = do
    let
      rel = joined dir name
    status <- getSymbolicLinkStatus (absolute rel)
    case () of
      _
        | isSymbolicLink status -> pure (InventoryEntry rel Link 0 False, Nothing)
        | isRegularFile status -> pure (InventoryEntry rel PlainFile (toInteger (fileSize status)) False, Nothing)
        | isDirectory status -> do
            nested <- try (getSymbolicLinkStatus (absolute rel <> "/.git"))
            let
              repository = either (\(_ :: IOException) -> False) (const True) nested
            pure $
              if repository || not (descends name)
                then (InventoryEntry rel Folder 0 repository, Nothing)
                else (InventoryEntry rel Folder 0 False, Just rel)
        | otherwise -> pure (InventoryEntry rel Special 0 False, Nothing)
