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
import Data.Char qualified as Char
import Data.Foldable (for_)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List qualified as L
import Data.Maybe (isJust, mapMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Traversable (for)
import Flipstone.Prelude
import Network.Socket qualified as Socket
import Network.Socket.ByteString qualified as SocketBS
import System.Directory (doesFileExist, makeAbsolute)
import System.IO (FilePath, IOMode (WriteMode), openFile, writeFile)
import System.IO.Temp (withSystemTempDirectory)
import System.Process (CreateProcess (std_err, std_out), StdStream (UseHandle), proc, terminateProcess, waitForProcess, withCreateProcess)
import System.Timeout (timeout)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertEqual, assertFailure, testCase)
import Text.Read (readMaybe)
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
    , testCase "PR7 review N2b: a connection's lifetime is an absolute deadline: a peer that never reads is cut at it, though the boundary's writes only stall" slowReceiver
    ]

{- | The VMs' boundary with --public-only, name resolution stood in for
(@test/fixtures/egress-dns.py@): every allowed name below points at a local
server that counts connections, so a refusal shows nothing was connected.
-}
publicOnly :: Assertion
publicOnly =
  withSystemTempDirectory "lockstep-vm-egress-public" $ \directory ->
    withEcho $ \local seen -> do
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
          , -- PR7 review N2a: ranges Python's is_global counts as global, and transition schemes.
            ("site-local", ["fec0::1"])
          , ("reserved-v6", ["4000::1"])
          , ("local-nat64", ["64:ff9b:1::101:101"])
          , ("nat64-public", ["64:ff9b::101:101"])
          , ("teredo", ["2001:0:4136:e378:8000:63bf:3fff:fdd2"])
          , ("unique-local", ["fc00::1"])
          , ("ipv6-link-local", ["fe80::1"])
          , ("ipv6-documentation", ["2001:db8::1"])
          , ("ipv6-multicast", ["ff02::1"])
          , ("benchmarking", ["198.18.0.1"])
          , ("reserved-v4", ["240.0.0.1"])
          , ("documentation", ["192.0.2.1"])
          , ("protocol-assignments", ["192.0.0.8"])
          , ("multicast", ["224.0.0.1"])
          , ("mixed-v6", ["2606:4700:4700::1111", "fec0::1"])
          ]
        json =
          "{"
            <> L.intercalate "," ([show (name n) <> ": [[" <> L.intercalate "," (fmap show as) <> "]]" | (n, as) <- nonpublic] <> [show (name "rebind") <> ": [[\"1.1.1.1\"], [\"127.0.0.1\"]]"])
            <> "}"
      writeFile answers json
      let
        serving =
          (proc "python3" [harness, answers, calls, egress, "serve", "--listen", "127.0.0.1:0", "--allow", "*" <> domain <> ":" <> port <> ",*" <> domain <> ":80", "--http", "--public-only"])
            { std_out = UseHandle boundaryLog
            , std_err = UseHandle boundaryLog
            }
      withCreateProcess serving $ \_ _ _ process -> do
        listen <- listening (directory <> "/egress.log")
        let
          connect target = statusOf listen ("CONNECT " <> TE.encodeUtf8 (T.pack target) <> " HTTP/1.1\r\n\r\n")
        for_ nonpublic $ \(n, _) -> do
          connect (name n <> ":" <> port) >>= assertEqual ("an allowed name that resolves to " <> n <> " is refused") "HTTP/1.1 403 Forbidden"
          let
            host = TE.encodeUtf8 (T.pack (name n))
          statusOf listen ("GET http://" <> host <> "/ HTTP/1.1\r\nHost: " <> host <> "\r\n\r\n") >>= assertEqual ("plain HTTP to an allowed name that resolves to " <> n <> " is refused") "HTTP/1.1 403 Forbidden"
        rebound <- connect (name "rebind" <> ":" <> port)
        assertBool ("a name whose next answer would be local is connected at the address checked, not resolved again: " <> T.unpack rebound) (rebound /= "HTTP/1.1 403 Forbidden")
        terminateProcess process
        void (waitForProcess process)
      assertEqual "the local server was never reached" 0 =<< readIORef seen
      resolved <- T.lines . TE.decodeUtf8With lenientDecode <$> BS.readFile calls
      assertEqual "the rebinding name was resolved once" 1 (L.length (L.filter (== T.pack (name "rebind")) resolved))
      logged <- TE.decodeUtf8With lenientDecode <$> BS.readFile (directory <> "/egress.log")
      for_ ["refused " <> name "mixed" <> ":" <> port <> " (it resolves to a nonpublic address (127.0.0.1))", "refused " <> name "mapped" <> ":" <> port, "refused " <> name "site-local" <> ":80 (it resolves to a nonpublic address (fec0::1))", "refused " <> name "mixed-v6" <> ":" <> port <> " (it resolves to a nonpublic address (fec0::1))"] $ \line ->
        assertBool ("logged: " <> line <> "\n" <> T.unpack logged) (T.pack line `T.isInfixOf` logged)
      assertBool ("the rebinding name went to the checked public address: " <> T.unpack logged) (T.pack ("rebind" <> domain <> ":" <> port) `T.isInfixOf` logged && not (T.pack "at 127.0.0.1" `T.isInfixOf` logged))

