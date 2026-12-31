{- | The served application against a real, disposable PostgreSQL database.

scripts/check starts a PostgreSQL container and passes its superuser settings
in LOCKSTEP_TEST_PG_*; missing settings fail the test, never a silent skip.
Each service gets a fresh database, its own state and home directories and a
free port.

The service's folder requests are answered by the real launcher
(@./lockstep folders@, 'applyFolders'), with the service's state directory and
home. Only Docker is stood in for: a @docker@ script on the launcher's search
path records every command, answers that the service is running, and refuses
a @docker run@ that would share a folder named in 'refuseSharing', as Docker
Desktop does for a folder it does not share.
-}
module Lockstep.Support.Service
  ( AdminSettings
  , requireAdmin
  , withFreshDatabase
  , adminExecute
  , adminPool
  , Service (..)
  , withService
  , withServiceUsing
  , withServiceProcess
  , withServicePrepared
  , loadStatements
  , sqlStatements
  , syncDirectory
  , stubDirectory
  , inertMachinery
  , Reply (..)
  , header
  , get
  , post
  , send
  , openSession
  , desiredFolders
  , launcherProcess
  , runLauncher
  , runLauncherWith
  , stubVolume
  , applyFolders
  , measureHost
  , refuseSharing
  , slowDocker
  , dockerCalls
  , dockerRuns
  , appRunning
  , appStops
  , watcherRuns
  , eventually
  , git
  ) where

import Control.Concurrent (threadDelay)
import Control.Exception (bracket)
import Control.Monad (unless)
import Data.Bifunctor (bimap)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.CaseInsensitive qualified as CI
import Data.List qualified as L
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Time.Clock.POSIX (getPOSIXTime)
import Flipstone.Prelude
import Network.HTTP.Client qualified as HC
import Network.HTTP.Types qualified as HTTP
import Network.Socket qualified as Socket
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql
import System.Directory (createDirectoryIfMissing, doesFileExist, findExecutable, makeAbsolute, removeFile, renameFile)
import System.Environment (getEnvironment, lookupEnv)
import System.Exit (ExitCode (..))
import System.IO (FilePath, IOMode (AppendMode), openFile)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (setFileMode)
import System.Posix.Signals (sigKILL, signalProcess)
import System.Process (CreateProcess (env, std_err, std_out), ProcessHandle, StdStream (UseHandle), createProcess, getPid, getProcessExitCode, proc, readCreateProcessWithExitCode, readProcessWithExitCode, waitForProcess)
import Test.Tasty.HUnit (assertFailure)
import Text.Read (readMaybe)
import Text.Show (show)
import UnliftIO qualified

import Lockstep.Config (SystemConfig (..), connectionOptions, decodeSystemConfig, renderConfigError)
import Lockstep.Effects.Vm (ArtifactFailure (..))
import Lockstep.Engine.Machinery (Ended (..), Machinery (..), RoleEnding (..), RoleResult (..))
import Lockstep.Kernel.Engineering (Reported (..), noUsage)
import Lockstep.Server (serveWith)
import Lockstep.Session (findOwner, mintLaunchGrant, sessionCookieName)

data AdminSettings
  = AdminSettings
  { adminHost :: String
  , adminPort :: Int
  , adminUser :: String
  , adminPassword :: String
  }

requireAdmin :: IO AdminSettings
requireAdmin = do
  host <- requireEnv "LOCKSTEP_TEST_PG_HOST"
  portText <- requireEnv "LOCKSTEP_TEST_PG_PORT"
  user <- requireEnv "LOCKSTEP_TEST_PG_USER"
  password <- requireEnv "LOCKSTEP_TEST_PG_PASSWORD"
  port <- maybe (assertFailure ("precondition invalid: LOCKSTEP_TEST_PG_PORT=" <> portText)) pure (readMaybe portText)
  pure (AdminSettings host port user password)

requireEnv :: String -> IO String
requireEnv name =
  lookupEnv name >>= maybe (assertFailure ("precondition missing: " <> name <> " is not set (NOT_RUN)")) pure

