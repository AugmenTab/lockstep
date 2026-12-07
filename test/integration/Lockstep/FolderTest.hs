{- | Project folders (R1-B2, B3, B5), with the real service and the real
launcher (@./lockstep folders@; only Docker is stood in for): folders are
checked as they physically are, overlaps are refused even when they arrive at
once, answers count only for the request they decide, a folder stays bound to
the directory it was authorized as, a wrong or broken setup can be corrected
without touching anyone's files, and an out-of-date setup result never
overrides a newer change.
-}
module Lockstep.FolderTest
  ( tests
  ) where

import Control.Concurrent (threadDelay)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import System.Directory
  ( createDirectoryIfMissing
  , createDirectoryLink
  , doesDirectoryExist
  , listDirectory
  , removeDirectoryLink
  , renameDirectory
  )
import System.IO (FilePath)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import UnliftIO qualified

import Lockstep.Data.Repository qualified as Repository
import Lockstep.Database qualified as DB
import Lockstep.Effects.GitSupervisor (CommitMeta (..), initializeRepository)
import Lockstep.Kernel.Identity (ProjectId, identityText)
import Lockstep.Mounts (MountStatus (..))
import Lockstep.Projects (Answer (..), ProjectView (..), settleSetup)
import Lockstep.Support.Project (createProject, loadView, projectPath, setupForm, setupState, utf8, waitForSetup)
import Lockstep.Support.Service
  ( Reply (..)
  , Service (..)
  , applyFolders
  , desiredFolders
  , dockerRuns
  , eventually
  , git
  , openSession
  , post
  , refuseSharing
  , withService
  )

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
    , testCase "Lockstep's own interrupted start is finished, published or not" interruptedStart
    , testCase "an unrelated repository without commits or refs is never taken over" unrelatedUnborn
    , testCase "an unrelated repository with a detached HEAD and no refs is never taken over" unrelatedDetached
    , testCase "a ready project whose folder disappears is reported after a restart, and found again" folderRemoved
    , testCase "a setup result for the old folder does not undo a change of folder" staleSetupAfterChange
    , testCase "a refusal of the previous request does not fail a retry" oldRefusalAfterRetry
    , testCase "another repository at the same path is refused until it is authorized" replacementRepository
    , testCase "a link that now leads to another folder is refused until it is authorized again" retargetedLink
    , testCase "a created folder that is gone is not created again" vanishedFolder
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

-- | The project folders of the last time the service was started: (source, target, access).
lastShared :: Service -> IO [(T.Text, T.Text, T.Text)]
lastShared service = do
  runs <- dockerRuns service
  let
    field name value =
      case L.find (T.isPrefixOf (T.pack (name <> "="))) (T.splitOn (T.pack ",") value) of
        Just f -> T.drop (L.length name + 1) f
        Nothing -> T.empty
    mount value =
      (field "source" value, field "target" value, if T.pack "readonly" `L.elem` T.splitOn (T.pack ",") value then T.pack "ro" else T.pack "rw")
    mounts run =
      let
        ws = T.words run
      in
        [mount value | (flag, value) <- L.zip ws (L.drop 1 ws), flag == T.pack "--mount"]
  pure $ case L.reverse runs of
    final : _ -> mounts final
    [] -> []

at :: FilePath -> String -> (T.Text, T.Text, T.Text)
at path access =
  (T.pack path, T.pack path, T.pack access)

newIn :: Service -> BS.ByteString -> String -> String -> IO ProjectId
newIn service cookie name location =
  createProject service cookie [("name", name), ("kind", "new"), ("repository", "create"), ("location", location)]

adoptForm :: String -> String -> [(String, String)]
adoptForm name location =
  setupForm [("name", name), ("kind", "existing"), ("repository", "local"), ("location", location)]

repositoryOf :: Service -> ProjectId -> IO (DB.Entity Repository.Repository)
repositoryOf service project =
  viewRepository <$> loadView service project

commitIn :: FilePath -> String -> IO ()
commitIn path file = do
  BS.writeFile (path <> "/" <> file) (utf8 (file <> "\n"))
  _ <- git path ["add", file]
  () <$ git path ["-c", "user.name=Someone", "-c", "user.email=someone@example.invalid", "commit", "-q", "-m", file]

