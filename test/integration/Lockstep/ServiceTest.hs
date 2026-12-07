{- | R1 end to end over HTTP: the served application, a real PostgreSQL
database and real Git repositories. The test plays the launcher's part for
folder access.
-}
module Lockstep.ServiceTest
  ( tests
  ) where

import Data.ByteString qualified as BS
import Data.CaseInsensitive qualified as CI
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Network.HTTP.Types qualified as HTTP
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql
import System.Directory (createDirectoryIfMissing, doesDirectoryExist)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Database.Migrate (MigrationRefusal (..), migrate)
import Lockstep.Kernel.Identity (ProjectId (..), WorkUnitId (..), identityText, parseIdentity)
import Lockstep.Kernel.Queue (Column (..))
import Lockstep.Projects (ProjectView (..), loadProject)
import Lockstep.Session (Owner (..), findOwner)
import Lockstep.Support.Service
  ( Reply (..)
  , Service (..)
  , adminExecute
  , adminPool
  , eventually
  , get
  , git
  , grantFolders
  , header
  , openSession
  , post
  , refuseFolders
  , requireAdmin
  , send
  , withFreshDatabase
  , withService
  )
import Lockstep.WorkQueue (Queue (..), nextEligible, unitsIn)

tests :: TestTree
tests =
  testGroup
    "R1 service (real PostgreSQL, Git and HTTP)"
    [ testCase "every request is guarded: host, origin and session" guardedRequests
    , testCase "a one-time link opens a session; signing out everywhere ends it" sessions
    , testCase "a new project gets a repository with one initial commit and no work" newProject
    , testCase "adopting a repository keeps its files, uncommitted changes and branch" adoptedProject
    , testCase "a refused folder is reported and can be tried again" refusedFolder
    , testCase "the Work Queue keeps one order and refuses invalid changes" workQueue
    , testCase "settings refuse unsafe folders and keep the owner's choices" settings
    , testCase "the previous Lockstep's database is refused and left untouched" legacyDatabase
    ]

guardedRequests :: Assertion
guardedRequests =
  withService $ \service -> do
    health <- get service Nothing "/health"
    (replyStatus health, replyBody health) @?= (200, T.pack "ok")
    asset <- get service Nothing "/static/htmx.min.js"
    replyStatus asset @?= 200
    let
      hostHeader = (CI.mk (TE.encodeUtf8 (T.pack "Host")), TE.encodeUtf8 (T.pack ("evil.example:" <> show (servicePort service))))
    rebound <- send service HTTP.methodGet "/" [hostHeader] BS.empty
    replyStatus rebound @?= 400
    noOrigin <- send service HTTP.methodPost "/session" [] BS.empty
    replyStatus noOrigin @?= 403
    otherOrigin <- send service HTTP.methodPost "/session" [(CI.mk (TE.encodeUtf8 (T.pack "Origin")), TE.encodeUtf8 (T.pack "http://evil.example"))] BS.empty
    replyStatus otherOrigin @?= 403
    anonymous <- get service Nothing "/"
    replyStatus anonymous @?= 303
    header "Location" anonymous @?= Just (T.pack "/session/ended")
    assertBool "CSP on every response" (maybe False (T.isInfixOf (T.pack "script-src 'self'")) (header "Content-Security-Policy" anonymous))
    header "X-Frame-Options" anonymous @?= Just (T.pack "DENY")
    forged <- get service (Just (TE.encodeUtf8 (T.pack "lockstep_session=forged"))) "/"
    replyStatus forged @?= 303

sessions :: Assertion
sessions =
  withService $ \service -> do
    cookie <- openSession service
    home <- get service (Just cookie) "/"
    replyStatus home @?= 200
    assertBool "the owner's home page" (T.pack "Your projects" `T.isInfixOf` replyBody home)
    -- A grant works once.
    stale <- post service Nothing "/session" [("token", "not-a-real-token")]
    replyStatus stale @?= 403
    second <- openSession service
    signOut <- post service (Just second) "/session/revoke-all" []
    replyStatus signOut @?= 303
    afterFirst <- get service (Just cookie) "/"
    afterSecond <- get service (Just second) "/"
    (replyStatus afterFirst, replyStatus afterSecond) @?= (303, 303)

