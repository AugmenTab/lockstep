{- | The web service: migrate, make sure the owner exists, publish the folder
access list, keep repositories reconciled in the background, and serve.

Every request passes a guard first. The @Host@ must be one this installation
answers to, and a request that changes something must come from this
application's own pages (its @Origin@). Pages are additionally behind the
owner's session (see "Lockstep.Handler"): being able to reach the port is not
enough.
-}
module Lockstep.Server
  ( serve
  , serveWith
  , defaultProjectsDirectory
  , guard
  , securityHeaders
  ) where

import Beeline.Routing qualified as R
import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (newMVar)
import Control.Monad (forever)
import Control.Monad.Trans.Resource (runResourceT, withInternalState)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (isNothing)
import Data.Set qualified as Set
import Data.String (fromString)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Network.HTTP.Types qualified as HTTP
import Network.Wai qualified as Wai
import Network.Wai.Handler.Warp qualified as Warp
import Orville.PostgreSQL qualified as O
import System.IO (FilePath)
import System.Log.FastLogger qualified as FL
import Text.Show (show)
import UnliftIO qualified

import Lockstep.Bard (recoverBard, runBard)
import Lockstep.Capacity (ensureInstallation, fromVmAllocation)
import Lockstep.Components.Page (bareDocument, renderPage)
import Lockstep.Config qualified as Config
import Lockstep.Conversation (recoverConversations, runConversations)
import Lockstep.Data.HostPath (HostPath, hostPathFromText)
import Lockstep.Database.Migrate (migrate, renderMigrationRefusal)
import Lockstep.Engine (Engine (..), recoverRuns, runEngine)
import Lockstep.Engine.Machinery (Machinery, liveMachinery)
import Lockstep.Notices (backfillNotices)
import Lockstep.Projects (recheckFolders, reconcile)
import Lockstep.Routes qualified as Routes
import Lockstep.Session (ensureOwner, findOwner)
import Lockstep.Static qualified as Static
import Lockstep.Types (AppContext (..), runLockstep)

-- | The owner's default folder for new projects, until they choose another in Settings.
defaultProjectsDirectory :: Maybe T.Text -> Either String HostPath
defaultProjectsDirectory home =
  hostPathFromText home (T.pack "~/Projects")

{- | Runs the service until it is stopped. A database that cannot be migrated
safely, or an installation without the owner's home directory, stops it at
once with the reason.
-}
serve :: Config.SystemConfig -> IO (Either T.Text ())
serve config =
  serveWith (liveMachinery (Config.vmAllocation (Config.serverConfig config))) config

{- | 'serve' with the engine's machinery made by the given action (from the
state directory): the live one, or a test's.
-}
serveWith :: (FilePath -> IO Machinery) -> Config.SystemConfig -> IO (Either T.Text ())
serveWith makeMachinery config = do
  pool <- O.createConnectionPool (Config.connectionOptions (Config.databaseConfig config))
  let
    server = Config.serverConfig config
    stateDirectory = Config.stateDirectory server
  migrated <- O.runOrville pool migrate
  case (migrated, defaultProjectsDirectory (Config.hostHome server)) of
    (Left refusal, _) -> pure (Left (renderMigrationRefusal refusal))
    (_, Left problem) -> pure (Left (T.pack ("The default projects directory cannot be set: " <> problem)))
    (Right (), Right projectsDirectory) -> do
      (logger, finishLogger) <- FL.newFastLogger (FL.LogStdout FL.defaultBufSize)
      machinery <- makeMachinery stateDirectory
      driving <- newMVar Map.empty
      dispatching <- newMVar Set.empty
      let
        vm = fromVmAllocation (Config.vmAllocation server)
        engine =
          Engine
            { enginePool = pool
            , engineState = stateDirectory
            , engineMachinery = machinery
            , engineLog = \line -> logger (FL.toLogStr (line <> T.pack "\n"))
            , engineDriving = driving
            , engineVm = vm
            , engineDispatching = dispatching
            }
      void (O.runOrville pool (ensureOwner projectsDirectory))
      O.runOrville pool (ensureInstallation vm)
      -- What a stopped service left running is settled before anything else.
      recoverRuns engine
      -- A conversation reply it left waiting or being answered is never sent again by itself.
      recoverConversations engine
      -- A briefing it left being written is not completed, and is never written again by itself.
      recoverBard engine
      -- Inbox entries for what waits now but began before the Inbox recorded it.
      O.runOrville pool backfillNotices
      O.runOrville pool (recheckFolders stateDirectory)
      let
        orvilleState = O.newOrvilleState O.defaultErrorDetailLevel pool
        settings =
          Warp.setPort (Config.portNumber (Config.listenPort server))
            . Warp.setGracefulShutdownTimeout (Just 3)
            $ Warp.defaultSettings
      UnliftIO.withAsync (reconciler logger pool stateDirectory) $ \_ ->
        UnliftIO.withAsync (runEngine engine) $ \_ ->
          UnliftIO.withAsync (runConversations engine) $ \_ ->
            UnliftIO.withAsync (runBard engine) $ \_ ->
              Warp.runSettings settings (securityHeaders (guard server (app config orvilleState logger pool)))
                `UnliftIO.finally` finishLogger
      pure (Right ())