-- | The launcher's latest answer about the folder: its line in @mounts.status@.
launcherAnswer :: Service -> FilePath -> IO T.Text
launcherAnswer service path = do
  contents <- BS.readFile (serviceState service <> "/mounts.status")
  let
    about line = L.take 1 (L.drop 1 (T.splitOn (T.pack "\t") line)) == [T.pack path]
  pure (T.unlines (L.filter about (T.lines (TE.decodeUtf8 contents))))

-- | The ready project's setup fails (for whatever reason the service sees first).
failed :: Service -> ProjectId -> Assertion
failed service project =
  eventually "the setup to fail" $ do
    state <- setupState service project
    pure $ case state of
      Repository.SetupFailed _ -> True
      _ -> False

-- | Another request for the folders: a new project somewhere else.
anotherRequest :: Service -> BS.ByteString -> String -> IO ProjectId
anotherRequest service cookie name =
  newIn service cookie name (serviceRoot service <> "/others/" <> name)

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
      assertBool ("shared: " <> path) (at path "rw" `L.elem` shared)
    -- Nothing else of the home folder is shared.
    L.length shared @?= 3

homeAlias :: Assertion
homeAlias =
  withService $ \service -> do
    cookie <- openSession service
    let
      alias = serviceRoot service <> "/looks-harmless"
    createDirectoryLink (serviceHome service) alias
    project <- createProject service cookie (adoptForm "Alias" alias)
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
    second <- createProject service cookie (adoptForm "Inside" (alias <> "/real"))
    _ <- applyFolders service
    failedWith service second (T.pack "another project's folder")
    -- The first project keeps its folder.
    setupState service first >>= \s -> case s of
      Repository.SetupReady -> pure ()
      _ -> assertFailure "the first project lost its folder"
    lastShared service >>= (@?= [at real "rw"])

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
      (utf8 ("request\t1-00000000000000000000000000000000\n" <> L.concatMap (\(_, _, path) -> "ok\t" <> T.unpack path <> "\n") folders))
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
    commitIn right "readme"
    project <- createProject service cookie (adoptForm "App" wrong)
    _ <- applyFolders service
    failedWith service project (T.pack "Git repository")
    -- Corrected in the configuration editor.
    corrected <- post service (Just cookie) (projectPath project <> "/configuration") (adoptForm "App" right)
    replyStatus corrected @?= 303
    _ <- applyFolders service
    ready service project
    lastShared service >>= (@?= [at right "ro"])
    desiredFolders service >>= (@?= [(T.pack "ro", T.pack "adopt", T.pack right)])
    listDirectory wrong >>= (@?= ["holiday.jpg"])
    BS.readFile (wrong <> "/holiday.jpg") >>= (@?= utf8 "not a repository")

{- | Two interruptions of Lockstep's own start, with the real initializer: one
before the repository was published (its unfinished build is begun again), one
after (the published repository is accepted as it is, not made again).
-}
interruptedStart :: Assertion
interruptedStart =
  withService $ \service -> do
    cookie <- openSession service
    let
      unpublished = serviceRoot service <> "/half-built"
      published = serviceRoot service <> "/built-not-recorded"
      meta = CommitMeta {metaMessage = T.pack "Start\n", metaEpoch = 1700000000}
    createDirectoryIfMissing True unpublished
    createDirectoryIfMissing True published
    first <- newIn service cookie "Half Built" unpublished
    second <- newIn service cookie "Built" published
    firstToken <- identityText . DB.entityKey <$> repositoryOf service first
    secondToken <- identityText . DB.entityKey <$> repositoryOf service second
    -- What a start that stopped before publishing leaves: its build directory, unfinished.
    let
      building = unpublished <> "/.lockstep-start-" <> T.unpack firstToken
    createDirectoryIfMissing True building
    _ <- git building ["init", "-q", "--bare"]
    -- What a start that stopped after publishing, before recording, leaves.
    made <- initializeRepository published secondToken (T.pack "main") meta
    commit <- either (assertFailure . T.unpack) pure made
    _ <- applyFolders service
    ready service first
    ready service second
    git unpublished ["rev-list", "--count", "HEAD"] >>= (@?= T.pack "1")
    listDirectory unpublished >>= (@?= [".git"])
    git published ["rev-parse", "HEAD"] >>= (@?= commit)
    git published ["rev-list", "--count", "HEAD"] >>= (@?= T.pack "1")

