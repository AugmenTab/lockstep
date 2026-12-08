module Lockstep.SetupTest
  ( tests
  ) where

import Data.Bifunctor (bimap)
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, isNothing)
import Data.Text qualified as T
import Flipstone.Prelude
import GHC.Real (even)
import Test.QuickCheck qualified as QC
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))
import Test.Tasty.QuickCheck (testProperty)
import Text.Show (show)

import Lockstep.Data.HostPath (HostPath, authorizableDirectory, hostPathFromText, hostPathToText, hostPathsOverlap)
import Lockstep.Data.ProjectConfiguration (ProjectKind (..), RepositoryChoice (..))
import Lockstep.Data.Repository (Access (..), GitIdentity (..), MountGeneration (..))
import Lockstep.Mounts (MountIntent (..), MountRequest (..), MountStatus (..), Staged (..), parseRequestId, parseStatus, renderDesired, requestGeneration, requestIdText)
import Lockstep.Setup (SetupDraft (..), ValidSetup (..), branchProblem, completeSetup, emptyDraft, folderName)

home :: Maybe T.Text
home =
  Just (T.pack "/Users/owner")

path :: String -> Either String T.Text
path =
  fmap hostPathToText . hostPathFromText home . T.pack

hostPath :: String -> Either String HostPath
hostPath =
  hostPathFromText home . T.pack

