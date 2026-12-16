{-# LANGUAGE OverloadedStrings #-}

{- | The egress boundary (@runtime/provider/egress@) with real
sockets and processes (R2 carry-forward: provider-only egress), as the
provider container uses it: the relay on a local port, the boundary on a Unix
socket. The boundary connects a CONNECT request for an allowed host:port and
passes bytes both ways; it refuses any other target, any other method and
another name for an allowed address, and then connects nowhere. The "model
provider" here is a local echo server; another local server stands for
everything else.
-}
module Lockstep.EgressTest
  ( tests
  ) where

import Control.Concurrent (forkIO, threadDelay)
import Control.Monad (forever, unless)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Traversable (for)
import Flipstone.Prelude
import Network.Socket qualified as Socket
import Network.Socket.ByteString qualified as SocketBS
import System.Directory (doesFileExist, makeAbsolute)
import System.IO (IOMode (WriteMode), openFile)
import System.IO.Temp (withSystemTempDirectory)
import System.Process (CreateProcess (std_err, std_out), StdStream (UseHandle), proc, terminateProcess, waitForProcess, withCreateProcess)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertEqual, assertFailure, testCase)
import Text.Show (show)
import UnliftIO.Async (withAsync)
import UnliftIO.Exception (bracket, tryAny)

tests :: TestTree
tests =
  testGroup
    "Provider egress boundary (real sockets)"
    [ testCase "only CONNECT to an allowed host:port is connected and relayed; every other target, method or name is refused and connects nowhere" boundary
    , testCase "the VMs' boundary: a *.DOMAIN entry allows only DOMAIN's subdomains on its port; with --http a plain request goes only to an allowed host on port 80" vmBoundary
    ]

{- | The VMs' egress (as the launcher's vm-egress container runs it: on a TCP
port, with wildcard entries and --http). The names are under @.invalid@, which
never resolves: an allowed target is answered 502 (allowed, then unreachable),
a refused one 403 before anything is tried, so the answer shows the decision.
-}
vmBoundary :: Assertion
vmBoundary =
  withSystemTempDirectory "lockstep-vm-egress" $ \directory -> do
    listen <- freePort
    egress <- makeAbsolute "runtime/provider/egress"
    boundaryLog <- openFile (directory <> "/egress.log") WriteMode
    let
      serving =
        (proc "python3" [egress, "serve", "--listen", "127.0.0.1:" <> show listen, "--allow", "*.lockstep-allowed.invalid:443,pkg.lockstep-allowed.invalid:80", "--http"])
          { std_out = UseHandle boundaryLog
          , std_err = UseHandle boundaryLog
          }
      connect target = statusOf listen ("CONNECT " <> target <> " HTTP/1.1\r\n\r\n")
      get url = statusOf listen ("GET " <> url <> " HTTP/1.1\r\nHost: x\r\n\r\n")
      allowed = "HTTP/1.1 502 Bad Gateway"
      refused = "HTTP/1.1 403 Forbidden"
    withCreateProcess serving $ \_ _ _ process -> do
      ready listen
      for_
        [ ("a subdomain", "a.lockstep-allowed.invalid:443", allowed)
        , ("a deeper subdomain", "b.c.lockstep-allowed.invalid:443", allowed)
        , ("the domain itself", "lockstep-allowed.invalid:443", refused)
        , ("a subdomain on another port", "a.lockstep-allowed.invalid:80", refused)
        , ("a name that only ends alike", "evil-lockstep-allowed.invalid:443", refused)
        , ("an address", "127.0.0.1:443", refused)
        ]
        $ \(what, target, expected) -> connect target >>= assertEqual ("CONNECT, " <> what) expected
      for_
        [ ("an allowed host on port 80", "http://pkg.lockstep-allowed.invalid/dists/Release", allowed)
        , ("an allowed host on another port", "http://pkg.lockstep-allowed.invalid:8080/", refused)
        , ("a host allowed only for HTTPS", "http://a.lockstep-allowed.invalid/", refused)
        , ("a credential in the address", "http://user@pkg.lockstep-allowed.invalid/", refused)
        , ("another host", "http://other.invalid/", refused)
        ]
        $ \(what, url, expected) -> get url >>= assertEqual ("plain HTTP, " <> what) expected
      terminateProcess process
      _ <- waitForProcess process
      logged <- TE.decodeUtf8With lenientDecode <$> BS.readFile (directory <> "/egress.log")
      for_ ["refused lockstep-allowed.invalid:443", "refused other.invalid:80", "unreachable a.lockstep-allowed.invalid:443"] $ \line ->
        assertBool ("logged: " <> T.unpack line <> "\n" <> T.unpack logged) (line `T.isInfixOf` logged)