-- | Creates an empty database, runs the action with its name, drops it.
withFreshDatabase :: AdminSettings -> (String -> IO a) -> IO a
withFreshDatabase admin action = do
  now <- getPOSIXTime
  let
    name = "lockstep_t_" <> show (truncate (now * 1000000) :: Integer)
  bracket
    (adminExecute admin "postgres" ("CREATE DATABASE " <> name))
    (\_ -> adminExecute admin "postgres" ("DROP DATABASE IF EXISTS " <> name <> " WITH (FORCE)"))
    (\_ -> action name)

adminPool :: AdminSettings -> String -> IO O.ConnectionPool
adminPool admin database =
  O.createConnectionPool
    O.ConnectionOptions
      { O.connectionString =
          L.unwords
            [ "host=" <> adminHost admin
            , "port=" <> show (adminPort admin)
            , "user=" <> adminUser admin
            , "password=" <> adminPassword admin
            , "dbname=" <> database
            , "connect_timeout=5"
            ]
      , O.connectionNoticeReporting = O.DisableNoticeReporting
      , O.connectionPoolStripes = O.StripeCount 1
      , O.connectionPoolLingerTime = 1
      , O.connectionPoolMaxConnections = O.MaxConnectionsPerStripe 1
      }

adminExecute :: AdminSettings -> String -> String -> IO ()
adminExecute admin database sql = do
  pool <- adminPool admin database
  O.runOrville pool (O.executeVoid O.OtherQuery (RawSql.fromString sql))

data Service
  = Service
  { servicePort :: Int
  , servicePool :: O.ConnectionPool
  , serviceState :: FilePath
  , serviceHome :: FilePath
  , serviceRoot :: FilePath
  , serviceManager :: HC.Manager
  , serviceRestart :: IO ()
  -- ^ Stops the service and starts it again: same database, state, home and port.
  }

-- | The launcher's data directory (its state directory is the service's).
dataDirectory :: Service -> FilePath
dataDirectory service =
  serviceRoot service <> "/data"

stubDirectory :: Service -> FilePath
stubDirectory service =
  serviceRoot service <> "/stub"

{- | Runs the real service (migration, owner, reconciler, engine, HTTP) for
the action. Its engine has no VMs and no provider ('inertMachinery').
-}
withService :: (Service -> IO a) -> IO a
withService =
  withServiceUsing (const (pure inertMachinery))

-- | Machinery that refuses everything: tests that do not engineer never reach a VM or a provider.
inertMachinery :: Machinery
inertMachinery =
  Machinery
    { holdDevelopment = \_ _ -> pure (Left none)
    , releaseDevelopment = const (pure (Right ()))
    , acquireVerifier = \_ _ -> pure (Left none)
    , releaseVerifier = \_ _ -> pure (Right ())
    , restoreIn = \_ _ -> pure (Left none)
    , collectFrom = const (pure (Left none))
    , generatedIn = const (pure [])
    , cleanIn = \_ _ -> pure (Left none)
    , intactIn = const (pure (Left none))
    , programsAt = \_ _ -> pure (Left none)
    , checkIn = \_ _ _ -> pure (Left none)
    , fetchFrom = \_ _ _ -> pure (Left (TransferFailed none))
    , invoke = \_ _ _ -> pure (RoleResult (RoleFailed none) (ReportedFinal noUsage) [] Nothing)
    , converse = \_ _ _ -> pure (RoleResult (RoleFailed none) (ReportedFinal noUsage) [] Nothing)
    , confirmEnded = \_ _ -> pure (Ended True (ReportedFinal noUsage) Nothing)
    , reached = const (pure ())
    , wantRuntimes = const (pure ())
    , runtimeReady = const (pure (Right ()))
    }
 where
  none = T.pack "this test has no engineering machinery"

{- | 'withService' with the engine's machinery made by the given action (from
the state directory).
-}
withServiceUsing :: (FilePath -> IO Machinery) -> (Service -> IO a) -> IO a
withServiceUsing makeMachinery =
  withServiceAs (const (pure ())) (InProcess makeMachinery)