tests :: TestTree
tests =
  testGroup
    "Lockstep.Setup"
    [ testCase "host paths are absolute, normalized, and expand ~/ to the owner's home" $ do
        path "~/Projects/demo" @?= Right (T.pack "/Users/owner/Projects/demo")
        path "/Volumes/Work//code/" @?= Right (T.pack "/Volumes/Work/code")
        assertBool "relative" (isLeft (path "Projects/demo"))
        assertBool "dot-dot" (isLeft (path "/Users/owner/../other"))
        assertBool "control" (isLeft (path "/tmp/a\nb"))
        assertBool "~ without a known home" (isLeft (hostPathFromText Nothing (T.pack "~/x")))
    , testCase "the filesystem, the home folder and its ancestors are never authorizable" $ do
        let
          authorizable = fmap (either (const False) (const True) . authorizableDirectory home) . hostPath
        authorizable "/" @?= Right False
        authorizable "/Users/owner" @?= Right False
        authorizable "/Users" @?= Right False
        authorizable "/Users/owner/Projects/demo" @?= Right True
        authorizable "/Volumes/External/repo" @?= Right True
    , testCase "overlap is containment, not a shared name prefix" $ do
        let
          overlap a b = hostPathsOverlap <$> hostPath a <*> hostPath b
        overlap "/a/b" "/a/b/c" @?= Right True
        overlap "/a/b" "/a/bc" @?= Right False
    , testCase "folder names are lowercase, dashed and never empty" $ do
        folderName (T.pack "My  Shiny App!") @?= T.pack "my-shiny-app"
        folderName (T.pack "???") @?= T.pack "project"
    , testCase "branch names follow Git's rules" $ do
        branchProblem (T.pack "") @?= Nothing
        branchProblem (T.pack "feature/queue") @?= Nothing
        assertBool "space" (isJust (branchProblem (T.pack "a b")))
        assertBool "dots" (isJust (branchProblem (T.pack "a..b")))
        assertBool "dash" (isJust (branchProblem (T.pack "-x")))
        assertBool "lock" (isJust (branchProblem (T.pack "x.lock")))
    , testCase "a new project without a folder goes in the projects directory, named after it" $ do
        let
          draft = emptyDraft {draftName = T.pack "Queue Demo"}
        fmap (\p -> fmap (hostPathToText . validFolder) (completeSetup home p draft)) (hostPath "~/Projects")
          @?= Right (Right (T.pack "/Users/owner/Projects/queue-demo"))
    , testCase "an existing project needs its folder, and the home folder is refused" $ do
        let
          existing = emptyDraft {draftName = T.pack "Old", draftKind = ExistingProject, draftRepository = LocalFolder}
          problemSection d = either (Just . fst) (const Nothing) . (\p -> completeSetup home p d)
        fmap (problemSection existing) (hostPath "~/Projects") @?= Right (Just 1)
        fmap (problemSection existing {draftLocation = T.pack "~"}) (hostPath "~/Projects") @?= Right (Just 1)
        fmap (problemSection existing {draftLocation = T.pack "/Volumes/Disk/old"}) (hostPath "~/Projects") @?= Right Nothing
    , testCase "a project needs a name, reported in the first section" $
        fmap (either (Just . fst) (const Nothing) . (\p -> completeSetup home p emptyDraft)) (hostPath "~/Projects") @?= Right (Just 0)
    , testCase "system folders, Lockstep's own paths and their parents are never authorizable; case is ignored" $ do
        let
          authorizable = fmap (either (const False) (const True) . authorizableDirectory home) . hostPath
        authorizable "/etc/app" @?= Right False
        authorizable "/usr/local/src/app" @?= Right False
        authorizable "/state/app" @?= Right False
        authorizable "/opt/lockstep" @?= Right False
        authorizable "/opt" @?= Right False
        authorizable "/USERS/OWNER" @?= Right False
        authorizable "/Volumes" @?= Right False
        authorizable "/opt/code/app" @?= Right True
    , testCase "overlap ignores letter case" $
        (hostPathsOverlap <$> hostPath "/Volumes/Work/App" <*> hostPath "/volumes/work/app/sub") @?= Right True
    , testCase "the launcher's decisions are read by folder for the request they answer; unreadable lines are ignored" $ do
        let
          status = parseStatus (T.pack "request\t7-abc123\nok\t/a/b\t16777229:42\t\nerror\t/c\tNot shared\nok\t/d\t\t.lockstep-start-x/16777229:7\nnonsense\nerror\trelative\tx\nok\t/e\t\n")
          identity (GitIdentity t) = t
          answer s =
            case s of
              MountReady git staged -> Right (fmap identity git, fmap (\(Staged name i) -> (name, identity i)) staged)
              MountRefused reason -> Left reason
        fmap (\(request, decisions) -> (requestIdText request, requestGeneration request == MountGeneration 7, fmap (bimap hostPathToText answer) (Map.toList decisions))) status
          @?= Just
            ( T.pack "7-abc123"
            , True
            ,
              [ (T.pack "/a/b", Right (Just (T.pack "16777229:42"), Nothing))
              , (T.pack "/c", Left (T.pack "Not shared"))
              , (T.pack "/d", Right (Nothing, Just (T.pack ".lockstep-start-x", T.pack "16777229:7")))
              , (T.pack "/e", Right (Nothing, Nothing))
              ]
            )
        -- An answer that does not say which request (and generation) it decides is no answer.
        assertBool "no request line" (isNothing (parseStatus (T.pack "ok\t/a/b\n")))
        assertBool "no generation" (isNothing (parseStatus (T.pack "request\tabc123\nok\t/a/b\n")))
    , testProperty "the desired list names its request, then one tab-separated line per folder with its grant, sorted by path" $
        QC.forAll (QC.sublistOf [1 .. 9 :: Int]) $ \ns ->
          let
            requests =
              [ MountRequest p (if even n then ReadWrite else ReadOnly) (if n > 4 then MountCreate else MountAdopt) (T.pack ("grant-" <> show n))
              | n <- ns
              , Right p <- [hostPath ("/v/project-" <> show (10 - n))]
              ]
          in
            case parseRequestId (T.pack "12-abc123") of
              Nothing -> False
              Just request ->
                let
                  rendered = T.lines (renderDesired request requests)
                  folders = L.drop 1 rendered
                  paths = fmap (T.takeWhileEnd (/= '\t')) folders
                in
                  L.take 1 rendered == [T.pack "request\t12-abc123"]
                    && L.length folders == L.length ns
                    && L.all ((== 4) . L.length . T.splitOn (T.pack "\t")) folders
                    && paths == L.sort paths
    ]
