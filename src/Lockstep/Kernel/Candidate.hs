{- | The candidate's wire format and the Supervisor's rules for it, pure.

A workspace crosses between the service and a VM as a sequence of frames,
one per file: a kind byte (@f@ a file, @x@ an executable file, @l@ a symbolic
link, whose bytes are its target), the path, a NUL, the length in decimal, a
NUL, and that many bytes. The service writes the basis this way; the VM's
guest executor writes the candidate back the same way (the files Git would
consider: tracked, and untracked but not ignored). Everything a VM sends is
untrusted: 'parseFrames' and 'classify' decide what it may change.

Ignore rules only ever leave out new files. A file of the basis that is
missing from the candidate is a removal, which the review and the diff show;
nothing a VM does can hide a change to a file that is sent.
-}
module Lockstep.Kernel.Candidate
  ( Frame (..)
  , encodeFrames
  , FrameLimits (..)
  , frameLimits
  , parseFrames
  , classify
  , treeConflicts
  , ProtectedFile (..)
  , protectedIntact
  ) where

import Data.ByteString qualified as BS
import Data.ByteString.Builder qualified as Builder
import Data.ByteString.Char8 qualified as BS8
import Data.ByteString.Lazy qualified as LBS
import Data.Char qualified as Char
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes)
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Text.Show (Show)

import Lockstep.Kernel.GitBasis (Change (..), TreeEntry (..), TreeMode (..), treePathValid)

data Frame
  = Frame
  { framePath :: T.Text
  , frameMode :: TreeMode
  , frameBytes :: BS.ByteString
  }
  deriving (Eq, Show)

encodeFrames :: [Frame] -> BS.ByteString
encodeFrames =
  LBS.toStrict . Builder.toLazyByteString . foldMap one
 where
  one frame =
    Builder.char7 (kindChar (frameMode frame))
      <> Builder.byteString (TE.encodeUtf8 (framePath frame))
      <> Builder.word8 0
      <> Builder.intDec (BS.length (frameBytes frame))
      <> Builder.word8 0
      <> Builder.byteString (frameBytes frame)

kindChar :: TreeMode -> Char
kindChar mode =
  case mode of
    ModeFile -> 'f'
    ModeExecutable -> 'x'
    ModeSymlink -> 'l'

data FrameLimits
  = FrameLimits
  { maxFiles :: Int
  , maxFileBytes :: Int
  }
  deriving (Eq, Show)