{- | 'withService' on a database first prepared, given a pool on it (with an
earlier release's database, say): the service starts on it, migrating it as
it would at an upgrade.
-}
withServicePrepared :: (O.ConnectionPool -> IO ()) -> (Service -> IO a) -> IO a
withServicePrepared prepare =
  withServiceAs prepare (InProcess (const (pure inertMachinery)))

-- | Runs these SQL statements, in order, on the pool's database.
loadStatements :: O.ConnectionPool -> [String] -> IO ()
loadStatements pool statements =
  O.runOrville pool (traverse_ (O.executeVoid O.OtherQuery . RawSql.fromString) statements)

{- | The statements of a SQL script as @pg_dump --inserts@ writes it, one by
one: split at each @;@ outside a quoted string, a quoted name and a
dollar-quoted body; comments and blank statements are left out.
-}
sqlStatements :: String -> [String]
sqlStatements script =
  L.filter (not . L.all (`L.elem` (" \t\r\n" :: String))) (go [] [] script)
 where
  -- The statement so far (reversed), the statements before it (reversed), what is left.
  go current done text =
    case text of
      [] -> L.reverse (L.reverse current : done)
      ';' : rest -> go [] (L.reverse current : done) rest
      '-' : '-' : rest -> go current done (L.dropWhile (/= '\n') rest)
      '\'' : rest -> quoted '\'' ('\'' : current) done rest
      '"' : rest -> quoted '"' ('"' : current) done rest
      '$' : '$' : rest -> dollar ('$' : '$' : current) done rest
      c : rest -> go (c : current) done rest
  -- Inside a quote; a doubled quote is the quote itself.
  quoted q current done text =
    case text of
      c : d : rest | c == q && d == q -> quoted q (d : c : current) done rest
      c : rest | c == q -> go (c : current) done rest
      c : rest -> quoted q (c : current) done rest
      [] -> go current done []
  dollar current done text =
    case text of
      '$' : '$' : rest -> go ('$' : '$' : current) done rest
      c : rest -> dollar (c : current) done rest
      [] -> go current done []

{- | 'withService' with the real service executable (@lockstep serve@, its
live machinery) as a child process: 'serviceRestart' kills it with SIGKILL,
as a crash or a power cut would, and starts it again. A test holds it at a
'Lockstep.Effects.Sync.SyncPoint' through 'syncDirectory'.
-}
withServiceProcess :: (Service -> IO a) -> IO a
withServiceProcess =
  withServiceAs (const (pure ())) AsProcess

-- | Where a test holds the service started by 'withServiceProcess' (its @LOCKSTEP_SYNC@).
syncDirectory :: Service -> FilePath
syncDirectory service =
  serviceRoot service <> "/sync"

-- | How the service runs.
data Running
  = InProcess (FilePath -> IO Machinery)
  | AsProcess

-- | The service on a fresh database, first prepared (given a pool on it) as the test needs.
withServiceAs :: (O.ConnectionPool -> IO ()) -> Running -> (Service -> IO a) -> IO a
withServiceAs prepare running action = do
  admin <- requireAdmin
  withFreshDatabase admin $ \database ->
    withSystemTempDirectory "lockstep-it" $ \root -> do
      prepare =<< adminPool admin database
      let
        state = root <> "/data/state"
        home = root <> "/home"
        stub = root <> "/stub"
      createDirectoryIfMissing True state
      createDirectoryIfMissing True home
      createDirectoryIfMissing True stub
      createDirectoryIfMissing True (root <> "/sync")
      BS.writeFile (stub <> "/docker") (TE.encodeUtf8 (T.pack dockerStub))
      setFileMode (stub <> "/docker") 0o755
      -- The service runs (in this process), as if the launcher had started its container.
      BS.writeFile (stub <> "/running") BS.empty
      port <- freePort
      let
        json =
          "{\"database\":{\"host\":\""
            <> adminHost admin
            <> "\",\"port\":"
            <> show (adminPort admin)
            <> ",\"name\":\""
            <> database
            <> "\",\"username\":\""
            <> adminUser admin
            <> "\",\"password\":\""
            <> adminPassword admin
            <> "\"},\"server\":{\"listen_port\":"
            <> show port
            <> ",\"public_port\":"
            <> show port
            <> ",\"state_directory\":\""
            <> state
            <> "\",\"host_home\":\""
            <> home
            <> "\"}}"
      config <- either (assertFailure . renderConfigError) pure (decodeSystemConfig (LBS.fromStrict (TE.encodeUtf8 (T.pack json))))
      manager <- HC.newManager HC.defaultManagerSettings
      pool <- O.createConnectionPool (connectionOptions (databaseConfig config))
      case running of
        InProcess makeMachinery -> do
          current <- UnliftIO.newIORef Nothing
          let
            stopCurrent =
              UnliftIO.readIORef current >>= traverse_ UnliftIO.cancel
            startServer = do
              server <- UnliftIO.async (serveWith makeMachinery config)
              UnliftIO.writeIORef current (Just server)
              started <- waitHealthy server service (100 :: Int)
              unless started (assertFailure "the service did not answer /health within 10 s")
            service = Service port pool state home root manager (stopCurrent >> startServer)
          (startServer >> action service) `UnliftIO.finally` stopCurrent
        AsProcess -> do
          executable <- findExecutable "lockstep" >>= maybe (assertFailure "the service executable (lockstep) is not on the test's search path") pure
          BS.writeFile (root <> "/config.json") (TE.encodeUtf8 (T.pack json))
          setFileMode (root <> "/config.json") 0o600
          inherited <- getEnvironment
          current <- UnliftIO.newIORef Nothing
          let
            killCurrent =
              UnliftIO.readIORef current >>= traverse_ (\h -> getPid h >>= traverse_ (signalProcess sigKILL) >> void (waitForProcess h))
            startProcess = do
              output <- openFile (root <> "/service.log") AppendMode
              (_, _, _, h) <-
                createProcess
                  (proc executable ["serve"])
                    { env = Just ([("LOCKSTEP_CONFIG", root <> "/config.json"), ("LOCKSTEP_SYNC", root <> "/sync")] <> inherited)
                    , std_out = UseHandle output
                    , std_err = UseHandle output
                    }
              UnliftIO.writeIORef current (Just h)
              started <- waitProcessHealthy h service (100 :: Int)
              unless started (assertFailure "the service process did not answer /health within 10 s")
            service = Service port pool state home root manager (killCurrent >> startProcess)
          (startProcess >> action service) `UnliftIO.finally` killCurrent

-- | Waits for /health from the service process; one that exited fails at once, with its log.
waitProcessHealthy :: ProcessHandle -> Service -> Int -> IO Bool
waitProcessHealthy process service remaining = do
  exited <- getProcessExitCode process
  case exited of
    Just code -> do
      logged <- BS.readFile (serviceRoot service <> "/service.log")
      assertFailure ("the service process exited (" <> show code <> "): " <> T.unpack (TE.decodeUtf8With lenientDecode logged))
    Nothing -> do
      reply <- UnliftIO.tryAny (get service Nothing "/health")
      case reply of
        Right r | replyStatus r == 200 -> pure True
        _ | remaining <= 0 -> pure False
        _ -> threadDelay 100000 >> waitProcessHealthy process service (remaining - 1)

-- | Waits for /health; a service that stopped fails at once with its reason.
waitHealthy :: UnliftIO.Async (Either T.Text ()) -> Service -> Int -> IO Bool
waitHealthy server service remaining = do
  stopped <- UnliftIO.poll server
  case stopped of
    Just (Left err) -> assertFailure ("the service stopped: " <> show err)
    Just (Right (Left reason)) -> assertFailure ("the service refused to start: " <> T.unpack reason)
    Just (Right (Right ())) -> assertFailure "the service stopped"
    Nothing -> do
      reply <- UnliftIO.tryAny (get service Nothing "/health")
      case reply of
        Right r | replyStatus r == 200 -> pure True
        _ | remaining <= 0 -> pure False
        _ -> threadDelay 100000 >> waitHealthy server service (remaining - 1)

freePort :: IO Int
freePort =
  bracket (Socket.socket Socket.AF_INET Socket.Stream Socket.defaultProtocol) Socket.close $ \sock -> do
    Socket.bind sock (Socket.SockAddrInet 0 (Socket.tupleToHostAddress (127, 0, 0, 1)))
    fromIntegral <$> Socket.socketPort sock

data Reply
  = Reply
  { replyStatus :: Int
  , replyHeaders :: [HTTP.Header]
  , replyBody :: T.Text
  }

header :: String -> Reply -> Maybe T.Text
header name reply =
  TE.decodeUtf8With lenientDecode <$> L.lookup (CI.mk (TE.encodeUtf8 (T.pack name))) (replyHeaders reply)

-- | Any request, exactly as given (no redirects followed).
send :: Service -> BS.ByteString -> String -> [HTTP.Header] -> BS.ByteString -> IO Reply
send service method path headers body = do
  base <- HC.parseRequest ("http://127.0.0.1:" <> show (servicePort service) <> path)
  response <-
    HC.httpLbs
      base
        { HC.method = method
        , HC.requestHeaders = headers
        , HC.requestBody = HC.RequestBodyBS body
        , HC.redirectCount = 0
        }
      (serviceManager service)
  pure
    Reply
      { replyStatus = HTTP.statusCode (HC.responseStatus response)
      , replyHeaders = HC.responseHeaders response
      , replyBody = TE.decodeUtf8With lenientDecode (LBS.toStrict (HC.responseBody response))
      }

cookieHeader :: Maybe BS.ByteString -> [HTTP.Header]
cookieHeader =
  maybe [] (\c -> [(HTTP.hCookie, c)])

get :: Service -> Maybe BS.ByteString -> String -> IO Reply
get service cookie path =
  send service HTTP.methodGet path (cookieHeader cookie) BS.empty

-- | A form submitted from the application's own pages.
post :: Service -> Maybe BS.ByteString -> String -> [(String, String)] -> IO Reply
post service cookie path form =
  send
    service
    HTTP.methodPost
    path
    ( [ (CI.mk (TE.encodeUtf8 (T.pack "Origin")), TE.encodeUtf8 (T.pack ("http://127.0.0.1:" <> show (servicePort service))))
      , (HTTP.hContentType, TE.encodeUtf8 (T.pack "application/x-www-form-urlencoded"))
      ]
        <> cookieHeader cookie
    )
    (HTTP.renderSimpleQuery False (fmap (bimap utf8 utf8) form))
 where
  utf8 = TE.encodeUtf8 . T.pack

-- | Signs in as the launcher does: a one-time grant, redeemed for a session cookie.
openSession :: Service -> IO BS.ByteString
openSession service = do
  token <- O.runOrville (servicePool service) (findOwner >>= traverse mintLaunchGrant)
  t <- maybe (assertFailure "the service has no owner") pure token
  reply <- post service Nothing "/session" [("token", T.unpack t)]
  case (replyStatus reply, header "Set-Cookie" reply) of
    (204, Just setCookie) -> do
      let
        pair = T.takeWhile (/= ';') setCookie
      if TE.encodeUtf8 (T.takeWhile (/= '=') pair) == sessionCookieName
        then pure (TE.encodeUtf8 pair)
        else assertFailure ("unexpected cookie: " <> T.unpack setCookie)
    (status, _) -> assertFailure ("opening a session answered " <> show status)

-- | The service's current folder requests: (access, intent, path).
desiredFolders :: Service -> IO [(T.Text, T.Text, T.Text)]
desiredFolders service = do
  contents <- BS.readFile (serviceState service <> "/mounts.desired")
  pure
    [ (access, intent, path)
    | line <- L.drop 1 (T.lines (TE.decodeUtf8With lenientDecode contents))
    , [access, intent, _grant, path] <- [T.splitOn (T.pack "\t") line]
    ]

-- | The process running the real launcher with the arguments, Docker stood in for.
launcherProcess :: Service -> [String] -> IO CreateProcess
launcherProcess service =
  launcherProcessWith service []

-- | 'launcherProcess' with more of the launcher's environment (such as another @LOCKSTEP_INSTANCE@).
launcherProcessWith :: Service -> [(String, String)] -> [String] -> IO CreateProcess
launcherProcessWith service extra arguments = do
  launcher <- makeAbsolute "lockstep"
  inherited <- getEnvironment
  let
    path = fromMaybe "/usr/local/bin:/usr/bin:/bin" (L.lookup "PATH" inherited)
    stub = stubDirectory service
    base =
      [ ("PATH", stub <> ":" <> path)
      , ("HOME", serviceHome service)
      , ("LOCKSTEP_DATA", dataDirectory service)
      , ("LOCKSTEP_PORT", show (servicePort service))
      , ("LOCKSTEP_STUB", stub)
      , ("LOCKSTEP_SYNC", syncDirectory service)
      ]
    -- What is given instead replaces the default, never doubles it.
    environment = L.filter ((`L.notElem` fmap fst extra) . fst) base <> extra
  pure ((proc "bash" (launcher : arguments)) {env = Just environment})

-- | Runs the launcher to the end: its exit code and what it printed.
runLauncher :: Service -> [String] -> IO (ExitCode, T.Text)
runLauncher service =
  runLauncherWith service []

-- | 'runLauncher' with more of the launcher's environment.
runLauncherWith :: Service -> [(String, String)] -> [String] -> IO (ExitCode, T.Text)
runLauncherWith service extra arguments = do
  process <- launcherProcessWith service extra arguments
  (code, out, err) <- readCreateProcessWithExitCode process ""
  pure (code, T.pack (out <> err))

{- | Runs the real launcher's @folders@ command once (it decides the current
request, if it has not been decided) and returns what it printed.
-}
applyFolders :: Service -> IO T.Text
applyFolders service = do
  (code, out) <- runLauncher service ["folders"]
  case code of
    ExitSuccess -> pure out
    ExitFailure n -> assertFailure ("./lockstep folders failed (" <> show n <> "): " <> T.unpack out)

