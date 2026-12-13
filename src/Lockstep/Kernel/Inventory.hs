{- | What is in a folder Lockstep is asked to start version control in (R4
non-Git adoption), and what of it stays out of the first commit. Pure: the
folder is read elsewhere ('Lockstep.Effects.Inventory') into entries, which
these rules classify.

The owner reviews the inventory before anything is written. What is left out
of the first commit, and why: likely secrets (keys, credential and
environment files, and the folders that hold them), generated or downloaded
content (dependency and cache folders, operating-system clutter), files too
large to version sensibly, other repositories nested inside, and anything
that is not a plain file or link. Left-out entries are never changed or
removed; they are only excluded (@.git/info/exclude@), so they stay as they
are and out of every later commit too.
-}
module Lockstep.Kernel.Inventory
  ( EntryKind (..)
  , entryKindText
  , entryKindFromText
  , InventoryEntry (..)
  , EntryContent (..)
  , StagedEntry (..)
  , FolderInventory (..)
  , LeftOut (..)
  , leftOutText
  , leftOut
  , included
  , excluded
  , maxEntries
  , maxFileBytes
  , maxIncludedBytes
  , descends
  , excludeLines
  , approves
  ) where

import Data.Char qualified as Char
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (isNothing)
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (Show)

-- | What an entry of the folder is (a directory is listed only when it is not looked into).
data EntryKind
  = PlainFile
  | Link
  | -- | a directory that is not looked into: it holds secrets, generated content or a repository
    Folder
  | -- | a device, socket or pipe
    Special
  deriving (Bounded, Enum, Eq, Ord, Show)

entryKindText :: EntryKind -> T.Text
entryKindText kind =
  T.pack $
    case kind of
      PlainFile -> "file"
      Link -> "link"
      Folder -> "folder"
      Special -> "special"

entryKindFromText :: T.Text -> Either String EntryKind
entryKindFromText text =
  maybe (Left ("unknown entry kind " <> T.unpack text)) Right (L.find ((== text) . entryKindText) [minBound .. maxBound])

-- | One entry, by its path relative to the folder (with @/@ between names).
data InventoryEntry
  = InventoryEntry
  { entryPath :: T.Text
  , entryKind :: EntryKind
  , entryBytes :: Integer
  , entryRepository :: Bool
  -- ^ a folder holding a @.git@ of its own
  , entryContent :: Maybe EntryContent
  -- ^ an included file's or link's content as reviewed (none for what is left out)
  }
  deriving (Eq, Ord)

{- | What an included file or link holds, as Git would commit it: the blob id
of its bytes (of a link, its target), and for a file whether it is
executable. The owner's review is of these, not only of names and sizes: an
edit that keeps a file's size is still a change.
-}
data EntryContent
  = EntryContent
  { contentBlob :: T.Text
  , contentExecutable :: Bool
  }
  deriving (Eq, Ord, Show)

-- | One entry of the index staged for the first commit: its mode, blob id and path.
data StagedEntry
  = StagedEntry
  { stagedMode :: T.Text
  , stagedBlob :: T.Text
  , stagedPath :: T.Text
  }
  deriving (Eq, Show)

{- | The folder's entries, sorted by path. An incomplete inventory (more
than 'maxEntries' entries, or more than 'maxIncludedBytes' of files to
commit) is never approved: such a folder is not supported.
-}
data FolderInventory
  = FolderInventory
  { inventoryEntries :: [InventoryEntry]
  , inventoryComplete :: Bool
  }
  deriving (Eq)

-- | Why an entry stays out of the first commit.
data LeftOut
  = LikelySecret
  | Generated
  | TooLarge
  | NestedRepository
  | NotAFile
  deriving (Eq, Ord, Show)

leftOutText :: LeftOut -> T.Text
leftOutText reason =
  T.pack $
    case reason of
      LikelySecret -> "may hold a secret"
      Generated -> "generated or downloaded content"
      TooLarge -> "larger than 50 MiB"
      NestedRepository -> "another repository"
      NotAFile -> "not a plain file or link"

-- | More entries than this, and the folder is not supported.
maxEntries :: Int
maxEntries =
  20000

-- | A file larger than this is left out.
maxFileBytes :: Integer
maxFileBytes =
  52428800

