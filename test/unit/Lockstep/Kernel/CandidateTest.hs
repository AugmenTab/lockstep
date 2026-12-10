{-# LANGUAGE OverloadedStrings #-}

-- | The candidate's wire format and what the Supervisor lets a VM change.
module Lockstep.Kernel.CandidateTest
  ( tests
  ) where

import Data.ByteString qualified as BS
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (testCase, (@?=))

import Lockstep.Kernel.Candidate
  ( Frame (..)
  , FrameLimits (..)
  , ProtectedFile (..)
  , classify
  , encodeFrames
  , frameLimits
  , parseFrames
  , protectedIntact
  , treeConflicts
  )
import Lockstep.Kernel.GitBasis (Change (..), TreeEntry (..), TreeMode (..))

tests :: TestTree
tests =
  testGroup
    "R2 candidate frames"
    [ testCase "frames round-trip: files, executables, links, empty and binary contents" roundTrip
    , testCase "malformed, invalid, duplicated, too many and too large frames are refused with their codes" refusals
    , testCase "changes against the basis: added, changed, made executable, removed; unchanged files are not changes" changes
    , testCase "a new or changed link, or a link made a file, is refused; limits on changes" specialFiles
    , testCase "a protected test must keep its exact bytes, as a file" protectedTests
    , testCase "frames that are not one tree (twice, through .git, beneath a file or link) are named" conflicts
    ]

frames :: [Frame]
frames =
  [ Frame "README.md" ModeFile "hello\n"
  , Frame "bin/run" ModeExecutable "#!/bin/sh\nexit 0\n"
  , Frame "current" ModeSymlink "bin/run"
  , Frame "empty" ModeFile ""
  , Frame "data.bin" ModeFile (BS.pack [0, 255, 10, 0])
  ]

roundTrip :: IO ()
roundTrip =
  parseFrames frameLimits (encodeFrames frames) @?= Right frames

refusals :: IO ()
refusals = do
  parseFrames frameLimits "" @?= Right []
  parseFrames frameLimits "zREADME\NUL1\NULx" @?= Left "frame-malformed"
  parseFrames frameLimits "fREADME\NUL5\NULabc" @?= Left "frame-malformed"
  parseFrames frameLimits "fREADME\NULfive\NULabcde" @?= Left "frame-malformed"
  parseFrames frameLimits "fREADME" @?= Left "frame-malformed"
  parseFrames frameLimits (encodeFrames [Frame "../escape" ModeFile "x"]) @?= Left "frame-path-invalid"
  parseFrames frameLimits (encodeFrames [Frame ".git/config" ModeFile "x"]) @?= Left "frame-path-invalid"
  parseFrames frameLimits "f\255\NUL1\NULx" @?= Left "frame-path-invalid"
  parseFrames frameLimits (encodeFrames [Frame "a" ModeFile "1", Frame "a" ModeFile "2"]) @?= Left "frame-duplicated"
  parseFrames (FrameLimits 1 10) (encodeFrames [Frame "a" ModeFile "1", Frame "b" ModeFile "2"]) @?= Left "frame-too-many"
  parseFrames (FrameLimits 10 3) (encodeFrames [Frame "a" ModeFile "1234"]) @?= Left "file-too-large"

basis :: [TreeEntry]
basis =
  [ TreeEntry "README.md" ModeFile "blob-readme"
  , TreeEntry "gone.txt" ModeFile "blob-gone"
  , TreeEntry "link" ModeSymlink "blob-link"
  , TreeEntry "tool" ModeFile "blob-tool"
  ]

changes :: IO ()
changes =
  classify
    100
    1000
    basis
    [ (Frame "README.md" ModeFile "same", "blob-readme")
    , (Frame "link" ModeSymlink "target", "blob-link")
    , (Frame "tool" ModeExecutable "#!", "blob-tool")
    , (Frame "new.txt" ModeFile "new", "blob-new")
    ]
    @?= Right
      [ Change "gone.txt" Nothing
      , Change "new.txt" (Just (ModeFile, "new"))
      , Change "tool" (Just (ModeExecutable, "#!"))
      ]

specialFiles :: IO ()
specialFiles = do
  classify 100 1000 basis [(Frame "new-link" ModeSymlink "README.md", "blob-x")] @?= Left "special-file"
  classify 100 1000 basis [(Frame "link" ModeSymlink "elsewhere", "blob-changed")] @?= Left "special-file"
  classify 100 1000 basis [(Frame "link" ModeFile "now a file", "blob-file")] @?= Left "special-file"
  classify 1 1000 [] [(Frame "a" ModeFile "1", "b1"), (Frame "b" ModeFile "2", "b2")] @?= Left "changes-too-many"
  classify 100 3 [] [(Frame "a" ModeFile "1234", "b1")] @?= Left "changes-too-large"

protectedTests :: IO ()
protectedTests = do
  let
    protected = [ProtectedFile "tests/a.sh" "exit 0\n", ProtectedFile "tests/b.sh" "exit 1\n"]
  protectedIntact protected [Frame "tests/a.sh" ModeFile "exit 0\n", Frame "tests/b.sh" ModeExecutable "exit 1\n"] @?= []
  protectedIntact protected [Frame "tests/a.sh" ModeFile "exit 0 # changed\n", Frame "tests/b.sh" ModeFile "exit 1\n"] @?= ["tests/a.sh"]
  protectedIntact protected [Frame "tests/a.sh" ModeFile "exit 0\n"] @?= ["tests/b.sh"]
  protectedIntact protected [Frame "tests/a.sh" ModeSymlink "exit 0\n", Frame "tests/b.sh" ModeFile "exit 1\n"] @?= ["tests/a.sh"]

conflicts :: IO ()
conflicts = do
  treeConflicts frames @?= []
  -- A basis link where a protected test needs a directory: the test would be written through the link.
  treeConflicts [Frame "tests" ModeSymlink "/outside", Frame "tests/a.sh" ModeFile "exit 0\n"] @?= ["tests/a.sh"]
  treeConflicts [Frame "lib" ModeFile "x", Frame "lib/deep/b.py" ModeFile "y"] @?= ["lib/deep/b.py"]
  treeConflicts [Frame "a" ModeFile "1", Frame "a" ModeFile "2"] @?= ["a"]
  treeConflicts [Frame ".git/hooks/pre-commit" ModeFile "x", Frame "../up" ModeFile "y"] @?= ["../up", ".git/hooks/pre-commit"]
