{- | Project folders (R1-B2, B3, B5), with the real service and the real
launcher (@./lockstep folders@; only Docker is stood in for): folders are
checked as they physically are, overlaps are refused even when they arrive at
once, answers count only for the request they decide, and a wrong or broken
setup can be corrected without touching anyone's files.
-}
module Lockstep.FolderTest
  ( tests
  ) where

import Control.Concurrent (threadDelay)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import System.Directory (createDirectoryIfMissing, createDirectoryLink, doesDirectoryExist, listDirectory, renameDirectory)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import UnliftIO qualified

import Lockstep.Data.Repository qualified as Repository
import Lockstep.Kernel.Identity (ProjectId)
import Lockstep.Support.Project (createProject, projectPath, setupForm, setupState, utf8, waitForSetup)
import Lockstep.Support.Service (Reply (..), Service (..), applyFolders, desiredFolders, dockerRuns, git, openSession, post, withService)

tests :: TestTree
tests =
  testGroup
    "Project folders (real launcher and service)"
    [ testCase "projects in separate folders anywhere, outside the default one, are all shared" independentFolders
    , testCase "a link to the home folder is refused as the home folder" homeAlias
    , testCase "a link to another project's folder is refused as that folder" projectAlias
    , testCase "two projects asking for one folder at once: one is created, one refused" concurrentCreates
    , testCase "an answer to an older request is ignored" staleAnswer
    , testCase "a project set up in the wrong folder is moved; the wrong folder is left as it was and no longer shared" wrongFolder
    , testCase "an interrupted start is finished; a folder holding another repository is refused" interruptedStart
    , testCase "a ready project whose folder disappears is reported after a restart" folderRemoved
    ]

ready :: Service -> ProjectId -> Assertion
ready service project = do
  state <- waitForSetup service project
  case state of
    Repository.SetupReady -> pure ()
    Repository.SetupFailed reason -> assertFailure ("setup failed: " <> T.unpack reason)
    Repository.AwaitingAccess -> assertFailure "setup is still waiting"

failedWith :: Service -> ProjectId -> T.Text -> Assertion
failedWith service project expected = do
  state <- waitForSetup service project
  case state of
    Repository.SetupFailed reason -> assertBool (T.unpack reason) (expected `T.isInfixOf` reason)
    Repository.SetupReady -> assertFailure ("setup succeeded; expected a failure mentioning: " <> T.unpack expected)
    Repository.AwaitingAccess -> assertFailure "setup is still waiting"

-- | The folders of the last time the service was started.
lastShared :: Service -> IO [T.Text]
lastShared service = do
  runs <- dockerRuns service
  let
    own volume = L.any ((`T.isInfixOf` volume) . T.pack) [":/state", ":/config/", ":/opt/lockstep:"]
    volumes run =
      let
        ws = T.words run
      in
        [value | (flag, value) <- L.zip ws (L.drop 1 ws), flag == T.pack "--volume", not (own value)]
  pure $ case L.reverse runs of
    final : _ -> volumes final
    [] -> []

newIn :: Service -> BS.ByteString -> String -> String -> IO ProjectId
newIn service cookie name location =
  createProject service cookie [("name", name), ("kind", "new"), ("repository", "create"), ("location", location)]