{- | Writes the launcher's measurement of this computer now (@vms.usage@), as
its watcher does every second: a host of 64 CPUs, 128 GiB and 1000 GiB free.
Like the watcher, it writes a new file and renames it into place: a page
reading the measurement in this same process never meets it half written, or
open for writing (GHC refuses that read as a locked file).
-}
measureHost :: Service -> IO ()
measureHost service = do
  let
    path = serviceState service <> "/vms.usage"
  BS.writeFile (path <> ".new") (TE.encodeUtf8 (T.pack "host\t64\t131072\t1000\n"))
  renameFile (path <> ".new") path

{- | From now on, Docker refuses to share any folder whose path contains the
text (nothing, to share every folder again).
-}
refuseSharing :: Service -> String -> IO ()
refuseSharing service text =
  BS.writeFile (stubDirectory service <> "/refuse") (TE.encodeUtf8 (T.pack text))

-- | From now on, every Docker command takes this many seconds (0: none).
slowDocker :: Service -> Int -> IO ()
slowDocker service seconds =
  BS.writeFile (stubDirectory service <> "/delay") (TE.encodeUtf8 (T.pack (show seconds)))

-- | Every Docker command the launcher began and ended, in order: @begin ARGS@ and @end ARGS@.
dockerCalls :: Service -> IO [T.Text]
dockerCalls service = do
  calls <- UnliftIO.tryAny (BS.readFile (stubDirectory service <> "/calls"))
  pure $ case calls of
    Left _ -> []
    Right bytes -> T.lines (TE.decodeUtf8With lenientDecode bytes)