{- | The boundary's own resources: two connections at most here, a request head
within five seconds, a tunnel idle for a second closed.
-}
boundedBoundary :: Assertion
boundedBoundary =
  withSystemTempDirectory "lockstep-egress-bounds" $ \directory ->
    withEcho $ \local _ -> do
      egress <- makeAbsolute "runtime/provider/egress"
      boundaryLog <- openFile (directory <> "/egress.log") WriteMode
      offlineLog <- openFile (directory <> "/offline.log") WriteMode
      let
        allowed = "127.0.0.1:" <> show local
        serving =
          (proc "python3" [egress, "serve", "--listen", "127.0.0.1:0", "--allow", allowed, "--max-connections", "2", "--head-seconds", "5", "--idle-seconds", "1"])
            { std_out = UseHandle boundaryLog
            , std_err = UseHandle boundaryLog
            }
        empty =
          (proc "python3" [egress, "serve", "--listen", "127.0.0.1:0", "--allow", "", "--http"])
            { std_out = UseHandle offlineLog
            , std_err = UseHandle offlineLog
            }
      withCreateProcess serving $ \_ _ _ process -> do
        listen <- listening (directory <> "/egress.log")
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
        offline <- listening (directory <> "/offline.log")
        statusOf offline "CONNECT registry.npmjs.org:443 HTTP/1.1\r\n\r\n" >>= assertEqual "an empty list refuses every request" "HTTP/1.1 403 Forbidden"
        statusOf offline "GET http://deb.debian.org/ HTTP/1.1\r\nHost: deb.debian.org\r\n\r\n" >>= assertEqual "plain HTTP too" "HTTP/1.1 403 Forbidden"
        terminateProcess process
        void (waitForProcess process)
      let
        readLog name = TE.decodeUtf8With lenientDecode <$> BS.readFile (directory <> name)
      logged <- (<>) <$> readLog "/egress.log" <*> readLog "/offline.log"
      for_ ["refused a connection (2 already open)", "refused an incomplete request", "allowed nothing", "refused registry.npmjs.org:443"] $ \line ->
        assertBool ("logged: " <> T.unpack line <> "\n" <> T.unpack logged) (line `T.isInfixOf` logged)

