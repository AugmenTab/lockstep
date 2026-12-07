{- | The served application against a real, disposable PostgreSQL database.

scripts/check starts a PostgreSQL container and passes its superuser settings
in LOCKSTEP_TEST_PG_*; missing settings fail the test, never a silent skip.
Each service gets a fresh database, its own state and home directories and a
free port. The test plays the launcher's part by answering the service's
folder requests ('grantFolders', 'refuseFolders').
-}
module Lockstep.Support.Service
  ( AdminSettings
  , requireAdmin
  , withFreshDatabase
  , adminExecute
  , adminPool
  , Service (..)
  , withService
  , Reply (..)
  , header
  , get
  , post
  , send
  , openSession
  , grantFolders
  , refuseFolders
  , eventually
  , git
  ) where

import Control.Concurrent (threadDelay)
import Control.Exception (bracket)
import Data.Bifunctor (bimap)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.CaseInsensitive qualified as CI
import Data.Foldable (for_)
import Data.List qualified as L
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
import System.Directory (createDirectoryIfMissing)
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..))
import System.IO (FilePath)
import System.IO.Temp (withSystemTempDirectory)
import System.Process (readProcessWithExitCode)
import Test.Tasty.HUnit (assertFailure)
import Text.Read (readMaybe)
import Text.Show (show)
import UnliftIO qualified

import Lockstep.Config (SystemConfig (..), connectionOptions, decodeSystemConfig, renderConfigError)
import Lockstep.Server (serve)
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
  }

-- | Runs the real service (migration, owner, reconciler, HTTP) for the action.
withService :: (Service -> IO a) -> IO a
withService action = do
  admin <- requireAdmin
  withFreshDatabase admin $ \database ->
    withSystemTempDirectory "lockstep-it" $ \root -> do
      let
        state = root <> "/state"
        home = root <> "/home"
      createDirectoryIfMissing True state
      createDirectoryIfMissing True home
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
      UnliftIO.withAsync (serve config) $ \server -> do
        let
          service = Service port pool state home root manager
        started <- waitHealthy server service (100 :: Int)
        if started then action service else assertFailure "the service did not answer /health within 10 s"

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
    | line <- T.lines (TE.decodeUtf8With lenientDecode contents)
    , [access, intent, path] <- [T.splitOn (T.pack "\t") line]
    ]

-- | Accepts every requested folder, creating new projects' folders, as the launcher does.
grantFolders :: Service -> IO [(T.Text, T.Text, T.Text)]
grantFolders service = do
  folders <- desiredFolders service
  for_ folders $ \(_, intent, path) ->
    when (intent == T.pack "create") (createDirectoryIfMissing True (T.unpack path))
  writeStatus service (fmap (\(_, _, path) -> T.pack "ok\t" <> path) folders)
  pure folders

-- | Refuses every requested folder with the reason.
refuseFolders :: Service -> T.Text -> IO ()
refuseFolders service reason = do
  folders <- desiredFolders service
  writeStatus service (fmap (\(_, _, path) -> T.pack "error\t" <> path <> T.pack "\t" <> reason) folders)

writeStatus :: Service -> [T.Text] -> IO ()
writeStatus service ls =
  BS.writeFile (serviceState service <> "/mounts.status") (TE.encodeUtf8 (T.unlines ls))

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
