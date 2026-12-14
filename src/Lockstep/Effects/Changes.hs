{- | A result's change as a person reviews it, read by Lockstep from the
repository's Git objects (Git plumbing, never a working tree): which files
changed between the basis and the result, one file's diff, a file's exact
content on either side, and the exact source of a commit as an archive.
Every read is bounded; a file too large or binary is said to be, never shown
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

import Data.ByteString qualified as BS
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import System.IO (FilePath)
import Text.Read (readMaybe)

import Lockstep.Effects.GitSupervisor (protectedGit)
import Lockstep.Kernel.GitBasis (CommitId, commitIdText)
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

{- | The exact source of the commit: @git archive@ of its tree as a gzipped
tar, under one folder of the given name (no ignored or untracked file can be
in it: only the commit's objects are read).
-}
sourceArchive :: FilePath -> CommitId -> T.Text -> IO (Either T.Text BS.ByteString)
sourceArchive repository commit folder =
  protectedGit repository ["archive", "--format=tar.gz", "--prefix=" <> T.unpack folder <> "/", T.unpack (commitIdText commit)]
