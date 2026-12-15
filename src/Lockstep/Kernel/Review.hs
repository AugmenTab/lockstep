{- | The pure rules of reviewing a result: the changed files Git lists between
a basis and a result, one file's change as hunks of numbered lines, where a
comment's anchor lies, and whether a person's review mark still holds.

A review mark is carried to another result only when the file's change is
exactly the same there ('fileIdentity': the same path and origin, kind, modes
and old and new blobs): the content and all of its context unchanged. Anything
else is shown as the older mark it is, never moved onto changed content.
-}
module Lockstep.Kernel.Review
  ( Side (..)
  , sideText
  , FileChange (..)
  , changeKindLabel
  , changeBinary
  , changeExecutable
  , changeLink
  , parseRaw
  , parseNumstat
  , withCounts
  , LineKind (..)
  , DiffLine (..)
  , Hunk (..)
  , parseHunks
  , lineAt
  , contextAround
  , blobIdValid
  , fileIdentity
  , Marked (..)
  , MarkState (..)
  , markState
  , WalkSection (..)
  , walkSectionLabel
  , walkSection
  ) where

import Data.Char (isHexDigit)
import Data.List qualified as L
import Data.Maybe (fromMaybe, isNothing, listToMaybe, maybeToList)
import Data.Text qualified as T
import Data.Text.Read qualified as TR
import Flipstone.Prelude
import Text.Show (Show, show)

import Lockstep.Kernel.GitBasis (CommitId)

-- | The side of a change a line is on: as it was at the basis, or as it is in the result.
data Side
  = OldSide
  | NewSide
  deriving (Bounded, Enum, Eq, Show)

sideText :: Side -> T.Text
sideText side =
  T.pack $
    case side of
      OldSide -> "old"
      NewSide -> "new"

-- | One changed file, as Git lists it.
data FileChange
  = FileChange
  { changeStatus :: Char
  -- ^ A added, D deleted, M modified, R renamed, C copied, T type changed
  , changePath :: T.Text
  -- ^ its path in the result (for a deleted file, where it was)
  , changeOldPath :: Maybe T.Text
  -- ^ where a renamed or copied file was
  , changeOldMode :: T.Text
  , changeNewMode :: T.Text
  , changeOldBlob :: T.Text
  , changeNewBlob :: T.Text
  , changeCounts :: Maybe (Int, Int)
  -- ^ lines added and removed; none: Git compares it as binary
  }
  deriving (Eq, Show)

zeroBlob :: T.Text
zeroBlob =
  T.replicate 40 (T.pack "0")

changeKindLabel :: FileChange -> T.Text
changeKindLabel change =
  T.pack $
    case changeStatus change of
      'A' -> "Added"
      'D' -> "Deleted"
      'R' -> "Renamed"
      'C' -> "Copied"
      'T' -> "Type changed"
      _ -> "Changed"

changeBinary :: FileChange -> Bool
changeBinary change =
  isNothing (changeCounts change)

changeExecutable :: FileChange -> Bool
changeExecutable change =
  changeNewMode change == T.pack "100755"

changeLink :: FileChange -> Bool
changeLink change =
  changeNewMode change == T.pack "120000" || changeOldMode change == T.pack "120000"

-- | A full blob id (40 lowercase hex digits), not the all-zero one of a missing side.
blobIdValid :: T.Text -> Bool
blobIdValid blob =
  T.length blob == 40 && T.all (\c -> isHexDigit c && c `L.notElem` ['A' .. 'F']) blob && blob /= zeroBlob

{- | @git diff-tree -r -z -M --raw --no-abbrev@: each change is
@:oldmode newmode oldblob newblob status@, then its path (two paths for a
rename or copy). Anything else ends the list where it is.
-}
parseRaw :: [T.Text] -> [FileChange]
parseRaw tokens =
  case tokens of
    meta : rest
      | Just fields <- T.stripPrefix (T.pack ":") meta
      , [oldMode, newMode, oldBlob, newBlob, status] <- T.words fields
      , Just (kind, _) <- T.uncons status ->
          let
            change path old =
              FileChange
                { changeStatus = kind
                , changePath = path
                , changeOldPath = old
                , changeOldMode = oldMode
                , changeNewMode = newMode
                , changeOldBlob = oldBlob
                , changeNewBlob = newBlob
                , changeCounts = Nothing
                }
          in
            if kind `L.elem` ['R', 'C']
              then case rest of
                from : to : more -> change to (Just from) : parseRaw more
                _ -> []
              else case rest of
                path : more -> change path Nothing : parseRaw more
                _ -> []
    _ -> []

