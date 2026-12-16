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
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Traversable (for)
import Flipstone.Prelude
import Network.Socket qualified as Socket
import Network.Socket.ByteString qualified as SocketBS
import System.Directory (doesFileExist, makeAbsolute)
import System.Exit (ExitCode (..))
import System.IO (IOMode (WriteMode), hFlush, hSetBinaryMode, openFile, writeFile)
import System.IO.Temp (withSystemTempDirectory)
import System.Process (CreateProcess (std_err, std_in, std_out), StdStream (CreatePipe, UseHandle), proc, terminateProcess, waitForProcess, withCreateProcess)
import System.Timeout (timeout)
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
    , testCase "PR7 review N2: an allowed name that resolves to a nonpublic address (or to one among public ones) is refused and connects nowhere; a name is resolved once and connected to at the checked address" publicOnly
    , testCase "PR7 review N2: the boundary bounds its connections (one too many answered 503), a slow request head and an idle tunnel; an empty allowed list refuses everything" boundedBoundary
    , testCase "PR7 review N2: a VM's relay takes one of its few slots or closes the connection at once, and ends an idle connection" boundedRelay
    ]

{- | The VMs' boundary with --public-only, name resolution stood in for
(@test/fixtures/egress-dns.py@): every allowed name below points at a local
server that counts connections, so a refusal shows nothing was connected.
-}
publicOnly :: Assertion
publicOnly =
  withSystemTempDirectory "lockstep-vm-egress-public" $ \directory ->
    withEcho $ \local seen -> do
      listen <- freePort
      egress <- makeAbsolute "runtime/provider/egress"
      harness <- makeAbsolute "test/fixtures/egress-dns.py"
      boundaryLog <- openFile (directory <> "/egress.log") WriteMode
      let
        answers = directory <> "/answers.json"
        calls = directory <> "/calls"
        domain = ".lockstep-allowed.invalid"
        name n = n <> domain
        port = show local
        nonpublic :: [(String, [String])]
        nonpublic =
          [ ("loopback", ["127.0.0.1"])
          , ("private", ["10.1.2.3"])
          , ("link-local", ["169.254.169.254"])
          , ("shared", ["100.64.0.1"])
          , ("unspecified", ["0.0.0.0"])
          , ("mapped", ["::ffff:127.0.0.1"])
          , ("six-to-four", ["2002:7f00:1::1"])
          , ("nat64", ["64:ff9b::7f00:1"])
          , ("ipv6-loopback", ["::1"])
          , ("mixed", ["1.1.1.1", "127.0.0.1"])
          ]
        json =
          "{"
            <> L.intercalate "," ([show (name n) <> ": [[" <> L.intercalate "," (fmap show as) <> "]]" | (n, as) <- nonpublic] <> [show (name "rebind") <> ": [[\"1.1.1.1\"], [\"127.0.0.1\"]]"])
            <> "}"
      writeFile answers json
      let
        serving =
          (proc "python3" [harness, answers, calls, egress, "serve", "--listen", "127.0.0.1:" <> show listen, "--allow", "*" <> domain <> ":" <> port, "--public-only"])
            { std_out = UseHandle boundaryLog
            , std_err = UseHandle boundaryLog
            }
        connect target = statusOf listen ("CONNECT " <> TE.encodeUtf8 (T.pack target) <> " HTTP/1.1\r\n\r\n")
      withCreateProcess serving $ \_ _ _ process -> do
        ready listen
        for_ nonpublic $ \(n, _) ->
          connect (name n <> ":" <> port) >>= assertEqual ("an allowed name that resolves to " <> n <> " is refused") "HTTP/1.1 403 Forbidden"
        rebound <- connect (name "rebind" <> ":" <> port)
        assertBool ("a name whose next answer would be local is connected at the address checked, not resolved again: " <> T.unpack rebound) (rebound /= "HTTP/1.1 403 Forbidden")
        terminateProcess process
        void (waitForProcess process)
      assertEqual "the local server was never reached" 0 =<< readIORef seen
      resolved <- T.lines . TE.decodeUtf8With lenientDecode <$> BS.readFile calls
      assertEqual "the rebinding name was resolved once" 1 (L.length (L.filter (== T.pack (name "rebind")) resolved))
      logged <- TE.decodeUtf8With lenientDecode <$> BS.readFile (directory <> "/egress.log")
      for_ ["refused " <> name "mixed" <> ":" <> port <> " (it resolves to a nonpublic address (127.0.0.1))", "refused " <> name "mapped" <> ":" <> port] $ \line ->
        assertBool ("logged: " <> line <> "\n" <> T.unpack logged) (T.pack line `T.isInfixOf` logged)
      assertBool ("the rebinding name went to the checked public address: " <> T.unpack logged) (T.pack ("rebind" <> domain <> ":" <> port) `T.isInfixOf` logged && not (T.pack "at 127.0.0.1" `T.isInfixOf` logged))