boundary :: Assertion
boundary =
  withSystemTempDirectory "lockstep-egress" $ \directory ->
    withEcho $ \provider providerSeen ->
      withEcho $ \other otherSeen -> do
        listen <- freePort
        egress <- makeAbsolute "runtime/provider/egress"
        boundaryLog <- openFile (directory <> "/egress.log") WriteMode
        relayLog <- openFile (directory <> "/relay.log") WriteMode
        let
          allowed = "127.0.0.1:" <> show provider
          socketPath = directory <> "/egress.sock"
          -- As in the provider: the boundary serves a Unix socket; the relay offers it on a local port.
          serving =
            (proc "python3" [egress, "serve", "--listen", "unix:" <> socketPath, "--allow", allowed])
              { std_out = UseHandle boundaryLog
              , std_err = UseHandle boundaryLog
              }
          relaying =
            (proc "python3" [egress, "relay", "--listen", "127.0.0.1:" <> show listen, "--to", socketPath])
              { std_out = UseHandle relayLog
              , std_err = UseHandle relayLog
              }
        withCreateProcess relaying $ \_ _ _ relay -> withCreateProcess serving $ \_ _ _ process -> do
          ready listen
          eventually' "the boundary's socket" (doesFileExist socketPath)
          -- An allowed target: connected, and relayed both ways.
          (status, echoed) <- request listen ("CONNECT " <> utf8 allowed <> " HTTP/1.1\r\nHost: " <> utf8 allowed <> "\r\n\r\n") (Just "ping")
          assertEqual "the allowed target is connected" "HTTP/1.1 200 Connection established" status
          assertEqual "and relayed" (Just "ping") echoed
          -- Another target, another method, another name for the allowed address.
          refusedOther <- statusOf listen ("CONNECT 127.0.0.1:" <> utf8 (show other) <> " HTTP/1.1\r\n\r\n")
          assertEqual "another host:port is refused" "HTTP/1.1 403 Forbidden" refusedOther
          refusedGet <- statusOf listen ("GET http://" <> utf8 allowed <> "/ HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
          assertEqual "a plain request, even for the allowed address, is refused" "HTTP/1.1 405 Method Not Allowed" refusedGet
          refusedName <- statusOf listen ("CONNECT localhost:" <> utf8 (show provider) <> " HTTP/1.1\r\n\r\n")
          assertEqual "another name for the allowed address is refused" "HTTP/1.1 403 Forbidden" refusedName
          refusedPort <- statusOf listen ("CONNECT 127.0.0.1:" <> utf8 (show provider) <> "0 HTTP/1.1\r\n\r\n")
          assertEqual "another port is refused" "HTTP/1.1 403 Forbidden" refusedPort
          assertEqual "the other server was never reached" 0 =<< readIORef otherSeen
          assertEqual "the provider was reached once, by the allowed request" 1 =<< readIORef providerSeen
          terminateProcess process
          _ <- waitForProcess process
          terminateProcess relay
          _ <- waitForProcess relay
          logged <- TE.decodeUtf8With lenientDecode <$> BS.readFile (directory <> "/egress.log")
          for_ ["allowed " <> T.pack allowed, "refused 127.0.0.1:" <> T.pack (show other), "refused GET (only CONNECT)", "refused localhost:" <> T.pack (show provider)] $ \line ->
            assertBool ("logged: " <> T.unpack line <> "\n" <> T.unpack logged) (line `T.isInfixOf` logged)
 where
  utf8 = TE.encodeUtf8 . T.pack

-- | A local server that answers each connection with what it receives, and counts the connections.
withEcho :: (Int -> IORef Int -> IO a) -> IO a
withEcho action =
  bracket open Socket.close $ \server -> do
    seen <- newIORef (0 :: Int)
    port <- portOf server
    withAsync (forever (serveOne server seen)) $ \_ -> action port seen
 where
  open = do
    server <- Socket.socket Socket.AF_INET Socket.Stream Socket.defaultProtocol
    Socket.bind server (Socket.SockAddrInet 0 (Socket.tupleToHostAddress (127, 0, 0, 1)))
    Socket.listen server 8
    pure server
  serveOne server seen = do
    (connection, _) <- Socket.accept server
    atomicModifyIORef' seen (\n -> (n + 1, ()))
    let
      echo = do
        received <- SocketBS.recv connection 4096
        unless (BS.null received) (SocketBS.sendAll connection received >> echo)
    void (forkIO (void (tryAny echo) >> Socket.close connection))

portOf :: Socket.Socket -> IO Int
portOf socket = do
  address <- Socket.getSocketName socket
  case address of
    Socket.SockAddrInet port _ -> pure (fromIntegral port)
    _ -> assertFailure "the server has no IPv4 port"

freePort :: IO Int
freePort =
  bracket (Socket.socket Socket.AF_INET Socket.Stream Socket.defaultProtocol) Socket.close $ \s -> do
    Socket.bind s (Socket.SockAddrInet 0 (Socket.tupleToHostAddress (127, 0, 0, 1)))
    portOf s

connectTo :: Int -> IO Socket.Socket
connectTo port = do
  socket <- Socket.socket Socket.AF_INET Socket.Stream Socket.defaultProtocol
  Socket.connect socket (Socket.SockAddrInet (fromIntegral port) (Socket.tupleToHostAddress (127, 0, 0, 1)))
  pure socket

-- | Waits up to 10 s for the relay to listen.
ready :: Int -> IO ()
ready port =
  eventually' "the relay to listen" (isRight <$> tryAny (bracket (connectTo port) Socket.close (const (pure ()))))

-- | Checks every 100 ms for up to 10 s.
eventually' :: String -> IO Bool -> IO ()
eventually' description check =
  go (100 :: Int)
 where
  go remaining = do
    ok <- check
    case () of
      _
        | ok -> pure ()
        | remaining <= 0 -> assertFailure ("timed out waiting for " <> description)
        | otherwise -> threadDelay 100000 >> go (remaining - 1)

-- | Sends the request; the status line answered, and what came back after sending the payload, if one was given.
request :: Int -> BS.ByteString -> Maybe BS.ByteString -> IO (T.Text, Maybe BS.ByteString)
request port bytes payload =
  bracket (connectTo port) Socket.close $ \socket -> do
    SocketBS.sendAll socket bytes
    head' <- readHead socket BS.empty
    let
      status = T.takeWhile (/= '\r') (TE.decodeUtf8With lenientDecode head')
    echoed <-
      for payload $ \p -> do
        SocketBS.sendAll socket p
        SocketBS.recv socket 4096
    pure (status, echoed)
 where
  readHead socket acc
    | "\r\n\r\n" `BS.isInfixOf` acc || BS.length acc > 8192 = pure acc
    | otherwise = do
        chunk <- SocketBS.recv socket 4096
        if BS.null chunk then pure acc else readHead socket (acc <> chunk)

statusOf :: Int -> BS.ByteString -> IO T.Text
statusOf port bytes =
  fst <$> request port bytes Nothing
