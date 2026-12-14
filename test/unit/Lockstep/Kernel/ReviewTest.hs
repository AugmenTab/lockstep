module Lockstep.Kernel.ReviewTest
  ( tests
  ) where

import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Kernel.GitBasis (CommitId, commitIdFromText)
import Lockstep.Kernel.Review
  ( DiffLine (..)
  , FileChange (..)
  , Hunk (..)
  , LineKind (..)
  , MarkState (..)
  , Marked (..)
  , WalkSection (..)
  , blobIdValid
  , contextAround
  , lineAt
  , markState
  , parseHunks
  , parseNumstat
  , parseRaw
  , walkSection
  , withCounts
  )

blob :: Char -> T.Text
blob c =
  T.replicate 40 (T.singleton c)

-- | Two fixed results.
withResults :: (CommitId -> CommitId -> Assertion) -> Assertion
withResults check =
  case (commitIdFromText (blob 'a'), commitIdFromText (blob 'b')) of
    (Just first', Just second) -> check first' second
    _ -> assertFailure "a fixed commit id does not parse"

change :: T.Text -> T.Text -> T.Text -> FileChange
change path old new =
  FileChange
    { changeStatus = 'M'
    , changePath = path
    , changeOldPath = Nothing
    , changeOldMode = T.pack "100644"
    , changeNewMode = T.pack "100644"
    , changeOldBlob = old
    , changeNewBlob = new
    , changeCounts = Just (1, 1)
    }

-- | Raw and numstat output (NUL-separated tokens): a change, a rename and a binary addition.
parsed :: Assertion
parsed = do
  let
    raw =
      fmap
        T.pack
        [ ":100644 100755 " <> rep '1' <> " " <> rep '2' <> " M"
        , "run.sh"
        , ":100644 100644 " <> rep '3' <> " " <> rep '4' <> " R087"
        , "old/name.txt"
        , "new/name.txt"
        , ":000000 100644 " <> rep '0' <> " " <> rep '5' <> " A"
        , "logo.png"
        ]
    numstat = fmap T.pack ["3\t1\trun.sh", "2\t2\t", "old/name.txt", "new/name.txt", "-\t-\tlogo.png"]
    rep = L.replicate 40
    changes = withCounts (parseNumstat numstat) (parseRaw raw)
  fmap changePath changes @?= fmap T.pack ["run.sh", "new/name.txt", "logo.png"]
  fmap changeOldPath changes @?= [Nothing, Just (T.pack "old/name.txt"), Nothing]
  fmap changeStatus changes @?= "MRA"
  fmap changeCounts changes @?= [Just (3, 1), Just (2, 2), Nothing]
  -- A malformed entry ends the list where it is.
  parseRaw [T.pack "garbage", T.pack "x"] @?= []

-- | Hunks numbered on each side; "no newline" markers are not lines.
hunks :: Assertion
hunks =
  parseHunks
    ( T.unlines
        ( fmap
            T.pack
            [ "diff --git a/f b/f"
            , "--- a/f"
            , "+++ b/f"
            , "@@ -3,3 +3,3 @@ heading"
            , " same"
            , "-gone"
            , "+come"
            , "\\ No newline at end of file"
            , " end"
            ]
        )
    )
    @?= [ Hunk
            (T.pack "@@ -3,3 +3,3 @@ heading")
            [ DiffLine ContextLine (Just 3) (Just 3) (T.pack "same")
            , DiffLine RemovedLine (Just 4) Nothing (T.pack "gone")
            , DiffLine AddedLine Nothing (Just 4) (T.pack "come")
            , DiffLine ContextLine (Just 5) (Just 5) (T.pack "end")
            ]
        ]

-- | A comment's anchor: the line, and up to two lines either side, exactly.
anchors :: Assertion
anchors = do
  let
    file = fmap (T.pack . show) [1 .. 9 :: Int]
  lineAt 1 file @?= Just (T.pack "1")
  lineAt 0 file @?= Nothing
  lineAt 10 file @?= Nothing
  contextAround 1 file @?= T.pack "1\n2\n3"
  contextAround 5 file @?= T.pack "3\n4\n5\n6\n7"
  contextAround 9 file @?= T.pack "7\n8\n9"

blobs :: Assertion
blobs = do
  assertBool "a lowercase id" (blobIdValid (blob 'e'))
  assertBool "not the zero id" (not (blobIdValid (blob '0')))
  assertBool "not uppercase" (not (blobIdValid (blob 'E')))
  assertBool "not short" (not (blobIdValid (T.take 39 (blob 'e'))))

{- | A mark holds on its own result, is carried only where the file is the
same before and after, and is otherwise shown as older, never moved.
-}
marks :: Assertion
marks =
  withResults $ \first' second -> do
    let
      before = change (T.pack "f") (blob '1') (blob '2')
      mark = Marked first' (T.pack "f") (blob '1') (blob '2')
    markState first' before [mark] @?= MarkedHere
    markState second before [mark] @?= CarriedFrom first'
    markState second (change (T.pack "f") (blob '1') (blob '3')) [mark] @?= ChangedSince first'
    markState second (change (T.pack "f") (blob '9') (blob '2')) [mark] @?= ChangedSince first'
    markState second (change (T.pack "g") (blob '1') (blob '2')) [mark] @?= Unmarked
    markState second before [] @?= Unmarked

walkthrough :: Assertion
walkthrough = do
  let
    tests' = [T.pack "test/AppTest.hs"]
    scope = [T.pack "src/App/", T.pack "README.md"]
    at path = walkSection tests' scope (change (T.pack path) (blob '1') (blob '2'))
  at "test/AppTest.hs" @?= ProtectedTests
  at "src/App/Main.hs" @?= InScope
  at "README.md" @?= InScope
  at "src/Application.hs" @?= OutsideScope
  -- A file renamed out of a protected path is still shown with the protected tests.
  walkSection tests' scope (change (T.pack "elsewhere.hs") (blob '1') (blob '2')) {changeOldPath = Just (T.pack "test/AppTest.hs")} @?= ProtectedTests

tests :: TestTree
tests =
  testGroup
    "Review"
    [ testCase "changed files with their counts, renames and binaries, from Git's raw and numstat output" parsed
    , testCase "a file's diff as numbered hunks" hunks
    , testCase "a comment's anchor is its line with up to two lines either side" anchors
    , testCase "a blob id is 40 lowercase hex digits, not zero" blobs
    , testCase "a review mark is carried only where the file is exactly the same" marks
    , testCase "the walkthrough's sections follow the Contract" walkthrough
    ]