{- | Prepares repositories whose folders have become available, every two
seconds. A failure is logged and tried again on the next round.
-}
reconciler :: (FL.LogStr -> IO ()) -> O.ConnectionPool -> FilePath -> IO ()
reconciler logger pool stateDirectory =
  forever $ do
    result <- UnliftIO.tryAny (O.runOrville pool (reconcile stateDirectory))
    case result of
      Left err -> logger (FL.toLogStr ("reconcile failed: " <> show err <> "\n"))
      Right () -> pure ()
    threadDelay 2000000

app :: Config.SystemConfig -> O.OrvilleState -> (FL.LogStr -> IO ()) -> O.ConnectionPool -> Wai.Application
app config orvilleState logger pool request respond =
  case (Wai.requestMethod request == HTTP.methodGet, Wai.pathInfo request) of
    (True, [segment, name]) | segment == T.pack "static" -> respond (staticAsset name)
    (True, [segment]) | segment == T.pack "health" -> health pool >>= respond
    _ ->
      case HTTP.parseMethod (Wai.requestMethod request) of
        Left _ -> respond notFound
        Right method ->
          case R.recognizeRoute Routes.routes method (Wai.pathInfo request) of
            Left _ -> respond notFound
            Right route ->
              runResourceT $ withInternalState $ \resources ->
                runLockstep
                  AppContext
                    { config = config
                    , orvilleState = orvilleState
                    , request = request
                    , responseResources = resources
                    , respond = respond
                    , logger = logger
                    }
                  (Routes.dispatch route)

staticAsset :: T.Text -> Wai.Response
staticAsset name =
  case Static.lookupAsset name of
    Nothing -> notFound
    Just asset ->
      Wai.responseLBS
        HTTP.status200
        [ (HTTP.hContentType, Static.assetContentType asset)
        , (HTTP.hCacheControl, TE.encodeUtf8 (T.pack "no-cache"))
        ]
        (LBS.fromStrict (Static.assetBody asset))

-- | Whether the service can reach its database.
health :: O.ConnectionPool -> IO Wai.Response
health pool = do
  result <- UnliftIO.tryAny (O.runOrville pool findOwner)
  pure $
    case result of
      Left _ -> plain HTTP.status503 "database unavailable"
      Right _ -> plain HTTP.status200 "ok"

notFound :: Wai.Response
notFound =
  Wai.responseLBS
    HTTP.status404
    [(HTTP.hContentType, TE.encodeUtf8 (T.pack "text/html; charset=utf-8"))]
    (renderPage (bareDocument (T.pack "Not found") []))

plain :: HTTP.Status -> String -> Wai.Response
plain status body =
  Wai.responseLBS status [(HTTP.hContentType, TE.encodeUtf8 (T.pack "text/plain; charset=utf-8"))] (LBS.fromStrict (TE.encodeUtf8 (T.pack body)))

{- | Refuses a request for another host (DNS rebinding), and a request that
changes something unless it comes from this application's pages.
-}
guard :: Config.ServerConfig -> Wai.Middleware
guard server application request respond =
  let
    header name = L.lookup name (Wai.requestHeaders request)
    authorities = fmap TE.encodeUtf8 (Config.publicAuthorities server)
    origin = TE.encodeUtf8 (Config.publicOrigin server)
    safe = Wai.requestMethod request `L.elem` [HTTP.methodGet, HTTP.methodHead]
  in
    if maybe True (`L.notElem` authorities) (Wai.requestHeaderHost request)
      then respond (plain HTTP.status400 "This address is not served here. Open Lockstep with ./lockstep open.")
      else
        if not safe && header (fromString "Origin") /= Just origin
          then respond (plain HTTP.status403 "Changes are accepted only from Lockstep's own pages.")
          else application request respond

{- | Headers on every response: no framing, no inline or third-party script,
no sniffing, no referrer, and pages are never cached. After a change that
was not applied, the browser keeps the page's address.
-}
securityHeaders :: Wai.Middleware
securityHeaders application request respond =
  application request $ \response ->
    let
      status = HTTP.statusCode (Wai.responseStatus response)
      notRedirectedChange = Wai.requestMethod request == HTTP.methodPost && (status < 300 || status >= 400)
      headers =
        [ (fromString "Content-Security-Policy", ascii "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
        , (fromString "X-Content-Type-Options", ascii "nosniff")
        , (fromString "Referrer-Policy", ascii "no-referrer")
        , (fromString "X-Frame-Options", ascii "DENY")
        ]
          <> [(HTTP.hCacheControl, ascii "no-store") | isNothing (L.lookup HTTP.hCacheControl (Wai.responseHeaders response))]
          <> [(fromString "HX-Push-Url", ascii "false") | notRedirectedChange]
    in
      respond (Wai.mapResponseHeaders (<> headers) response)

ascii :: String -> BS.ByteString
ascii =
  TE.encodeUtf8 . T.pack