-- | More than this in the files the first commit would hold (1 GiB), and the folder is not supported.
maxIncludedBytes :: Integer
maxIncludedBytes =
  1073741824

{- | Why the entry stays out, if it does. Every part of its path counts: a
file inside a secrets folder is left out with it.
-}
leftOut :: InventoryEntry -> Maybe LeftOut
leftOut entry
  | entryRepository entry = Just NestedRepository
  | L.any secretName names = Just LikelySecret
  | L.any generatedName names = Just Generated
  | entryKind entry == Special = Just NotAFile
  | entryKind entry == PlainFile && entryBytes entry > maxFileBytes = Just TooLarge
  | otherwise = Nothing
 where
  names = fmap T.toLower (T.splitOn (T.pack "/") (entryPath entry))

-- | Whether the walk looks inside a directory of this name: not one whose content is left out whole.
descends :: T.Text -> Bool
descends name =
  let
    lower = T.toLower name
  in
    not (secretName lower || generatedName lower)

secretName :: T.Text -> Bool
secretName name =
  name `L.elem` fmap T.pack exact
    || L.any ((`T.isPrefixOf` name) . T.pack) prefixes
    || L.any ((`T.isSuffixOf` name) . T.pack) suffixes
 where
  exact = [".env", ".netrc", ".npmrc", ".pypirc", ".git-credentials", ".ssh", ".aws", ".gnupg", ".azure", ".kube", ".docker", "credentials", "credentials.json", "secrets", "secrets.json", "secrets.yml", "secrets.yaml", "service-account.json"]
  prefixes = [".env.", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"]
  suffixes = [".pem", ".key", ".p12", ".pfx", ".jks", ".keystore", ".kdbx", ".gpg", ".asc", ".ovpn", ".tfstate", ".tfvars"]

generatedName :: T.Text -> Bool
generatedName name =
  name `L.elem` fmap T.pack ["node_modules", ".venv", "venv", "__pycache__", ".mypy_cache", ".pytest_cache", ".ruff_cache", ".tox", ".stack-work", "dist-newstyle", ".gradle", ".ds_store", "thumbs.db", ".cache"]

-- | The entries the first commit may hold.
included :: FolderInventory -> [InventoryEntry]
included =
  L.filter (isNothing . leftOut) . inventoryEntries

-- | The entries left out, with why.
excluded :: FolderInventory -> [(InventoryEntry, LeftOut)]
excluded inventory =
  [(entry, reason) | entry <- inventoryEntries inventory, Just reason <- [leftOut entry]]

{- | The lines of @.git/info/exclude@ that keep the left-out entries out,
each anchored to the folder and with every character Git would read as a
pattern escaped, plus Lockstep's own starting directory.
-}
excludeLines :: FolderInventory -> [T.Text]
excludeLines inventory =
  T.pack "/.lockstep-start-*" : fmap line (excluded inventory)
 where
  line (entry, _) =
    T.pack "/" <> T.concatMap escape (entryPath entry) <> (if entryKind entry == Folder then T.pack "/" else T.empty)
  escape c
    | c `L.elem` ("\\*?[]!# " :: String) = T.pack ['\\', c]
    | otherwise = T.singleton c

{- | Whether the index staged for the first commit is what the owner
approved: every entry is an included file's or link's, with exactly the
content and mode reviewed (files the folder's own @.gitignore@ ignores may be
missing), and the folder still has the same entries, with the same contents,
as when it was reviewed. A review recorded without contents approves nothing.
-}
approves :: FolderInventory -> FolderInventory -> [StagedEntry] -> Bool
approves reviewed now staged =
  inventoryComplete reviewed
    && reviewed == now
    && L.all matches staged
 where
  allowed = Map.fromList [(entryPath e, e) | e <- included reviewed, entryKind e /= Folder]
  matches s =
    not (T.any Char.isControl (stagedPath s))
      && case Map.lookup (stagedPath s) allowed of
        Just e | Just c <- entryContent e -> stagedBlob s == contentBlob c && stagedMode s == stagedModeOf e c
        _ -> False

-- | The index mode Git stages the entry with.
stagedModeOf :: InventoryEntry -> EntryContent -> T.Text
stagedModeOf entry content
  | entryKind entry == Link = T.pack "120000"
  | contentExecutable content = T.pack "100755"
  | otherwise = T.pack "100644"