-- | 100 000 files, 16 MiB a file (the snapshot's own limits).
frameLimits :: FrameLimits
frameLimits =
  FrameLimits {maxFiles = 100000, maxFileBytes = 16777216}

{- | The frames of a stream, or a refusal: @frame-malformed@ (a bad kind,
missing NUL, a length that is not a decimal number or runs past the end),
@frame-path-invalid@ (not UTF-8, or not a valid tree path), @frame-duplicated@
(a path twice), @frame-too-many@, @file-too-large@.
-}
parseFrames :: FrameLimits -> BS.ByteString -> Either T.Text [Frame]
parseFrames limits =
  go Set.empty []
 where
  go seen acc rest
    | BS.null rest = Right (L.reverse acc)
    | Set.size seen >= maxFiles limits = Left (T.pack "frame-too-many")
    | otherwise = do
        (mode, afterKind) <- kind rest
        let
          (rawPath, afterPath) = BS.break (== 0) afterKind
          (rawLength, afterLength) = BS.break (== 0) (BS.drop 1 afterPath)
        path <- either (const (Left (T.pack "frame-path-invalid"))) Right (TE.decodeUtf8' rawPath)
        size <- decimal rawLength
        when (BS.null afterPath || BS.null afterLength) (Left malformed)
        when (not (treePathValid path)) (Left (T.pack "frame-path-invalid"))
        when (Set.member path seen) (Left (T.pack "frame-duplicated"))
        when (size > maxFileBytes limits) (Left (T.pack "file-too-large"))
        let
          body = BS.drop 1 afterLength
        when (BS.length body < size) (Left malformed)
        go (Set.insert path seen) (Frame path mode (BS.take size body) : acc) (BS.drop size body)
  kind bytes =
    case BS8.uncons bytes of
      Just ('f', rest) -> Right (ModeFile, rest)
      Just ('x', rest) -> Right (ModeExecutable, rest)
      Just ('l', rest) -> Right (ModeSymlink, rest)
      _ -> Left malformed
  decimal raw
    | BS.null raw || BS.length raw > 9 || not (BS8.all Char.isDigit raw) = Left malformed
    | otherwise = Right (BS8.foldl' (\n c -> n * 10 + (Char.ord c - Char.ord '0')) 0 raw)
  malformed =
    T.pack "frame-malformed"

{- | The changes the candidate makes to the basis, each frame given with its
Git blob id. A file whose mode and blob id match its basis entry is
unchanged; any other file is a change; a basis entry without a frame is a
removal. A symbolic link may only be one the basis has, unchanged
(@special-file@ otherwise: Lockstep never commits a new or changed link).
@changes-too-many@ past the count, @changes-too-large@ past the bytes.
-}
classify :: Int -> Int -> [TreeEntry] -> [(Frame, T.Text)] -> Either T.Text [Change]
classify maxChanges maxBytes basis frames = do
  changed <- traverse changeOf frames
  let
    present = Set.fromList (fmap (framePath . fst) frames)
    removed = [Change (entryPath e) Nothing | e <- basis, not (Set.member (entryPath e) present)]
    changes = L.sortOn changePath (catMaybes changed <> removed)
    bytes = L.sum [BS.length b | Change _ (Just (_, b)) <- changes]
  if L.length changes > maxChanges
    then Left (T.pack "changes-too-many")
    else
      if bytes > maxBytes
        then Left (T.pack "changes-too-large")
        else Right changes
 where
  original =
    Map.fromList [(entryPath e, e) | e <- basis]
  changeOf (frame, blob) =
    case (frameMode frame, Map.lookup (framePath frame) original) of
      (ModeSymlink, Just e)
        | entryMode e == ModeSymlink && entryBlob e == blob -> Right Nothing
      (ModeSymlink, _) -> Left (T.pack "special-file")
      (_, Just e)
        | entryMode e == ModeSymlink -> Left (T.pack "special-file")
        | entryMode e == frameMode frame && entryBlob e == blob -> Right Nothing
      (mode, _) -> Right (Just (Change (framePath frame) (Just (mode, frameBytes frame))))

{- | The paths that keep the frames from being one tree (R2-B4): a path given
twice, one that is not a valid tree path (such as one through @.git@), or one
beneath another frame: a file or link where it needs a directory. A
workspace restored from such frames would be written through a link, or have
one file put in place of another; it is refused instead.
-}
treeConflicts :: [Frame] -> [T.Text]
treeConflicts frames =
  L.nub (L.sort (duplicated <> invalid <> beneath))
 where
  paths = fmap framePath frames
  present = Set.fromList paths
  duplicated = Map.keys (Map.filter (> (1 :: Int)) (Map.fromListWith (+) [(p, 1) | p <- paths]))
  invalid = [p | p <- paths, not (treePathValid p)]
  beneath = [p | p <- paths, L.any (`Set.member` present) (ancestors p)]
  ancestors p =
    let
      segments = T.splitOn (T.pack "/") p
    in
      [T.intercalate (T.pack "/") (L.take n segments) | n <- [1 .. L.length segments - 1]]

-- | A file the Contract fixes: the candidate must hold exactly these bytes at this path.
data ProtectedFile
  = ProtectedFile
  { protectedPath :: T.Text
  , protectedBytes :: BS.ByteString
  }
  deriving (Eq, Show)

-- | The protected files the candidate changed, removed or made something else.
protectedIntact :: [ProtectedFile] -> [Frame] -> [T.Text]
protectedIntact protected frames =
  [ protectedPath p
  | p <- protected
  , Just (protectedBytes p) `L.notElem` [Just (frameBytes f) | f <- frames, framePath f == protectedPath p, frameMode f /= ModeSymlink]
  ]