newProject :: Assertion
newProject =
  withService $ \service -> do
    cookie <- openSession service
    project <- createProject service cookie [("name", "Queue Demo"), ("kind", "new"), ("repository", "create")]
    view <- loadView service project
    L.length (queueUnits (viewQueue view)) @?= 0
    folders <- grantFolders service
    let
      path = serviceHome service <> "/Projects/queue-demo"
    folders @?= [(T.pack "rw", T.pack "create", T.pack path)]
    ready <- waitForSetup service project
    case ready of
      Repository.SetupReady -> pure ()
      _ -> assertFailure "the repository was not set up"
    commits <- git path ["rev-list", "--count", "HEAD"]
    branch <- git path ["branch", "--show-current"]
    status <- git path ["status", "--porcelain"]
    (commits, branch, status) @?= (T.pack "1", T.pack "main", T.empty)
    overview <- get service (Just cookie) ("/projects/" <> T.unpack (identityText project))
    replyStatus overview @?= 200
    assertBool "the overview shows the branch" (T.pack "main" `T.isInfixOf` replyBody overview)

adoptedProject :: Assertion
adoptedProject =
  withService $ \service -> do
    cookie <- openSession service
    let
      path = serviceRoot service <> "/other-drive/legacy-app"
    createDirectoryIfMissing True path
    _ <- git path ["init", "-q", "-b", "work"]
    BS.writeFile (path <> "/a.txt") (utf8 "first\n")
    _ <- git path ["add", "a.txt"]
    _ <- git path ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-q", "-m", "start"]
    BS.writeFile (path <> "/a.txt") (utf8 "changed\n")
    BS.writeFile (path <> "/untracked.txt") (utf8 "new\n")
    headBefore <- git path ["rev-parse", "HEAD"]
    statusBefore <- git path ["status", "--porcelain"]
    project <- createProject service cookie [("name", "Legacy App"), ("kind", "existing"), ("repository", "local"), ("location", path)]
    folders <- grantFolders service
    -- R1 only inspects an adopted repository, so it is shared read-only.
    folders @?= [(T.pack "ro", T.pack "adopt", T.pack path)]
    ready <- waitForSetup service project
    case ready of
      Repository.SetupReady -> pure ()
      Repository.SetupFailed reason -> assertFailure ("adoption failed: " <> T.unpack reason)
      Repository.AwaitingAccess -> assertFailure "still waiting"
    headAfter <- git path ["rev-parse", "HEAD"]
    statusAfter <- git path ["status", "--porcelain"]
    branch <- git path ["branch", "--show-current"]
    content <- BS.readFile (path <> "/a.txt")
    (headAfter, statusAfter, branch, content) @?= (headBefore, statusBefore, T.pack "work", utf8 "changed\n")
    -- The same folder, or one inside it, cannot belong to a second project.
    again <- post service (Just cookie) "/projects/setup" (setupForm [("name", "Twice"), ("kind", "existing"), ("repository", "local"), ("location", path)])
    nested <- post service (Just cookie) "/projects/setup" (setupForm [("name", "Nested"), ("kind", "existing"), ("repository", "local"), ("location", path <> "/sub")])
    (replyStatus again, replyStatus nested) @?= (409, 409)

refusedFolder :: Assertion
refusedFolder =
  withService $ \service -> do
    cookie <- openSession service
    project <- createProject service cookie [("name", "Refused"), ("kind", "new"), ("repository", "create")]
    refuseFolders service (T.pack "Docker could not share this folder.")
    failed <- waitForSetup service project
    case failed of
      Repository.SetupFailed reason -> reason @?= T.pack "Docker could not share this folder."
      _ -> assertFailure "the refusal was not recorded"
    page <- get service (Just cookie) ("/projects/" <> T.unpack (identityText project))
    assertBool "the reason is shown" (T.pack "Docker could not share this folder." `T.isInfixOf` replyBody page)
    assertBool "recovery is offered" (T.pack "Try again" `T.isInfixOf` replyBody page)
    retry <- post service (Just cookie) ("/projects/" <> T.unpack (identityText project) <> "/repository/retry") []
    replyStatus retry @?= 303
    _ <- grantFolders service
    ready <- waitForSetup service project
    case ready of
      Repository.SetupReady -> pure ()
      _ -> assertFailure "the retried setup did not complete"
    exists <- doesDirectoryExist (serviceHome service <> "/Projects/refused/.git")
    exists @?= True

