{- | A result's change as a person reviews it, read by Lockstep from the
repository's Git objects (Git plumbing, never a working tree): which files
changed between the basis and the result, one file's diff, a file's exact
content on either side, and the exact source of a commit as an archive (its
tree's objects, literally: never @git archive@, whose attributes can leave
files out or rewrite them). Every read is bounded; a file too large or binary is said to be, never shown
as text.
-}
module Lockstep.Effects.Changes
  ( changedFiles
  , changeLimit
  , fileDiff
  , Blob (..)
  , readBlob
  , blobLimit
  , sourceArchive
  ) where

import Codec.Archive.Tar qualified as Tar
import Codec.Archive.Tar.Entry qualified as Tar
import Codec.Compression.GZip qualified as GZip
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import System.IO (FilePath)
import Text.Read (readMaybe)
import Text.Show (show)

import Lockstep.Effects.GitSupervisor (blobId, commitTime, protectedGit, treeEntries)
import Lockstep.Kernel.GitBasis (CommitId, TreeEntry (..), TreeMode (..), commitIdText)
import Lockstep.Kernel.Review (FileChange, blobIdValid, parseNumstat, parseRaw, withCounts)

-- | The most changed files listed for one result.
changeLimit :: Int
changeLimit =
  2000

-- | The largest file shown, on either side.
blobLimit :: Int
blobLimit =
  262144

decoded :: BS.ByteString -> T.Text
decoded =
  TE.decodeUtf8With lenientDecode

nulSeparated :: BS.ByteString -> [T.Text]
nulSeparated bytes =
  fmap decoded (L.filter (not . BS.null) (BS.split 0 bytes))

{- | The files that differ between the basis and the result (renames found),
in Git's order, each with its line counts; and whether the list was cut at
'changeLimit'.
-}
changedFiles :: FilePath -> CommitId -> CommitId -> IO (Either T.Text ([FileChange], Bool))
changedFiles repository basis result = do
  let
    range = [T.unpack (commitIdText basis), T.unpack (commitIdText result)]
  raw <- protectedGit repository (["diff-tree", "-r", "-z", "-M", "--raw", "--no-abbrev"] <> range)
  counts <- protectedGit repository (["diff-tree", "-r", "-z", "-M", "--numstat"] <> range)
  pure $ do
    listed <- parseRaw . nulSeparated <$> raw
    counted <- parseNumstat . nulSeparated <$> counts
    pure (L.take changeLimit (withCounts counted listed), L.length listed > changeLimit)

{- | One file's unified diff between the basis and the result (both paths of a
rename, so Git pairs them), at most 'blobLimit' bytes of it; whether it was cut.
-}
fileDiff :: FilePath -> CommitId -> CommitId -> [T.Text] -> IO (Either T.Text (T.Text, Bool))
fileDiff repository basis result paths = do
  shown <-
    protectedGit repository $
      ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "-M", "-U3", T.unpack (commitIdText basis), T.unpack (commitIdText result), "--"]
        <> fmap T.unpack paths
  pure $ fmap (\bytes -> (decoded (BS.take blobLimit bytes), BS.length bytes > blobLimit)) shown

-- | A file's content as Git holds it, within the bounds.
data Blob
  = TextBlob T.Text
  | -- | its size in bytes: it has bytes no text has
    BinaryBlob Int
  | -- | its size in bytes: more than 'blobLimit'
    LargeBlob Int

{- | One blob by its id, exactly: its size first, so nothing larger than
'blobLimit' is read; binary when its first 8000 bytes hold a NUL (as Git
decides).
-}
readBlob :: FilePath -> T.Text -> IO (Either T.Text Blob)
readBlob repository blob
  | not (blobIdValid blob) = pure (Left (T.pack "There is no file on this side."))
  | otherwise = do
      sized <- protectedGit repository ["cat-file", "-s", T.unpack blob]
      case sized >>= maybe (Left (T.pack "unreadable size")) Right . readMaybe . T.unpack . T.strip . decoded of
        Left problem -> pure (Left problem)
        Right size
          | size > blobLimit -> pure (Right (LargeBlob size))
          | otherwise -> do
              bytes <- protectedGit repository ["cat-file", "blob", T.unpack blob]
              pure $ fmap (\b -> if BS.elem 0 (BS.take 8000 b) then BinaryBlob size else TextBlob (decoded b)) bytes