{- | @git diff-tree -r -z -M --numstat@: @added TAB removed TAB path@, or for a
rename an empty path followed by the old and new paths; @-@ for a binary
file. Each path with its counts (none: binary).
-}
parseNumstat :: [T.Text] -> [(T.Text, Maybe (Int, Int))]
parseNumstat tokens =
  case tokens of
    entry : rest ->
      case T.splitOn (T.pack "\t") entry of
        [added, removed, path]
          | T.null path ->
              case rest of
                _ : to : more -> (to, counts added removed) : parseNumstat more
                _ -> []
          | otherwise -> (path, counts added removed) : parseNumstat rest
        _ -> []
    [] -> []
 where
  counts added removed =
    case (TR.decimal added, TR.decimal removed) of
      (Right (a, r1), Right (d, r2)) | T.null r1 && T.null r2 -> Just (a, d)
      _ -> Nothing

-- | Each change with its counts, matched by its path in the result.
withCounts :: [(T.Text, Maybe (Int, Int))] -> [FileChange] -> [FileChange]
withCounts counted =
  fmap (\c -> c {changeCounts = join (L.lookup (changePath c) counted)})

data LineKind
  = ContextLine
  | AddedLine
  | RemovedLine
  deriving (Eq, Show)

-- | One line of a change, with its number on each side it is on.
data DiffLine
  = DiffLine
  { diffKind :: LineKind
  , diffOld :: Maybe Int
  , diffNew :: Maybe Int
  , diffText :: T.Text
  }
  deriving (Eq, Show)

data Hunk
  = Hunk
  { hunkHeader :: T.Text
  , hunkLines :: [DiffLine]
  }
  deriving (Eq, Show)

{- | One file's unified diff as its hunks. Header lines before the first hunk
and Git's "no newline at end of file" markers are not lines of the file.
-}
parseHunks :: T.Text -> [Hunk]
parseHunks diff =
  go (T.lines diff)
 where
  go lines' =
    case L.dropWhile (not . T.isPrefixOf (T.pack "@@ ")) lines' of
      header : rest ->
        case starts header of
          Just (old, new) ->
            let
              (body, more) = L.break (T.isPrefixOf (T.pack "@@ ")) rest
            in
              Hunk header (numbered old new body) : go more
          Nothing -> go rest
      [] -> []
  starts header =
    case T.words header of
      _ : old : new : _ -> (,) <$> start '-' old <*> start '+' new
      _ -> Nothing
  start sign field =
    case T.uncons field of
      Just (c, rest) | c == sign ->
        case TR.decimal (T.takeWhile (/= ',') rest) of
          Right (n, r) | T.null r -> Just n
          _ -> Nothing
      _ -> Nothing
  numbered old new body =
    case body of
      [] -> []
      line : rest ->
        case T.uncons line of
          Just (' ', text) -> DiffLine ContextLine (Just old) (Just new) text : numbered (old + 1) (new + 1) rest
          Just ('-', text) -> DiffLine RemovedLine (Just old) Nothing text : numbered (old + 1) new rest
          Just ('+', text) -> DiffLine AddedLine Nothing (Just new) text : numbered old (new + 1) rest
          Just ('\\', _) -> numbered old new rest
          Nothing -> DiffLine ContextLine (Just old) (Just new) T.empty : numbered (old + 1) (new + 1) rest
          _ -> []