{- | A tunnel whose client sends without ever reading: the echo server's
answers back up until the boundary's writes to the client stall. Its lifetime
here is two seconds and its idle limit thirty: the stalled write must still
end at the lifetime (an absolute deadline), so the client's own sending fails
long before the idle limit.
-}
slowReceiver :: Assertion
slowReceiver =
  withSystemTempDirectory "lockstep-egress-deadline" $ \directory ->
    withEcho $ \local _ -> do
      egress <- makeAbsolute "runtime/provider/egress"
      boundaryLog <- openFile (directory <> "/egress.log") WriteMode
      let
        allowed = "127.0.0.1:" <> show local
        serving =
          (proc "python3" [egress, "serve", "--listen", "127.0.0.1:0", "--allow", allowed, "--max-seconds", "2", "--idle-seconds", "30"])
            { std_out = UseHandle boundaryLog
            , std_err = UseHandle boundaryLog
            }
      withCreateProcess serving $ \_ _ _ process -> do
        listen <- listening (directory <> "/egress.log")
        bracket (connectTo listen) Socket.close $ \tunnel -> do
          SocketBS.sendAll tunnel ("CONNECT " <> TE.encodeUtf8 (T.pack allowed) <> " HTTP/1.1\r\n\r\n")
          established <- SocketBS.recv tunnel 4096
          assertBool ("the tunnel is established: " <> show established) ("200 Connection established" `BS.isInfixOf` established)
          ended <- timeout (10 * 1000000) (tryAny (forever (SocketBS.sendAll tunnel (BS.replicate 65536 120))))
          assertBool "a peer that never reads is cut at the lifetime, though its writes only stall" (isJust ended)
        terminateProcess process
        void (waitForProcess process)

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
    egress <- makeAbsolute "runtime/provider/egress"
    boundaryLog <- openFile (directory <> "/egress.log") WriteMode
    let
      serving =
        (proc "python3" [egress, "serve", "--listen", "127.0.0.1:0", "--allow", "*.lockstep-allowed.invalid:443,pkg.lockstep-allowed.invalid:80", "--http"])
          { std_out = UseHandle boundaryLog
          , std_err = UseHandle boundaryLog
          }
      allowed = "HTTP/1.1 502 Bad Gateway"
      refused = "HTTP/1.1 403 Forbidden"
    withCreateProcess serving $ \_ _ _ process -> do
      listen <- listening (directory <> "/egress.log")
      let
        connect target = statusOf listen ("CONNECT " <> target <> " HTTP/1.1\r\n\r\n")
        get url = statusOf listen ("GET " <> url <> " HTTP/1.1\r\nHost: x\r\n\r\n")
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
            (proc "python3" [egress, "relay", "--listen", "127.0.0.1:0", "--to", socketPath])
              { std_out = UseHandle relayLog
              , std_err = UseHandle relayLog
              }
        withCreateProcess relaying $ \_ _ _ relay -> withCreateProcess serving $ \_ _ _ process -> do
          listen <- listening (directory <> "/relay.log")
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

{- | The port an egress program reports it listens on (it is given port 0 and
takes a free one, so no other server can hold it), from its log, within 10 s.
-}
listening :: FilePath -> IO Int
listening path = go (100 :: Int)
 where
  go remaining = do
    logged <- TE.decodeUtf8With lenientDecode <$> BS.readFile path
    let
      ports =
        [ T.takeWhile Char.isDigit rest
        | line <- T.lines logged
        , prefix <- ["listening on 127.0.0.1:", "relaying 127.0.0.1:"]
        , Just rest <- [T.stripPrefix prefix line]
        ]
    case mapMaybe (readMaybe . T.unpack) ports of
      port : _ -> pure port
      []
        | remaining <= 0 -> assertFailure ("the egress program did not report its port: " <> T.unpack logged)
        | otherwise -> threadDelay 100000 >> go (remaining - 1)

connectTo :: Int -> IO Socket.Socket
connectTo port = do
  socket <- Socket.socket Socket.AF_INET Socket.Stream Socket.defaultProtocol
  Socket.connect socket (Socket.SockAddrInet (fromIntegral port) (Socket.tupleToHostAddress (127, 0, 0, 1)))
  pure socket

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
