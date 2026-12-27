{- | R1 end to end over HTTP: the served application, a real PostgreSQL
database and real Git repositories, with the real launcher answering folder
requests (Docker stood in for; see "Lockstep.Support.Service").
-}
module Lockstep.ServiceTest
  ( tests
  ) where

import Data.ByteString qualified as BS
import Data.CaseInsensitive qualified as CI
import Data.Foldable (for_)
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Traversable (for)
import Flipstone.Prelude
import Network.HTTP.Types qualified as HTTP
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.AutoMigration qualified as AM
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql
import System.Directory (createDirectoryIfMissing, doesDirectoryExist)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Data.Repository qualified as Repository
import Lockstep.Database qualified as DB
import Lockstep.Database.Migrate (MigrationRefusal (..), migrate, migrateSchema, schemaDrops)
import Lockstep.Database.Schema (lockstepSchema)
import Lockstep.Kernel.Identity (DependencyId (..), WorkUnitId (..), identityText)
import Lockstep.Projects (ProjectView (..))
import Lockstep.Session (findOwner, mintLaunchGrant)
import Lockstep.Support.Project
  ( addDependency
  , createProject
  , describeSetup
  , eligible
  , loadView
  , move
  , projectPath
  , readyOrder
  , revisionOf
  , setupForm
  , unitNamed
  , unitsByColumn
  , utf8
  , waitForSetup
  )
import Lockstep.Support.Service
  ( Reply (..)
  , Service (..)
  , adminExecute
  , adminPool
  , applyFolders
  , desiredFolders
  , dockerRuns
  , get
  , git
  , header
  , loadStatements
  , openSession
  , post
  , refuseSharing
  , requireAdmin
  , send
  , sqlStatements
  , withFreshDatabase
  , withService
  , withServicePrepared
  )
import Lockstep.WorkQueue (Queue (..))