-- | Git's own record of a repository, compared before and after.
gitState :: FilePath -> IO (BS.ByteString, BS.ByteString, T.Text, [FilePath])
gitState path = do
  headFile <- BS.readFile (path <> "/.git/HEAD")
  config <- BS.readFile (path <> "/.git/config")
  refs <- git path ["for-each-ref"]
  entries <- L.sort <$> listDirectory (path <> "/.git")
  pure (headFile, config, refs, entries)

unrelatedUnborn :: Assertion
unrelatedUnborn =
  withService $ \service -> do
    cookie <- openSession service
    let
      path = serviceRoot service <> "/someone-started"
    createDirectoryIfMissing True path
    _ <- git path ["init", "-q", "-b", "trunk"]
    before <- gitState path
    project <- newIn service cookie "Unborn" path
    _ <- applyFolders service
    failedWith service project (T.pack "not empty")
    gitState path >>= (@?= before)
    listDirectory path >>= (@?= [".git"])

unrelatedDetached :: Assertion
unrelatedDetached =
  withService $ \service -> do
    cookie <- openSession service
    let
      path = serviceRoot service <> "/detached"
    createDirectoryIfMissing True path
    _ <- git path ["init", "-q", "-b", "original"]
    _ <- git path ["-c", "user.name=Someone", "-c", "user.email=someone@example.invalid", "commit", "-q", "--allow-empty", "-m", "theirs"]
    _ <- git path ["checkout", "-q", "--detach"]
    _ <- git path ["branch", "-q", "-D", "original"]
    headBefore <- git path ["rev-parse", "HEAD"]
    git path ["for-each-ref"] >>= (@?= T.empty)
    before <- gitState path
    project <- newIn service cookie "Detached" path
    _ <- applyFolders service
    failedWith service project (T.pack "not empty")
    gitState path >>= (@?= before)
    git path ["rev-parse", "HEAD"] >>= (@?= headBefore)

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
    -- It comes back; trying again finds the same folder and repository.
    renameDirectory away path
    retried <- post service (Just cookie) (projectPath project <> "/repository/retry") []
    replyStatus retried @?= 303
    _ <- applyFolders service
    ready service project
    git path ["rev-parse", "HEAD"] >>= (@?= headBefore)
    stray <- doesDirectoryExist away
    stray @?= False

{- | A setup that read the project's first folder settles only after the
owner chose another: its result (here, "ready" for the old folder) is not
applied, and nothing is created in the old folder.
-}
staleSetupAfterChange :: Assertion
staleSetupAfterChange =
  withService $ \service -> do
    cookie <- openSession service
    let
      old = serviceRoot service <> "/first-choice"
      new = serviceRoot service <> "/second-choice"
    createDirectoryIfMissing True old
    project <- newIn service cookie "Moving" old
    seen <- repositoryOf service project
    let
      oldRequest = Repository.repositoryAwaits (DB.entity seen)
      move = setupForm [("name", "Moving"), ("kind", "new"), ("repository", "create"), ("location", new)]
    changed <- post service (Just cookie) (projectPath project <> "/configuration") move
    replyStatus changed @?= 303
    O.runOrville (servicePool service) (settleSetup seen (Just (Answer oldRequest MountReady)))
    current <- DB.entity <$> repositoryOf service project
    (Repository.repositoryPath current == Repository.repositoryPath (DB.entity seen)) @?= False
    case Repository.repositorySetup current of
      Repository.AwaitingAccess -> pure ()
      _ -> assertFailure "the old setup's result was applied"
    listDirectory old >>= (@?= [])
    _ <- applyFolders service
    ready service project
    exists <- doesDirectoryExist (new <> "/.git")
    exists @?= True
    listDirectory old >>= (@?= [])

{- | The reconciler read the launcher's refusal of the previous request; the
owner chose Try again before it settled. The old refusal does not fail the
new attempt.
-}
oldRefusalAfterRetry :: Assertion
oldRefusalAfterRetry =
  withService $ \service -> do
    cookie <- openSession service
    refuseSharing service "retrying"
    project <- newIn service cookie "Retrying" (serviceRoot service <> "/retrying")
    _ <- applyFolders service
    failedWith service project (T.pack "Docker could not share")
    refused <- Repository.repositoryAwaits . DB.entity <$> repositoryOf service project
    retried <- post service (Just cookie) (projectPath project <> "/repository/retry") []
    replyStatus retried @?= 303
    current <- repositoryOf service project
    O.runOrville (servicePool service) (settleSetup current (Just (Answer refused (MountRefused (T.pack "the old refusal")))))
    setupState service project >>= \s -> case s of
      Repository.AwaitingAccess -> pure ()
      _ -> assertFailure "the previous request's refusal failed the retry"
    refuseSharing service ""
    _ <- applyFolders service
    ready service project