independentFolders :: Assertion
independentFolders =
  withService $ \service -> do
    cookie <- openSession service
    let
      first = serviceRoot service <> "/drive-one/apps/first"
      second = serviceRoot service <> "/drive-two/second"
    one <- newIn service cookie "First" first
    two <- newIn service cookie "Second" second
    default' <- createProject service cookie [("name", "Third"), ("kind", "new"), ("repository", "create")]
    _ <- applyFolders service
    traverse_ (ready service) [one, two, default']
    shared <- lastShared service
    for_ [first, second, serviceHome service <> "/Projects/third"] $ \path ->
      assertBool ("shared: " <> path) (T.pack (path <> ":" <> path <> ":rw") `L.elem` shared)
    -- Nothing else of the home folder is shared.
    L.length shared @?= 3

homeAlias :: Assertion
homeAlias =
  withService $ \service -> do
    cookie <- openSession service
    let
      alias = serviceRoot service <> "/looks-harmless"
    createDirectoryLink (serviceHome service) alias
    project <- createProject service cookie [("name", "Alias"), ("kind", "existing"), ("repository", "local"), ("location", alias)]
    _ <- applyFolders service
    failedWith service project (T.pack "home folder")
    lastShared service >>= (@?= [])

projectAlias :: Assertion
projectAlias =
  withService $ \service -> do
    cookie <- openSession service
    let
      real = serviceRoot service <> "/work/real"
      alias = serviceRoot service <> "/elsewhere"
    first <- newIn service cookie "Real" real
    _ <- applyFolders service
    ready service first
    createDirectoryLink (serviceRoot service <> "/work") alias
    second <- createProject service cookie [("name", "Inside"), ("kind", "existing"), ("repository", "local"), ("location", alias <> "/real")]
    _ <- applyFolders service
    failedWith service second (T.pack "another project's folder")
    -- The first project keeps its folder.
    setupState service first >>= \s -> case s of
      Repository.SetupReady -> pure ()
      _ -> assertFailure "the first project lost its folder"
    lastShared service >>= (@?= [T.pack (real <> ":" <> real <> ":rw")])

concurrentCreates :: Assertion
concurrentCreates =
  withService $ \service -> do
    cookie <- openSession service
    let
      shared = serviceRoot service <> "/contested"
      attempt name = post service (Just cookie) "/projects/setup" (setupForm [("name", name), ("kind", "new"), ("repository", "create"), ("location", shared)])
      nested name = post service (Just cookie) "/projects/setup" (setupForm [("name", name), ("kind", "new"), ("repository", "create"), ("location", shared <> "/inner")])
    replies <- UnliftIO.pooledMapConcurrently id [attempt "One", attempt "Two", nested "Three", attempt "Four"]
    let
      statuses = fmap replyStatus replies
    (L.length (L.filter (== 303) statuses), L.length (L.filter (== 409) statuses)) @?= (1, 3)
    folders <- desiredFolders service
    L.length folders @?= 1

staleAnswer :: Assertion
staleAnswer =
  withService $ \service -> do
    cookie <- openSession service
    project <- createProject service cookie [("name", "Waiting"), ("kind", "new"), ("repository", "create")]
    folders <- desiredFolders service
    -- An answer for some other request, saying every folder is ready.
    BS.writeFile
      (serviceState service <> "/mounts.status")
      (utf8 ("request\t00000000000000000000000000000000\n" <> L.concatMap (\(_, _, path) -> "ok\t" <> T.unpack path <> "\n") folders))
    threadDelay 3000000
    state <- setupState service project
    case state of
      Repository.AwaitingAccess -> pure ()
      _ -> assertFailure "an answer to another request was used"
    _ <- applyFolders service
    ready service project

wrongFolder :: Assertion
wrongFolder =
  withService $ \service -> do
    cookie <- openSession service
    let
      wrong = serviceRoot service <> "/photos"
      right = serviceRoot service <> "/code/app"
    createDirectoryIfMissing True wrong
    BS.writeFile (wrong <> "/holiday.jpg") (utf8 "not a repository")
    createDirectoryIfMissing True right
    _ <- git right ["init", "-q", "-b", "main"]
    BS.writeFile (right <> "/readme") (utf8 "app\n")
    _ <- git right ["add", "readme"]
    _ <- git right ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-q", "-m", "start"]
    let
      adopt location = setupForm [("name", "App"), ("kind", "existing"), ("repository", "local"), ("location", location)]
    project <- createProject service cookie (adopt wrong)
    _ <- applyFolders service
    failedWith service project (T.pack "Git repository")
    -- Corrected in the configuration editor.
    corrected <- post service (Just cookie) (projectPath project <> "/configuration") (adopt right)
    replyStatus corrected @?= 303
    _ <- applyFolders service
    ready service project
    lastShared service >>= (@?= [T.pack (right <> ":" <> right <> ":ro")])
    desiredFolders service >>= (@?= [(T.pack "ro", T.pack "adopt", T.pack right)])
    listDirectory wrong >>= (@?= ["holiday.jpg"])
    BS.readFile (wrong <> "/holiday.jpg") >>= (@?= utf8 "not a repository")

interruptedStart :: Assertion
interruptedStart =
  withService $ \service -> do
    cookie <- openSession service
    let
      interrupted = serviceRoot service <> "/half-done"
      elsewhere = serviceRoot service <> "/someone-elses"
    -- A start that stopped right after `git init`.
    createDirectoryIfMissing True interrupted
    _ <- git interrupted ["init", "-q", "-b", "main"]
    first <- newIn service cookie "Half Done" interrupted
    -- A folder that already holds an unrelated repository with history.
    createDirectoryIfMissing True elsewhere
    _ <- git elsewhere ["init", "-q", "-b", "main"]
    BS.writeFile (elsewhere <> "/theirs.txt") (utf8 "theirs\n")
    _ <- git elsewhere ["add", "theirs.txt"]
    _ <- git elsewhere ["-c", "user.name=Someone", "-c", "user.email=someone@example.invalid", "commit", "-q", "-m", "theirs"]
    headBefore <- git elsewhere ["rev-parse", "HEAD"]
    second <- newIn service cookie "Foreign" elsewhere
    _ <- applyFolders service
    ready service first
    commits <- git interrupted ["rev-list", "--count", "HEAD"]
    commits @?= T.pack "1"
    failedWith service second (T.pack "empty")
    headAfter <- git elsewhere ["rev-parse", "HEAD"]
    headAfter @?= headBefore

folderRemoved :: Assertion
folderRemoved =
  withService $ \service -> do
    cookie <- openSession service
    let
      path = serviceRoot service <> "/ephemeral"
      away = serviceRoot service <> "/unplugged"
    project <- newIn service cookie "Ephemeral" path
    _ <- applyFolders service
    ready service project
    headBefore <- git path ["rev-parse", "HEAD"]
    -- The folder goes away (a drive is unplugged) while Lockstep is stopped.
    renameDirectory path away
    serviceRestart service
    failedWith service project (T.pack "not available")
    -- It comes back; trying again finds the same repository.
    renameDirectory away path
    retried <- post service (Just cookie) (projectPath project <> "/repository/retry") []
    replyStatus retried @?= 303
    _ <- applyFolders service
    ready service project
    git path ["rev-parse", "HEAD"] >>= (@?= headBefore)
    stray <- doesDirectoryExist away
    stray @?= False