tests :: TestTree
tests =
  testGroup
    "R1 service (real PostgreSQL, Git and HTTP)"
    [ testCase "every request is guarded: host, origin and session" guardedRequests
    , testCase "a grant opens one session once, expires, and sessions survive a restart" sessions
    , testCase "a new project gets a repository with one initial commit and no work" newProject
    , testCase "adopting a repository keeps its files, uncommitted changes and branch" adoptedProject
    , testCase "a folder Docker refuses is reported and can be tried again" refusedFolder
    , testCase "guided setup, switching to direct, editing and restarting keep what was entered" guidedJourney
    , testCase "the Work Queue keeps one order and refuses invalid changes" workQueue
    , testCase "settings refuse unsafe folders and keep the owner's choices" settings
    , testCase "the previous Lockstep's database is refused and left untouched" legacyDatabase
    , testCase "a migration that would drop or retype stored data is refused" destructiveMigration
    , testCase "an R3 database is upgraded keeping its runs, their usage and the Work Queue" r3Upgrade
    , testCase "Phase B review: migrate 42 fixture units with only the three nullable additions" providerUpgrade
    , testCase "an R4 database is upgraded keeping its conversation, plan, Inbox, runs and usage, with R5's additions at their defaults" r4Upgrade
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
    let
      mint = do
        token <- O.runOrville (servicePool service) (findOwner >>= traverse mintLaunchGrant)
        maybe (assertFailure "the service has no owner") (pure . T.unpack) token
      redeem token = post service Nothing "/session" [("token", token)]
      sql statement = O.runOrville (servicePool service) (O.executeVoid O.OtherQuery (RawSql.fromString statement))
    -- A real grant opens a session; the same grant replayed does not.
    token <- mint
    first <- redeem token
    replyStatus first @?= 204
    replayed <- redeem token
    replyStatus replayed @?= 403
    let
      cookie = TE.encodeUtf8 (T.takeWhile (/= ';') (fromMaybe T.empty (header "Set-Cookie" first)))
    home <- get service (Just cookie) "/"
    replyStatus home @?= 200
    assertBool "the owner's home page" (T.pack "Your projects" `T.isInfixOf` replyBody home)
    -- An expired grant opens nothing.
    late <- mint
    sql "UPDATE launch_grant SET expires_at = now() - interval '1 minute' WHERE consumed_at IS NULL"
    expiredGrant <- redeem late
    replyStatus expiredGrant @?= 403
    -- The session survives the service being stopped and started again.
    serviceRestart service
    afterRestart <- get service (Just cookie) "/"
    replyStatus afterRestart @?= 200
    -- An expired session is no session.
    short <- openSession service
    sql "UPDATE session SET expires_at = now() - interval '1 minute' WHERE revoked_at IS NULL AND expires_at > now() AND id = (SELECT id FROM session ORDER BY inserted_at DESC LIMIT 1)"
    expiredSession <- get service (Just short) "/"
    replyStatus expiredSession @?= 303
    -- Signing out everywhere ends every session.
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
    folders <- desiredFolders service
    let
      path = serviceHome service <> "/Projects/queue-demo"
    folders @?= [(T.pack "rw", T.pack "create", T.pack path)]
    _ <- applyFolders service
    ready <- waitForSetup service project
    case ready of
      Repository.SetupReady -> pure ()
      _ -> assertFailure "the repository was not set up"
    runs <- dockerRuns service
    assertBool "the service was started with that folder, read-write, bound to where it is" (L.any (T.isInfixOf (T.pack ("--mount type=bind,source=" <> path <> ",target=" <> path <> " "))) runs)
    commits <- git path ["rev-list", "--count", "HEAD"]
    branch <- git path ["branch", "--show-current"]
    status <- git path ["status", "--porcelain"]
    (commits, branch, status) @?= (T.pack "1", T.pack "main", T.empty)
    overview <- get service (Just cookie) (projectPath project)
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
    folders <- desiredFolders service
    -- R1 only inspects an adopted repository, so it is shared read-only.
    folders @?= [(T.pack "ro", T.pack "adopt", T.pack path)]
    _ <- applyFolders service
    ready <- waitForSetup service project
    case ready of
      Repository.SetupReady -> pure ()
      Repository.SetupFailed reason -> assertFailure ("adoption failed: " <> T.unpack reason)
      other -> assertFailure (describe other)
    headAfter <- git path ["rev-parse", "HEAD"]
    statusAfter <- git path ["status", "--porcelain"]
    branch <- git path ["branch", "--show-current"]
    content <- BS.readFile (path <> "/a.txt")
    (headAfter, statusAfter, branch, content) @?= (headBefore, statusBefore, T.pack "work", utf8 "changed\n")
    -- The same folder, or one inside it, cannot belong to a second project.
    again <- post service (Just cookie) "/projects/setup" (setupForm [("name", "Twice"), ("kind", "existing"), ("repository", "local"), ("location", path)])
    nested <- post service (Just cookie) "/projects/setup" (setupForm [("name", "Nested"), ("kind", "existing"), ("repository", "local"), ("location", path <> "/sub")])
    -- Letter case does not make it another folder.
    cased <- post service (Just cookie) "/projects/setup" (setupForm [("name", "Cased"), ("kind", "existing"), ("repository", "local"), ("location", T.unpack (T.toUpper (T.pack path)))])
    (replyStatus again, replyStatus nested, replyStatus cased) @?= (409, 409, 409)

refusedFolder :: Assertion
refusedFolder =
  withService $ \service -> do
    cookie <- openSession service
    refuseSharing service "Projects/refused"
    project <- createProject service cookie [("name", "Refused"), ("kind", "new"), ("repository", "create")]
    _ <- applyFolders service
    failed <- waitForSetup service project
    case failed of
      Repository.SetupFailed reason -> assertBool (T.unpack reason) (T.pack "Docker could not share this folder" `T.isPrefixOf` reason)
      _ -> assertFailure "the refusal was not recorded"
    page <- get service (Just cookie) (projectPath project)
    assertBool "the reason is shown" (T.pack "Docker could not share this folder" `T.isInfixOf` replyBody page)
    assertBool "recovery is offered" (T.pack "Try again" `T.isInfixOf` replyBody page)
    -- The folder is now shared in Docker Desktop; trying again is a new request for the same folders.
    refuseSharing service ""
    retry <- post service (Just cookie) (projectPath project <> "/repository/retry") []
    replyStatus retry @?= 303
    _ <- applyFolders service
    ready <- waitForSetup service project
    case ready of
      Repository.SetupReady -> pure ()
      other -> assertFailure ("the retried setup did not complete: " <> describe other)
    exists <- doesDirectoryExist (serviceHome service <> "/Projects/refused/.git")
    exists @?= True

{- | The guided journey: steps, a problem shown on its step, switching to the
direct editor without losing anything, creation, a configuration edit that
persists, a restart, and a second project that does not affect the first.
-}
guidedJourney :: Assertion
guidedJourney =
  withService $ \service -> do
    cookie <- openSession service
    let
      guided step action extra =
        post
          service
          (Just cookie)
          "/projects/setup"
          ( [("mode", "guided"), ("step", show (step :: Int)), ("action", action)]
              <> extra
              <> [("kind", "new"), ("repository", "create"), ("sources", "direct"), ("provider", "default"), ("environment", "auto"), ("delivery", "local")]
          )
      entered = [("name", "Atlas"), ("description", "Maps for the team"), ("constraints", "Keep it small"), ("branch", "trunk")]
    start <- get service (Just cookie) "/projects/new"
    assertBool "guided setup starts at its first step" (T.pack "Project" `T.isInfixOf` replyBody start)
    -- A step with a problem is shown again with it.
    unnamed <- guided 0 "next" [("name", "")]
    replyStatus unnamed @?= 422
    step1 <- guided 0 "next" entered
    replyStatus step1 @?= 200
    assertBool "the second step" (T.pack "Where the work will live" `T.isInfixOf` replyBody step1)
    -- Switching to the direct editor keeps everything entered.
    switched <- guided 1 "switch" entered
    replyStatus switched @?= 200
    for_ ["Atlas", "Maps for the team", "Keep it small", "trunk"] $ \value ->
      assertBool ("kept: " <> value) (T.pack value `T.isInfixOf` replyBody switched)
    created <- post service (Just cookie) "/projects/setup" (setupForm entered)
    replyStatus created @?= 303
    atlas <- maybe (assertFailure "no project address") pure (header "Location" created)
    _ <- applyFolders service
    -- The configuration editor saves changes that a reload and a restart keep.
    edited <-
      post
        service
        (Just cookie)
        (T.unpack atlas <> "/configuration")
        (setupForm [("name", "Atlas"), ("branch", "trunk"), ("location", serviceHome service <> "/Projects/atlas"), ("description", "Maps for everyone"), ("constraints", "No new services")])
    replyStatus edited @?= 303
    serviceRestart service
    settingsPage <- get service (Just cookie) (T.unpack atlas <> "/settings")
    replyStatus settingsPage @?= 200
    assertBool "the edited description" (T.pack "Maps for everyone" `T.isInfixOf` replyBody settingsPage)
    assertBool "the base branch" (T.pack "trunk" `T.isInfixOf` replyBody settingsPage)
    editor <- get service (Just cookie) (T.unpack atlas <> "/configuration")
    assertBool "the edited constraint" (T.pack "No new services" `T.isInfixOf` replyBody editor)
    -- A second project works on its own.
    other <- createProject service cookie [("name", "Beacon"), ("kind", "new"), ("repository", "create")]
    _ <- post service (Just cookie) (projectPath other <> "/work") [("title", "Light"), ("column", "ready")]
    atlasBoard <- get service (Just cookie) (T.unpack atlas <> "/queue")
    assertBool "Atlas has none of Beacon's work" (not (T.pack "Light" `T.isInfixOf` replyBody atlasBoard))
    homePage <- get service (Just cookie) "/"
    for_ ["Atlas", "Beacon"] $ \name -> assertBool name (T.pack name `T.isInfixOf` replyBody homePage)

workQueue :: Assertion
workQueue =
  withService $ \service -> do
    cookie <- openSession service
    project <- createProject service cookie [("name", "Board"), ("kind", "new"), ("repository", "create")]
    let
      addWork title column = do
        reply <- post service (Just cookie) (projectPath project <> "/work") [("title", title), ("column", column)]
        replyStatus reply @?= 303
    addWork "Alpha" "backlog"
    addWork "Bravo" "ready"
    addWork "Charlie" "ready"
    empty <- post service (Just cookie) (projectPath project <> "/work") [("title", "  "), ("column", "ready")]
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
    circular <- addDependency service cookie alpha charlie
    replyStatus circular @?= 409
    assertBool "the cycle is explained" (T.pack "cycle" `T.isInfixOf` replyBody circular)
    -- Removing the dependency makes Charlie eligible again.
    view <- loadView service project
    dependency <- case queueDependencies (viewQueue view) of
      [d] -> pure (DB.entityKey d)
      _ -> assertFailure "expected one dependency"
    charlieRevision <- revisionOf service charlie
    removed <- post service (Just cookie) ("/work/" <> T.unpack (identityText charlie) <> "/dependencies/" <> T.unpack (identityText dependency) <> "/remove") [("revision", charlieRevision)]
    replyStatus removed @?= 303
    eligible service project >>= (@?= Just charlie)
    -- Horizontal drags only between Backlog and Ready.
    done <- move service cookie bravo "done" 0
    replyStatus done @?= 409
    progress <- move service cookie bravo "in-progress" 0
    replyStatus progress @?= 409
    toBacklog <- move service cookie bravo "backlog" 0
    replyStatus toBacklog @?= 303
    readyOrder service project >>= (@?= [charlie])
    -- An edit based on an old revision is refused.
    stale <- post service (Just cookie) ("/work/" <> T.unpack (identityText alpha) <> "/move") [("revision", "999"), ("queue_revision", "0"), ("column", "ready"), ("position", "0")]
    replyStatus stale @?= 409
    -- A prerequisite from another project is refused.
    other <- createProject service cookie [("name", "Other"), ("kind", "new"), ("repository", "create")]
    _ <- post service (Just cookie) (projectPath other <> "/work") [("title", "Delta"), ("column", "backlog")]
    delta <- unitNamed service other "Delta"
    crossing <- addDependency service cookie alpha delta
    replyStatus crossing @?= 409
    -- The board shows all six columns, and only the units of its project.
    board <- get service (Just cookie) (projectPath project <> "/queue")
    replyStatus board @?= 200
    for_ ["Backlog", "Ready", "In progress", "Needs attention", "In review", "Done"] $ \column ->
      assertBool column (T.pack column `T.isInfixOf` replyBody board)
    assertBool "no other project's unit" (not (T.pack "Delta" `T.isInfixOf` replyBody board))
    -- The order is kept across a restart.
    before <- unitsByColumn service project
    serviceRestart service
    unitsByColumn service project >>= (@?= before)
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
    system <- post service (Just cookie) "/settings/general" [("projects_directory", "/etc/projects"), ("setup_preference", "ask")]
    replyStatus system @?= 422
    saved <- post service (Just cookie) "/settings/general" [("projects_directory", "/Volumes/Work/projects"), ("setup_preference", "direct")]
    replyStatus saved @?= 303
    -- Saving the profile does not write back the general settings it did not change.
    people <- post service (Just cookie) "/settings/people" [("workspace_name", "Studio"), ("display_name", "Sam")]
    replyStatus people @?= 303
    page <- get service (Just cookie) "/settings/general"
    assertBool "the directory is kept" (T.pack "/Volumes/Work/projects" `T.isInfixOf` replyBody page)
    newPage <- get service (Just cookie) "/projects/new"
    assertBool "direct setup is the remembered preference" (T.pack "Create project" `T.isInfixOf` replyBody newPage)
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
    tableNames pool >>= (@?= [T.pack "lockstep_schema_migrations"])

{- | Lockstep's schema asks for no drop; a schema that did is refused before
the database is read; and a stored column whose type the definitions would
change is refused, with the column and its value left as they were.
-}
destructiveMigration :: Assertion
destructiveMigration = do
  schemaDrops lockstepSchema @?= []
  admin <- requireAdmin
  withFreshDatabase admin $ \database -> do
    pool <- adminPool admin database
    first <- O.runOrville pool migrate
    assertBool "a new database is migrated" (first == Right ())
    let
      dropping = fmap (\item -> case item of AM.SchemaTable table -> AM.SchemaTable (O.dropColumns ["title"] table); other -> other) lockstepSchema
    dropRefusal <- O.runOrville pool (migrateSchema dropping)
    case dropRefusal of
      Left (DropRequested _) -> pure ()
      _ -> assertFailure "a schema asking to drop a column was not refused"
    adminExecute admin database "ALTER TABLE human ALTER COLUMN display_name TYPE text"
    adminExecute admin database "INSERT INTO human (id, display_name) VALUES (gen_random_uuid(), 'Kept')"
    retype <- O.runOrville pool migrate
    case retype of
      Left (DestructivePlan steps) -> assertBool "the step names the column" (L.any (T.isInfixOf (T.pack "display_name")) steps)
      _ -> assertFailure "a migration changing a column's type was not refused"
    kept <-
      O.runOrville pool $
        O.executeAndDecode
          O.SelectQuery
          (RawSql.fromString "SELECT data_type::text AS kind FROM information_schema.columns WHERE table_name = 'human' AND column_name = 'display_name'")
          (O.annotateSqlMarshallerEmptyAnnotation (O.marshallField id (O.unboundedTextField "kind")))
    kept @?= [T.pack "text"]

-- Run the production migrator on the 42-unit data. The exporter fixture's
-- minimal post-R4 table stubs are replaced here by real Orville relations.
providerUpgrade :: Assertion
providerUpgrade = do
  admin <- requireAdmin
  withFreshDatabase admin $ \database -> do
    pool <- adminPool admin database
    original <- dumpStatements "test/fixtures/r4-database.sql"
    fixture <- TE.decodeUtf8 <$> BS.readFile "test/fixtures/queue-evidence.sql"
    loadStatements pool (original <> sqlStatements (T.unpack (fst (T.breakOn (T.pack "-- Supply the post-R4") fixture))))
    upgraded <- O.runOrville pool migrate
    assertBool "real tables on the R4 data" (upgraded == Right ())
    -- Reconstruct the pre-B schema on this throwaway database only.
    adminExecute admin database "ALTER TABLE engineer DROP COLUMN defaults"
    adminExecute admin database "ALTER TABLE provider_account DROP COLUMN incident"
    adminExecute admin database "ALTER TABLE message DROP COLUMN thread_ordinal"
    -- Clone only synthetic fixture rows. The human request cites the old
    -- reply, and its cancelled answer and retry share the new timestamp.
    adminExecute admin database "INSERT INTO message SELECT gen_random_uuid(), inserted_at + interval '1 minute', updated_at, project_id, thread_kind, unit_id, thread_run_id, author_kind, author_human_id, asked, 'Convert original', (SELECT id FROM message WHERE author_kind='engineer' AND reply_to_id IS NOT NULL), state, detail, basis, proposals, 'convert', false, finished_at, plan_id FROM message WHERE submission='plan-1'"
    adminExecute admin database "INSERT INTO message SELECT gen_random_uuid(), inserted_at + interval '1 minute', updated_at, project_id, thread_kind, unit_id, thread_run_id, author_kind, author_human_id, asked, outcome, (SELECT id FROM message WHERE submission='convert'), outcome, detail, basis, proposals, NULL, false, finished_at, plan_id FROM message CROSS JOIN (VALUES ('cancelled'),('answered')) AS retry(outcome) WHERE author_kind='engineer' AND reply_to_id IS NOT NULL"
    rowsOf pool "SELECT count(*)::text AS row FROM message WHERE body IN ('Convert original','cancelled','answered')" >>= (@?= [T.pack "3"])
    tables <- tableNames pool
    let
      snapshot = for tables $ \table ->
        rowsOf pool ("SELECT to_jsonb(t)::text AS row FROM " <> T.unpack table <> " t ORDER BY 1")
    rowsOf pool "SELECT count(*)::text AS row FROM work_unit" >>= (@?= [T.pack "42"])
    before <- snapshot
    applied <- O.runOrville pool migrate
    assertBool "upgrade succeeds" (applied == Right ())
    tableNames pool >>= (@?= tables)
    for_ (L.zip tables before) $ \(table, old) -> do
      let
        column = L.lookup (T.unpack table) [("engineer", "defaults"), ("provider_account", "incident"), ("message", "thread_ordinal")]
        relation = T.unpack table
        omit = maybe "" (\field -> " - '" <> field <> "'") column
      for_ column $ \field ->
        rowsOf pool ("SELECT count(*)::text AS row FROM " <> relation <> " WHERE " <> field <> " IS NOT NULL") >>= (@?= [T.pack "0"])
      after <- rowsOf pool ("SELECT (to_jsonb(t)" <> omit <> ")::text AS row FROM " <> relation <> " t ORDER BY 1")
      assertBool ("all prior values preserved in " <> relation) (old == after)

{- | A database R3 left (test/fixtures/r3-database.sql: R3's own test of two
Work Units engineered in turn, dumped with @pg_dump --inserts@) is migrated
when this release's service starts on it. Its runs, their bindings and
outcomes, every model call's usage, the accounts' allowances and the Work
Queue are as they were; what R4 adds is empty; and the project's page shows
its work.
-}
r3Upgrade :: Assertion
r3Upgrade = do
  statements <- dumpStatements "test/fixtures/r3-database.sql"
  before <- newIORef []
  withServicePrepared (\pool -> loadStatements pool statements >> (writeIORef before =<< kept pool)) $ \service -> do
    was <- readIORef before
    now <- kept (servicePool service)
    assertBool "the fixture holds R3's work" (L.length (L.concat was) >= 2 + 6 + 2)
    L.zip [T.pack "runs", T.pack "calls", T.pack "accounts", T.pack "units", T.pack "dependencies", T.pack "projects"] now
      @?= L.zip [T.pack "runs", T.pack "calls", T.pack "accounts", T.pack "units", T.pack "dependencies", T.pack "projects"] was
    rowsOf (servicePool service) "SELECT concat_ws(' ', title, queue_column, position) AS row FROM work_unit ORDER BY title"
      >>= (@?= [T.pack "Farewell in-review 0", T.pack "Greeting done 0"])
    rowsOf (servicePool service) "SELECT concat_ws(' ', count(*), sum(input_tokens), sum(output_tokens)) AS row FROM invocation WHERE state = 'settled'"
      >>= (@?= [T.pack "6 6000 1200"])
    rowsOf (servicePool service) "SELECT count(*)::text AS row FROM work_unit WHERE amended_by_plan_id IS NOT NULL"
      >>= (@?= [T.pack "0"])
    rowsOf (servicePool service) "SELECT count(*)::text AS row FROM invocation WHERE message_id IS NOT NULL"
      >>= (@?= [T.pack "0"])
    projects <- rowsOf (servicePool service) "SELECT id::text AS row FROM project"
    cookie <- openSession service
    for_ projects $ \project -> do
      page <- get service (Just cookie) ("/projects/" <> T.unpack project)
      replyStatus page @?= 200
      let
        body = replyBody page
      assertBool "the project's page shows its work" (T.pack "Greeting" `T.isInfixOf` body && T.pack "Farewell" `T.isInfixOf` body)
 where
  kept pool =
    traverse
      (rowsOf pool)
      [ "SELECT concat_ws(' ', id, stage, tokens, basis, accepted, binding, roles, finished_at) AS row FROM engineering_run ORDER BY id"
      , "SELECT concat_ws(' ', id, engineering_run_id, role, state, outcome, input_tokens, output_tokens, cache_write_tokens, cache_read_tokens, reserved_tokens, account_id, usage_report) AS row FROM invocation ORDER BY id"
      , "SELECT concat_ws(' ', id, allowance, allowance_since, strikes) AS row FROM provider_account ORDER BY id"
      , "SELECT concat_ws(' ', id, title, queue_column, position, revision, source_kind) AS row FROM work_unit ORDER BY id"
      , "SELECT concat_ws(' ', id, unit_id, prerequisite_id, kind) AS row FROM work_unit_dependency ORDER BY id"
      , "SELECT concat_ws(' ', id, name, queue_revision) AS row FROM project ORDER BY id"
      ]

{- | A database R4 left (test/fixtures/r4-database.sql: R4's own test of
Approve & start, run on the accepted R4 tree with its database kept, dumped
with @pg_dump --inserts@) is migrated when this release's service starts on
it. Its conversation, requirements and plan, Inbox, runs, every model call's
usage, the account and the Work Queue are as they were. What R5 adds starts
empty or at its default: the one account is a Claude Code subscription
account, earlier model calls carry no cost or spending bound, routine
progress goes to the person's briefing, and nothing was recorded for the
Bard. The pages R5 changed open on it.
-}
r4Upgrade :: Assertion
r4Upgrade = do
  statements <- dumpStatements "test/fixtures/r4-database.sql"
  before <- newIORef []
  withServicePrepared (\pool -> loadStatements pool statements >> (writeIORef before =<< kept pool)) $ \service -> do
    was <- readIORef before
    now <- kept (servicePool service)
    assertBool "the fixture holds R4's work" (L.length (L.concat was) >= 1 + 4 + 1 + 2 + 2 + 2 + 1 + 1)
    L.zip labels now @?= L.zip labels was
    rowsOf (servicePool service) "SELECT concat_ws(' ', title, queue_column) AS row FROM work_unit ORDER BY title"
      >>= (@?= [T.pack "Add numbers ready", T.pack "Parse input in-review"])
    rowsOf (servicePool service) "SELECT concat_ws(' ', provider, auth, disconnected_at IS NULL, spend_limit_micros IS NULL) AS row FROM provider_account"
      >>= (@?= [T.pack "claude-code subscription t t"])
    rowsOf (servicePool service) "SELECT concat_ws(' ', count(*), count(budget_micros), count(cost_micros)) AS row FROM invocation"
      >>= (@?= [T.pack "4 0 0"])
    rowsOf (servicePool service) "SELECT progress_notices::text AS row FROM human"
      >>= (@?= [T.pack "briefing"])
    rowsOf (servicePool service) "SELECT concat_ws(' ', (SELECT count(*) FROM project_event), (SELECT count(*) FROM briefing), (SELECT count(*) FROM checkpoint)) AS row"
      >>= (@?= [T.pack "0 0 0"])
    projects <- rowsOf (servicePool service) "SELECT id::text AS row FROM project"
    cookie <- openSession service
    for_ projects $ \project -> do
      page <- get service (Just cookie) ("/projects/" <> T.unpack project)
      replyStatus page @?= 200
      assertBool "the project's page shows its work" (T.pack "Parse input" `T.isInfixOf` replyBody page && T.pack "Add numbers" `T.isInfixOf` replyBody page)
      catchUp <- get service (Just cookie) ("/projects/" <> T.unpack project <> "/bard")
      replyStatus catchUp @?= 200
    for_ ["/", "/engineers", "/inbox/all/all", "/settings/providers", "/settings/models", "/settings/notifications"] $ \path -> do
      page <- get service (Just cookie) path
      (path, replyStatus page) @?= (path, 200)
 where
  labels = fmap T.pack ["runs", "calls", "accounts", "units", "dependencies", "projects", "messages", "notices", "plans", "requirements"]
  kept pool =
    traverse
      (rowsOf pool)
      [ "SELECT concat_ws(' ', id, stage, tokens, basis, accepted, binding, finished_at) AS row FROM engineering_run ORDER BY id"
      , "SELECT concat_ws(' ', id, engineering_run_id, role, state, outcome, input_tokens, output_tokens, reserved_tokens, account_id, usage_report) AS row FROM invocation ORDER BY id"
      , "SELECT concat_ws(' ', id, name, allowance, allowance_since, strikes) AS row FROM provider_account ORDER BY id"
      , "SELECT concat_ws(' ', id, title, queue_column, position, revision, source_kind) AS row FROM work_unit ORDER BY id"
      , "SELECT concat_ws(' ', id, unit_id, prerequisite_id, kind) AS row FROM work_unit_dependency ORDER BY id"
      , "SELECT concat_ws(' ', id, name, queue_revision) AS row FROM project ORDER BY id"
      , "SELECT concat_ws(' ', id, body) AS row FROM message ORDER BY id"
      , "SELECT concat_ws(' ', id, kind, title, resolution) AS row FROM notice ORDER BY id"
      , "SELECT concat_ws(' ', id, number, state, document) AS row FROM plan_revision ORDER BY id"
      , "SELECT concat_ws(' ', id, number, state, body) AS row FROM requirements_revision ORDER BY id"
      ]

{- | A dump's SQL statements, without psql's own commands (\restrict) or the
dump's session settings (some for newer servers), which are not data.
-}
dumpStatements :: String -> IO [String]
dumpStatements path = do
  script <- TE.decodeUtf8 <$> BS.readFile path
  let
    sql = L.unlines (L.filter (not . ("\\" `L.isPrefixOf`)) (L.lines (T.unpack script)))
    sessionSetting statement =
      L.any (`L.isPrefixOf` L.dropWhile (`L.elem` (" \t\r\n" :: String)) statement) ["SET ", "SELECT pg_catalog.set_config"]
  pure (L.filter (not . sessionSetting) (sqlStatements sql))

-- | One text column, named @row@, of a query's rows.
rowsOf :: O.ConnectionPool -> String -> IO [T.Text]
rowsOf pool query =
  O.runOrville pool $
    O.executeAndDecode
      O.SelectQuery
      (RawSql.fromString query)
      (O.annotateSqlMarshallerEmptyAnnotation (O.marshallField id (O.unboundedTextField "row")))

tableNames :: O.ConnectionPool -> IO [T.Text]
tableNames pool =
  O.runOrville pool $
    O.executeAndDecode
      O.SelectQuery
      (RawSql.fromString "SELECT tablename::text AS name FROM pg_catalog.pg_tables WHERE schemaname = 'public' ORDER BY tablename")
      (O.annotateSqlMarshallerEmptyAnnotation (O.marshallField id (O.unboundedTextField "name")))

describe :: Repository.SetupState -> String
describe =
  describeSetup