{- | The adopted repository's folder is emptied and another repository is made
in the same directory: trying again refuses it; saving the configuration
again authorizes it.
-}
replacementRepository :: Assertion
replacementRepository =
  withService $ \service -> do
    cookie <- openSession service
    let
      path = serviceRoot service <> "/shared-name"
      kept = serviceRoot service <> "/original-git"
    createDirectoryIfMissing True path
    _ <- git path ["init", "-q", "-b", "main"]
    commitIn path "original"
    project <- createProject service cookie (adoptForm "Same Name" path)
    _ <- applyFolders service
    ready service project
    -- The repository goes (moved aside, kept) while Lockstep is stopped; another takes its place.
    renameDirectory (path <> "/.git") kept
    serviceRestart service
    failedWith service project (T.pack "not available")
    _ <- git path ["init", "-q", "-b", "main"]
    commitIn path "replacement"
    replacement <- git path ["rev-parse", "HEAD"]
    retried <- post service (Just cookie) (projectPath project <> "/repository/retry") []
    replyStatus retried @?= 303
    _ <- applyFolders service
    failedWith service project (T.pack "different repository")
    -- The owner confirms this is the repository they want.
    authorized <- post service (Just cookie) (projectPath project <> "/configuration") (adoptForm "Same Name" path)
    replyStatus authorized @?= 303
    _ <- applyFolders service
    ready service project
    inspected <- Repository.repositoryInspection . DB.entity <$> repositoryOf service project
    (inspected >>= Repository.inspectionHead) @?= Just replacement

{- | A project created through a link; the link is changed to lead to another
existing folder. The next request refuses the folder (and shares nothing new)
until it is authorized again.
-}
retargetedLink :: Assertion
retargetedLink =
  withService $ \service -> do
    cookie <- openSession service
    let
      link = serviceRoot service <> "/current"
      first = serviceRoot service <> "/release-1"
      second = serviceRoot service <> "/release-2"
    createDirectoryIfMissing True first
    createDirectoryIfMissing True (second <> "/app")
    createDirectoryLink first link
    project <- newIn service cookie "Linked" (link <> "/app")
    _ <- applyFolders service
    ready service project
    lastShared service >>= (@?= [(T.pack (first <> "/app"), T.pack (link <> "/app"), T.pack "rw")])
    removeDirectoryLink link
    createDirectoryLink second link
    _ <- anotherRequest service cookie "Unrelated"
    _ <- applyFolders service
    failed service project
    answer <- launcherAnswer service (link <> "/app")
    assertBool (T.unpack answer) (T.pack "no longer the one you authorized" `T.isInfixOf` answer)
    shared <- lastShared service
    assertBool "the new target is not shared" (L.all (\(source, _, _) -> not (T.pack second `T.isPrefixOf` source)) shared)
    listDirectory (second <> "/app") >>= (@?= [])
    -- Authorized again: the folder the link leads to now is accepted (empty, so it is created as a new repository).
    authorized <- post service (Just cookie) (projectPath project <> "/configuration") (setupForm [("name", "Linked"), ("kind", "new"), ("repository", "create"), ("location", link <> "/app")])
    replyStatus authorized @?= 303
    _ <- applyFolders service
    ready service project
    exists <- doesDirectoryExist (second <> "/app/.git")
    exists @?= True

vanishedFolder :: Assertion
vanishedFolder =
  withService $ \service -> do
    cookie <- openSession service
    let
      path = serviceRoot service <> "/drive/project"
      away = serviceRoot service <> "/drive-away"
    project <- newIn service cookie "Vanishing" path
    _ <- applyFolders service
    ready service project
    -- The drive is disconnected while Lockstep runs; the folder's place is empty.
    renameDirectory (serviceRoot service <> "/drive") away
    _ <- anotherRequest service cookie "Meanwhile"
    _ <- applyFolders service
    failed service project
    answer <- launcherAnswer service path
    assertBool (T.unpack answer) (T.pack "is not there" `T.isInfixOf` answer)
    recreated <- doesDirectoryExist path
    recreated @?= False