{- | A Docker volume as the stand-in keeps it, made as if it had been made
before: its name and its labels (none: a volume made unbound, as R2 made the
main account's sign-in).
-}
stubVolume :: Service -> String -> [(String, String)] -> IO ()
stubVolume service name labels = do
  let
    directory = stubDirectory service <> "/volumes/" <> name
  createDirectoryIfMissing True directory
  traverse_ (\(label, value) -> BS.writeFile (directory <> "/" <> label) (TE.encodeUtf8 (T.pack (value <> "\n")))) labels

-- | Every @docker run@ the launcher made, in order.
dockerRuns :: Service -> IO [T.Text]
dockerRuns service =
  mapMaybe (T.stripPrefix (T.pack "begin ")) . L.filter (T.isPrefixOf (T.pack "begin run ")) <$> dockerCalls service

-- | Whether the stand-in service container is running (it is when the service starts).
appRunning :: Service -> IO Bool
appRunning service =
  doesFileExist (stubDirectory service <> "/running")

-- | The stand-in service container stops (as if Docker Desktop stopped it).
appStops :: Service -> IO ()
appStops service =
  removeFile (stubDirectory service <> "/running")

-- | Whether a folder watcher holds its lock (runs).
watcherRuns :: Service -> IO Bool
watcherRuns service = do
  (code, _, _) <- readProcessWithExitCode "flock" ["-n", serviceState service <> "/watcher.lock", "true"] ""
  pure (code /= ExitSuccess)

{- | Docker as the launcher uses it, without containers: @run@ starts the
service container (unless it would share a refused folder), @rm@ removes it,
@container inspect@ says whether it runs, @exec@ prints a grant. Every call is
logged when it begins and ends, and takes the configured delay.
-}
dockerStub :: String
dockerStub =
  L.unlines
    [ "#!/bin/sh"
    , "stub=$LOCKSTEP_STUB"
    , "printf 'begin %s\\n' \"$*\" >> \"$stub/calls\""
    , "if [ -s \"$stub/delay\" ]; then sleep \"$(cat \"$stub/delay\")\"; fi"
    , "code=0"
    , "missing="
    , "case \"$1\" in"
    , "  run)"
    , "    refused=$(cat \"$stub/refuse\" 2>/dev/null || true)"
    , "    for argument in \"$@\"; do"
    , "      case $argument in"
    , "        *type=bind*source=*)"
    , "          source=${argument#*source=}"
    , "          source=${source%%,*}"
    , "          if [ ! -e \"$source\" ]; then missing=$source; code=125; fi"
    , "          if [ -n \"$refused\" ]; then case $argument in *\"$refused\"*) code=125 ;; esac; fi"
    , "          ;;"
    , "      esac"
    , "    done"
    , "    if [ -n \"$missing\" ]; then"
    , "      # The daemon's own words (Docker 29.8.2, captured from a real refusal), for a bind source that is not there."
    , "      printf 'docker: Error response from daemon: invalid mount config for type \"bind\": bind source path does not exist: %s\\n\\nRun '\\''docker run --help'\\'' for more information\\n' \"$missing\" >&2"
    , "    elif [ \"$code\" = 0 ]; then touch \"$stub/running\"; else echo 'docker: Error response from daemon: mounts denied: the path is not shared from the host.' >&2; fi"
    , "    ;;"
    , "  rm) rm -f \"$stub/running\" ;;"
    , "  container) if [ -f \"$stub/running\" ]; then echo true; else echo false; fi ;;"
    , "  exec) echo stub-grant ;;"
    , "  volume)"
    , "    # A volume is a directory of its labels, one file each; Docker prints <no value> for a label it lacks."
    , "    case \"$2\" in"
    , "      inspect)"
    , "        if [ \"$3\" = -f ]; then"
    , "          label=${4#*\\\"}; label=${label%%\\\"*}"
    , "          if [ -d \"$stub/volumes/$5\" ]; then cat \"$stub/volumes/$5/$label\" 2>/dev/null || echo '<no value>'; else code=1; fi"
    , "        elif [ ! -d \"$stub/volumes/$3\" ]; then code=1; fi"
    , "        ;;"
    , "      create)"
    , "        labels= name= next="
    , "        for argument in \"$@\"; do"
    , "          if [ \"$next\" = label ]; then labels=\"$labels $argument\"; next=; elif [ \"$argument\" = --label ]; then next=label; else name=$argument; fi"
    , "        done"
    , "        mkdir -p \"$stub/volumes/$name\""
    , "        for l in $labels; do printf '%s\\n' \"${l#*=}\" > \"$stub/volumes/$name/${l%%=*}\"; done"
    , "        ;;"
    , "    esac"
    , "    ;;"
    , "esac"
    , "printf 'end %s\\n' \"$*\" >> \"$stub/calls\""
    , "exit \"$code\""
    ]

-- | Checks the condition every 100 ms for up to 10 s (the reconciler runs every 2 s).
eventually :: String -> IO Bool -> IO ()
eventually description check =
  let
    go remaining = do
      ok <- check
      if ok
        then pure ()
        else
          if remaining <= (0 :: Int)
            then assertFailure ("timed out waiting for: " <> description)
            else threadDelay 100000 >> go (remaining - 1)
  in
    go 100

-- | Runs Git in the directory; its trimmed output, or the test fails.
git :: FilePath -> [String] -> IO T.Text
git dir args = do
  (code, out, err) <- readProcessWithExitCode "git" (["-C", dir] <> args) ""
  case code of
    ExitSuccess -> pure (T.strip (T.pack out))
    ExitFailure n -> assertFailure ("git " <> L.unwords args <> " failed (" <> show n <> "): " <> err)