-- | The most files, and bytes of them, one source archive holds.
archiveLimits :: (Int, Int)
archiveLimits =
  (100000, 268435456)

{- | The exact source of the commit as a gzipped tar, under one folder of the
given name: every file and symbolic link of its tree, literally, with its
mode (executable or not) and bytes exactly as committed, each checked against
its blob id. It is not @git archive@: no attribute of the repository
(@export-ignore@, @export-subst@, end-of-line or filter conversion) changes
what is in it, and nothing of the repository runs. A tree with a submodule
(whose source is in another repository) is refused, as is one past
'archiveLimits' or with a path or link a tar cannot hold. Its entries are in
the tree's order, dated at the commit, owned by no one: the same commit gives
the same bytes.
-}
sourceArchive :: FilePath -> CommitId -> T.Text -> IO (Either T.Text BS.ByteString)
sourceArchive repository commit folder = do
  listed <- treeEntries repository (commitIdText commit)
  dated <- commitTime repository (commitIdText commit)
  case (listed, dated) of
    (Left code, _) -> pure (Left (T.pack "its tree could not be read (" <> code <> T.pack ")"))
    (_, Left code) -> pure (Left (T.pack "its commit could not be read (" <> code <> T.pack ")"))
    (Right (_, submodule : _), _) -> pure (Left (T.pack "it has a submodule (" <> submodule <> T.pack "), whose source is in another repository, so no archive of this repository alone is its exact source"))
    (Right (entries, []), Right seconds)
      | L.length entries > fst archiveLimits -> pure (Left (T.pack "it has more than " <> T.pack (show (fst archiveLimits)) <> T.pack " files"))
      | otherwise -> do
          built <- collect (fromInteger seconds) 0 [] entries
          pure $ do
            files <- built
            folders <- traverse (directory (fromInteger seconds)) (foldersOf entries)
            pure (LBS.toStrict (GZip.compress (Tar.write (folders <> files))))
 where
  root = T.unpack folder
  inside path = root <> "/" <> T.unpack path
  tarPath path = either (const (Left (T.pack "a path is too long for a tar archive: " <> T.pack path))) Right (Tar.toTarPath False path)
  -- The archive's folder and every folder a file is in, each once, parents first.
  foldersOf entries =
    L.nub (root : L.concatMap (\e -> fmap (\p -> inside (T.intercalate (T.pack "/") p)) (L.drop 1 (L.inits (parents (entryPath e))))) entries)
  parents path =
    let
      parts = T.splitOn (T.pack "/") path
    in
      L.take (L.length parts - 1) parts
  directory seconds path = do
    p <- tarPath (path <> "/")
    pure (Tar.directoryEntry p) {Tar.entryPermissions = 0o755, Tar.entryTime = seconds}
  collect seconds total built entries =
    case entries of
      [] -> pure (Right (L.reverse built))
      entry : rest -> do
        content <- protectedGit repository ["cat-file", "blob", T.unpack (entryBlob entry)]
        case content of
          Left code -> pure (Left (T.pack "a file could not be read (" <> code <> T.pack ")"))
          Right bytes
            | blobId bytes /= entryBlob entry -> pure (Left (T.pack "a file's bytes are not its blob's: " <> entryPath entry))
            | total + BS.length bytes > snd archiveLimits -> pure (Left (T.pack "its files are larger than " <> T.pack (show (snd archiveLimits)) <> T.pack " bytes"))
            | otherwise ->
                case made seconds entry bytes of
                  Left reason -> pure (Left reason)
                  Right one -> collect seconds (total + BS.length bytes) (one : built) rest
  made seconds entry bytes = do
    p <- tarPath (inside (entryPath entry))
    case entryMode entry of
      ModeFile -> Right ((Tar.fileEntry p (LBS.fromStrict bytes)) {Tar.entryPermissions = 0o644, Tar.entryTime = seconds})
      ModeExecutable -> Right ((Tar.fileEntry p (LBS.fromStrict bytes)) {Tar.entryPermissions = 0o755, Tar.entryTime = seconds})
      ModeSymlink ->
        case Tar.toLinkTarget (T.unpack (decoded bytes)) of
          Just target -> Right ((Tar.simpleEntry p (Tar.SymbolicLink target)) {Tar.entryPermissions = 0o777, Tar.entryTime = seconds})
          Nothing -> Left (T.pack "a link's target is too long for a tar archive: " <> entryPath entry)