-- | The text of line n (from 1) of a file, if it has one.
lineAt :: Int -> [T.Text] -> Maybe T.Text
lineAt n lines' =
  if n < 1 then Nothing else listToMaybe (L.drop (n - 1) lines')

{- | The anchor's context: the line and up to two lines either side, exactly,
so a comment can say whether what it was about is still there.
-}
contextAround :: Int -> [T.Text] -> T.Text
contextAround n lines' =
  T.intercalate (T.pack "\n") (L.take (min n 3 + 2) (L.drop (max 0 (n - 3)) lines'))

{- | Everything that makes one file's change what it is: its kind, where it
was (a rename's or copy's origin), its mode and blob before and after, and its
path. Each part is prefixed with its length, so no two changes share it. A
form names the file it was shown by this, so a change that differs in any part
(the same index, path or blobs in a different result) is refused, not taken
for it; and a review mark is carried only to a change with the same identity.
-}
fileIdentity :: FileChange -> T.Text
fileIdentity change =
  T.concat (fmap part [T.singleton (changeStatus change), fromMaybe T.empty (changeOldPath change), changeOldMode change, changeNewMode change, changeOldBlob change, changeNewBlob change, changePath change])
 where
  part t = T.pack (show (T.length t)) <> T.singleton ':' <> t

{- | A person's mark that they reviewed one file of one result: the file
before and after, and its whole identity ('fileIdentity'; none for a mark
recorded before R5's review fixes, which is never carried to another result).
-}
data Marked
  = Marked
  { markedResult :: CommitId
  , markedPath :: T.Text
  , markedOldBlob :: T.Text
  , markedNewBlob :: T.Text
  , markedIdentity :: Maybe T.Text
  }

data MarkState
  = -- | reviewed on this result
    MarkedHere
  | -- | reviewed on that result, where the file was exactly the same before and after
    CarriedFrom CommitId
  | -- | reviewed on that result, but the file is different here: to be reviewed again
    ChangedSince CommitId
  | Unmarked
  deriving (Eq, Show)

{- | What the person's marks (of this Work Unit's results) say of this file of
this result. A mark on this result holds when it is of this very change (its
identity, or for an older mark its blobs). A mark on another result is carried
only when its change has exactly this identity: the same kind, origin, modes,
blobs and path; a mode, rename or copy that differs, or an older mark that did
not record them, is to be reviewed again.
-}
markState :: CommitId -> FileChange -> [Marked] -> MarkState
markState shown change marks =
  let
    samePath = L.filter ((== changePath change) . markedPath) marks
    identity = fileIdentity change
    sameBlobs m = markedOldBlob m == changeOldBlob change && markedNewBlob m == changeNewBlob change
    here m = maybe (sameBlobs m) (== identity) (markedIdentity m)
    identical m = markedIdentity m == Just identity
  in
    case (L.find ((== shown) . markedResult) samePath, L.find identical samePath, samePath) of
      (Just m, _, _) | here m -> MarkedHere
      (_, Just m, _) -> CarriedFrom (markedResult m)
      (_, _, m : _) -> ChangedSince (markedResult m)
      _ -> Unmarked

-- | Where a file belongs in the walkthrough, by what the Contract says of it.
data WalkSection
  = ProtectedTests
  | InScope
  | OutsideScope
  deriving (Bounded, Enum, Eq, Ord, Show)

walkSectionLabel :: WalkSection -> T.Text
walkSectionLabel section =
  T.pack $
    case section of
      ProtectedTests -> "The tests the Contract protects"
      InScope -> "The change the Contract asked for"
      OutsideScope -> "Other files"

{- | A protected test (by its path), a file within the Contract's scope (a path
it names, or under a folder it names), or another.
-}
walkSection :: [T.Text] -> [T.Text] -> FileChange -> WalkSection
walkSection tests scope change =
  let
    paths = changePath change : maybeToList (changeOldPath change)
    under entry path =
      let
        folder = T.dropWhileEnd (== '/') entry
      in
        path == folder || (folder <> T.pack "/") `T.isPrefixOf` path
  in
    if L.any (`L.elem` tests) paths
      then ProtectedTests
      else
        if L.any (\p -> L.any (`under` p) scope) paths
          then InScope
          else OutsideScope