workQueue :: Assertion
workQueue =
  withService $ \service -> do
    cookie <- openSession service
    project <- createProject service cookie [("name", "Board"), ("kind", "new"), ("repository", "create")]
    let
      projectPath = "/projects/" <> T.unpack (identityText project)
      addWork title column = do
        reply <- post service (Just cookie) (projectPath <> "/work") [("title", title), ("column", column)]
        replyStatus reply @?= 303
    addWork "Alpha" "backlog"
    addWork "Bravo" "ready"
    addWork "Charlie" "ready"
    empty <- post service (Just cookie) (projectPath <> "/work") [("title", "  "), ("column", "ready")]
    replyStatus empty @?= 422
    alpha <- unitNamed service project "Alpha"
    bravo <- unitNamed service project "Bravo"
    charlie <- unitNamed service project "Charlie"
    -- Vertical drag: Charlie to the top of Ready.
    moved <- move service cookie charlie "ready" 0
    replyStatus moved @?= 303
    readyOrder service project >>= (@?= [charlie, bravo])
    eligible service project >>= (@?= Just charlie)
    -- Charlie now waits on Alpha, so Bravo is the first eligible card; Charlie keeps its place.
    depends <- addDependency service cookie charlie alpha
    replyStatus depends @?= 303
    readyOrder service project >>= (@?= [charlie, bravo])
    eligible service project >>= (@?= Just bravo)
    cycle <- addDependency service cookie alpha charlie
    replyStatus cycle @?= 409
    assertBool "the cycle is explained" (T.pack "cycle" `T.isInfixOf` replyBody cycle)
    -- Horizontal drags only between Backlog and Ready.
    done <- move service cookie bravo "done" 0
    replyStatus done @?= 409
    progress <- move service cookie bravo "in-progress" 0
    replyStatus progress @?= 409
    toBacklog <- move service cookie bravo "backlog" 0
    replyStatus toBacklog @?= 303
    readyOrder service project >>= (@?= [charlie])
    eligible service project >>= (@?= Nothing)
    -- An edit based on an old revision is refused.
    stale <- post service (Just cookie) ("/work/" <> T.unpack (identityText alpha) <> "/move") [("revision", "999"), ("column", "ready"), ("position", "0")]
    replyStatus stale @?= 409
    -- A prerequisite from another project is refused.
    other <- createProject service cookie [("name", "Other"), ("kind", "new"), ("repository", "create")]
    _ <- post service (Just cookie) ("/projects/" <> T.unpack (identityText other) <> "/work") [("title", "Delta"), ("column", "backlog")]
    delta <- unitNamed service other "Delta"
    crossing <- addDependency service cookie alpha delta
    replyStatus crossing @?= 409
    -- The board shows all six columns, and only the units of its project.
    board <- get service (Just cookie) (projectPath <> "/queue")
    replyStatus board @?= 200
    for_ ["Backlog", "Ready", "In progress", "Needs attention", "In review", "Done"] $ \column ->
      assertBool column (T.pack column `T.isInfixOf` replyBody board)
    assertBool "no other project's unit" (not (T.pack "Delta" `T.isInfixOf` replyBody board))
    -- A title with quotes reaches the editor's form whole (Brigid 0.4 leaves `value` unescaped).
    addWork "Say \"hi\" to 'Ops'" "backlog"
    quoted <- unitNamed service project "Say \"hi\" to 'Ops'"
    editor <- get service (Just cookie) ("/work/" <> T.unpack (identityText quoted))
    replyStatus editor @?= 200
    assertBool "the title field holds the whole title" (T.pack "value=\"Say &#34;hi&#34; to &#39;Ops&#39;\"" `T.isInfixOf` replyBody editor)

settings :: Assertion
settings =
  withService $ \service -> do
    cookie <- openSession service
    root <- post service (Just cookie) "/settings/general" [("projects_directory", "/"), ("setup_preference", "ask")]
    replyStatus root @?= 422
    home <- post service (Just cookie) "/settings/general" [("projects_directory", serviceHome service), ("setup_preference", "ask")]
    replyStatus home @?= 422
    saved <- post service (Just cookie) "/settings/general" [("projects_directory", "/Volumes/Work/projects"), ("setup_preference", "direct")]
    replyStatus saved @?= 303
    page <- get service (Just cookie) "/settings/general"
    assertBool "the directory is kept" (T.pack "/Volumes/Work/projects" `T.isInfixOf` replyBody page)
    newPage <- get service (Just cookie) "/projects/new"
    assertBool "direct setup is the remembered preference" (T.pack "Create project" `T.isInfixOf` replyBody newPage)
    people <- post service (Just cookie) "/settings/people" [("workspace_name", "Studio"), ("display_name", "Sam")]
    replyStatus people @?= 303
    unavailable <- get service (Just cookie) "/settings/providers"
    assertBool "unavailable sections say so" (T.pack "not available" `T.isInfixOf` T.toLower (replyBody unavailable))

