{- | Inspecting a repository runs nothing the repository names (R1-B1).

Each fixture is armed: its configuration names a harmless program that only
creates a sentinel file, and plain @git status@ is shown to run it. Lockstep's
inspection of the same repository must not create the sentinel, and must
still see that the worktree has uncommitted changes.
-}
module Lockstep.GitInspectionTest
  ( tests
  ) where

import Data.ByteString qualified as BS
import Data.Text qualified as T
import Flipstone.Prelude
import System.Directory (createDirectory, doesFileExist, removeFile)
import System.IO (FilePath)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (setFileMode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))

import Lockstep.Effects.Git (WorktreeState (..), observeRepository, observeWorktreeState)
import Lockstep.Support.Project (utf8)
import Lockstep.Support.Service (git)

tests :: TestTree
tests =
  testGroup
    "Git inspection runs nothing the repository names"
    [ testCase "a file-system monitor the repository configures is not run" (sentinelNotRun fsmonitor)
    , testCase "a clean filter the repository's attributes name is not run" (sentinelNotRun cleanFilter)
    , testCase "an ordinary dirty worktree is still seen as dirty, a clean one as clean" ordinaryWorktree
    ]

-- | Arms a committed repository so that Git would run the program.
type Arm = FilePath -> FilePath -> IO ()

fsmonitor :: Arm
fsmonitor repo program =
  () <$ git repo ["config", "core.fsmonitor", program]

cleanFilter :: Arm
cleanFilter repo program = do
  _ <- git repo ["config", "filter.sentinel.clean", program]
  BS.writeFile (repo <> "/.gitattributes") (utf8 "*.txt filter=sentinel\n")

-- | A repository with one commit and an uncommitted change to a.txt.
committedRepository :: FilePath -> IO ()
committedRepository repo = do
  _ <- git repo ["init", "-q", "-b", "main"]
  BS.writeFile (repo <> "/a.txt") (utf8 "first\n")
  _ <- git repo ["add", "a.txt"]
  _ <- git repo ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-q", "-m", "start"]
  -- The same size, so Git has to read the file (through any filter) to see the change.
  BS.writeFile (repo <> "/a.txt") (utf8 "fixed\n")

sentinelNotRun :: Arm -> Assertion
sentinelNotRun arm =
  withSystemTempDirectory "lockstep-git" $ \root -> do
    let
      repo = root <> "/repo"
      sentinel = root <> "/sentinel"
      program = root <> "/program"
    createDirectory repo
    committedRepository repo
    BS.writeFile program (utf8 ("#!/bin/sh\ntouch '" <> sentinel <> "'\ncat\n"))
    setFileMode program 0o755
    arm repo program
    -- Armed: Git on its own runs the program.
    _ <- git repo ["status", "--porcelain"]
    armed <- doesFileExist sentinel
    assertBool "the fixture is armed (plain git status ran the program)" armed
    removeFile sentinel
    -- Lockstep's inspection does not.
    observed <- observeRepository repo Nothing
    assertBool "the repository is observed" (either (const False) (const True) observed)
    state <- inspect repo
    ran <- doesFileExist sentinel
    assertBool "the repository's program was not run" (not ran)
    worktreeDirty state @?= True

ordinaryWorktree :: Assertion
ordinaryWorktree =
  withSystemTempDirectory "lockstep-git" $ \root -> do
    let
      repo = root <> "/repo"
    createDirectory repo
    committedRepository repo
    dirty <- inspect repo
    worktreeDirty dirty @?= True
    _ <- git repo ["checkout", "-q", "--", "a.txt"]
    clean <- inspect repo
    (worktreeDirty clean, worktreeBranch clean) @?= (False, Just (T.pack "main"))
    BS.writeFile (repo <> "/new.txt") (utf8 "untracked\n")
    untracked <- inspect repo
    worktreeDirty untracked @?= True

inspect :: FilePath -> IO WorktreeState
inspect repo =
  observeWorktreeState repo >>= either (const (assertFailure "the worktree could not be inspected")) pure