{- | The boundary's own resources: two connections at most here, a request head
within five seconds, a tunnel idle for a second closed.
-}
boundedBoundary :: Assertion
boundedBoundary =
  withSystemTempDirectory "lockstep-egress-bounds" $ \directory ->
    withEcho $ \local _ -> do
      listen <- freePort
      offline <- freePort
      egress <- makeAbsolute "runtime/provider/egress"
      boundaryLog <- openFile (directory <> "/egress.log") WriteMode
      offlineLog <- openFile (directory <> "/offline.log") WriteMode
      let
        allowed = "127.0.0.1:" <> show local
        serving =
          (proc "python3" [egress, "serve", "--listen", "127.0.0.1:" <> show listen, "--allow", allowed, "--max-connections", "2", "--head-seconds", "5", "--idle-seconds", "1"])
            { std_out = UseHandle boundaryLog
            , std_err = UseHandle boundaryLog
            }
        empty =
          (proc "python3" [egress, "serve", "--listen", "127.0.0.1:" <> show offline, "--allow", "", "--http"])
            { std_out = UseHandle offlineLog
            , std_err = UseHandle offlineLog
            }
      withCreateProcess serving $ \_ _ _ process -> do
        ready listen
        -- Two connections that send nothing hold both places: one more is refused at once.
        bracket (connectTo listen) Socket.close $ \first -> bracket (connectTo listen) Socket.close $ \second -> do
          -- The server takes both in its own time (a free place answers 403 here, x.invalid
          -- not being allowed): ask again, briefly, until both are held.
          let
            excess :: Int -> IO T.Text
            excess tries = do
              threadDelay 250000
              status <- statusOf listen "CONNECT x.invalid:443 HTTP/1.1\r\n\r\n"
              if status /= "HTTP/1.1 503 Service Unavailable" && tries > 1 then excess (tries - 1) else pure status
          excess 12 >>= assertEqual "one connection too many is answered" "HTTP/1.1 503 Service Unavailable"
          -- A head that does not arrive within its time ends the connection, however it trickles.
          for_ [first, second] $ \s -> SocketBS.sendAll s "CONN"
          closedWithin 8 first >>= assertBool "a slow request head is ended"
          closedWithin 8 second >>= assertBool "every slow request head is ended"
        -- Its places are free again (once their threads have ended); an idle tunnel is ended.
        threadDelay 500000
        bracket (connectTo listen) Socket.close $ \tunnel -> do
          SocketBS.sendAll tunnel ("CONNECT " <> TE.encodeUtf8 (T.pack allowed) <> " HTTP/1.1\r\n\r\n")
          established <- SocketBS.recv tunnel 4096
          assertBool ("a new connection is served once places are free: " <> show established) ("200 Connection established" `BS.isInfixOf` established)
          closedWithin 4 tunnel >>= assertBool "an idle tunnel is ended"
        terminateProcess process
        void (waitForProcess process)
      withCreateProcess empty $ \_ _ _ process -> do
        ready offline
        statusOf offline "CONNECT registry.npmjs.org:443 HTTP/1.1\r\n\r\n" >>= assertEqual "an empty list refuses every request" "HTTP/1.1 403 Forbidden"
        statusOf offline "GET http://deb.debian.org/ HTTP/1.1\r\nHost: deb.debian.org\r\n\r\n" >>= assertEqual "plain HTTP too" "HTTP/1.1 403 Forbidden"
        terminateProcess process
        void (waitForProcess process)
      let
        readLog name = TE.decodeUtf8With lenientDecode <$> BS.readFile (directory <> name)
      logged <- (<>) <$> readLog "/egress.log" <*> readLog "/offline.log"
      for_ ["refused a connection (2 already open)", "refused an incomplete request", "allowed nothing", "refused registry.npmjs.org:443"] $ \line ->
        assertBool ("logged: " <> T.unpack line <> "\n" <> T.unpack logged) (line `T.isInfixOf` logged)

{- | The relay QEMU runs for each of a VM's connections (@runtime/vm/relay@),
with two slots and a second's idle time, relaying to a local echo server.
-}
boundedRelay :: Assertion
boundedRelay =
  withSystemTempDirectory "lockstep-relay" $ \directory ->
    withEcho $ \local _ -> do
      relay <- makeAbsolute "runtime/vm/relay"
      let
        relaying =
          (proc "perl" [relay, directory, "2", show local, "1", "60"]) {std_in = CreatePipe, std_out = CreatePipe}
        exchange (Just i) (Just o) = do
          hSetBinaryMode i True
          hSetBinaryMode o True
          BS.hPut i "ping"
          hFlush i
          BS.hGetSome o 4
        exchange _ _ = assertFailure "the relay has no pipes"
      withCreateProcess relaying $ \i1 o1 _ first -> withCreateProcess relaying $ \i2 o2 _ second -> do
        exchange i1 o1 >>= assertEqual "the first connection is relayed" "ping"
        exchange i2 o2 >>= assertEqual "and the second" "ping"
        withCreateProcess relaying $ \_ _ _ third -> do
          code <- waitForProcess third
          assertEqual "a third, with both slots taken, ends at once without connecting" (ExitFailure 75) code
        -- Idle for a second: both end, and their slots are free again.
        for_ [first, second] $ \p -> do
          code <- waitForProcess p
          assertEqual "an idle connection is ended" ExitSuccess code
      withCreateProcess relaying $ \i o _ again -> do
        exchange i o >>= assertEqual "a slot freed is taken again" "ping"
        void (waitForProcess again)

-- | Whether the other side closes the connection within the seconds.
closedWithin :: Int -> Socket.Socket -> IO Bool
closedWithin seconds socket = do
  received <- timeout (seconds * 1000000) drain
  pure (received == Just True)
 where
  drain = do
    chunk <- tryAny (SocketBS.recv socket 4096)
    case chunk of
      Right bytes | not (BS.null bytes) -> drain
      _ -> pure True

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