legacyDatabase :: Assertion
legacyDatabase = do
  admin <- requireAdmin
  withFreshDatabase admin $ \database -> do
    adminExecute admin database "CREATE TABLE lockstep_schema_migrations (id integer PRIMARY KEY)"
    pool <- adminPool admin database
    result <- O.runOrville pool migrate
    case result of
      Left LegacyDatabase -> pure ()
      _ -> assertFailure "a legacy database was not refused"
    tables <-
      O.runOrville pool $
        O.executeAndDecode
          O.SelectQuery
          (RawSql.fromString "SELECT tablename::text AS name FROM pg_catalog.pg_tables WHERE schemaname = 'public' ORDER BY tablename")
          (O.annotateSqlMarshallerEmptyAnnotation (O.marshallField id (O.unboundedTextField "name")))
    tables @?= [T.pack "lockstep_schema_migrations"]

-- Helpers ------------------------------------------------------------------------

utf8 :: String -> BS.ByteString
utf8 =
  TE.encodeUtf8 . T.pack

-- | The direct setup form with defaults for every field not given.
setupForm :: [(String, String)] -> [(String, String)]
setupForm given =
  let
    defaults =
      [ ("mode", "direct")
      , ("step", "0")
      , ("action", "create")
      , ("description", "")
      , ("location", "")
      , ("branch", "")
      , ("sources", "direct")
      , ("provider", "default")
      , ("environment", "auto")
      , ("constraints", "")
      , ("build", "")
      , ("test", "")
      , ("delivery", "local")
      ]
  in
    given <> L.filter (\(key, _) -> L.all ((/= key) . fst) given) defaults

createProject :: Service -> BS.ByteString -> [(String, String)] -> IO ProjectId
createProject service cookie given = do
  reply <- post service (Just cookie) "/projects/setup" (setupForm given)
  case (replyStatus reply, header "Location" reply >>= T.stripPrefix (T.pack "/projects/") >>= parseIdentity) of
    (303, Just project) -> pure project
    (status, _) -> assertFailure ("creating a project answered " <> show status <> ": " <> T.unpack (T.take 400 (replyBody reply)))

loadView :: Service -> ProjectId -> IO ProjectView
loadView service project = do
  view <-
    O.runOrville (servicePool service) $ do
      owner <- findOwner
      maybe (pure Nothing) (\o -> loadProject (DB.entityKey (ownerWorkspace o)) project) owner
  maybe (assertFailure "the project was not found in the owner's workspace") pure view

-- | The repository's setup state once it is no longer waiting for access.
waitForSetup :: Service -> ProjectId -> IO Repository.SetupState
waitForSetup service project = do
  let
    current = Repository.repositorySetup . DB.entity . viewRepository <$> loadView service project
  eventually "the repository setup to finish" $ do
    state <- current
    pure $ case state of
      Repository.AwaitingAccess -> False
      _ -> True
  current

unitNamed :: Service -> ProjectId -> String -> IO WorkUnitId
unitNamed service project title = do
  view <- loadView service project
  case L.find ((== T.pack title) . WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity) (queueUnits (viewQueue view)) of
    Just unit -> pure (DB.entityKey unit)
    Nothing -> assertFailure ("no Work Unit titled " <> title)

revisionOf :: Service -> WorkUnitId -> ProjectId -> IO String
revisionOf service unit project = do
  view <- loadView service project
  case L.find ((== unit) . DB.entityKey) (queueUnits (viewQueue view)) of
    Just found ->
      let
        WorkUnit.Revision n = WorkUnit.workUnitRevision (DB.entity found)
      in
        pure (show n)
    Nothing -> assertFailure "the Work Unit is gone"

projectOf :: Service -> WorkUnitId -> IO ProjectId
projectOf service unit = do
  found <- O.runOrville (servicePool service) (O.findEntity DB.workUnitTable unit)
  maybe (assertFailure "the Work Unit is gone") (pure . WorkUnit.workUnitProjectId . DB.entity) found

move :: Service -> BS.ByteString -> WorkUnitId -> String -> Int -> IO Reply
move service cookie unit column position = do
  project <- projectOf service unit
  revision <- revisionOf service unit project
  post service (Just cookie) ("/work/" <> T.unpack (identityText unit) <> "/move") [("revision", revision), ("column", column), ("position", show position)]

addDependency :: Service -> BS.ByteString -> WorkUnitId -> WorkUnitId -> IO Reply
addDependency service cookie unit prerequisite = do
  project <- projectOf service unit
  revision <- revisionOf service unit project
  post service (Just cookie) ("/work/" <> T.unpack (identityText unit) <> "/dependencies") [("revision", revision), ("prerequisite", T.unpack (identityText prerequisite)), ("dependency_kind", "technical")]

readyOrder :: Service -> ProjectId -> IO [WorkUnitId]
readyOrder service project =
  fmap DB.entityKey . unitsIn Ready . viewQueue <$> loadView service project

eligible :: Service -> ProjectId -> IO (Maybe WorkUnitId)
eligible service project =
  nextEligible . viewQueue <$> loadView service project
