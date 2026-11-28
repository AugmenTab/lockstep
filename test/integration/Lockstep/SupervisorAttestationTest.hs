{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 8C (review R1): the deployed Supervisor's host-boundary
attestation over the runner channel, end to end, model-free.

* Against the REAL @scripts/control-helper@ (with its capsule files): its
  signed answer is read and verified by the Supervisor's own client
  ('attestThroughRunner'); a helper with no capsule mode, or with capsule mode
  unavailable, never admits.
* Against an adversarial stand-in helper that holds the channel key and answers
  as told: only a fresh, signed, matching pass for this configuration admits;
  forged, oversized, stale, malformed, mismatched, wrongly addressed, refused or
  missing answers never do.
* Through the real scheduler, engine, Git and PostgreSQL with scripted roles,
  every boundary check made over that transport: a pass admits and work runs; a
  policy lost after admission holds the next pass with its code, starts nothing
  and records nothing; a stopped helper holds (unverified); a replacement
  helper's pass lets the work go on to acceptance.

The positive admission through the real helper in version 2 (boundary-user
execution) is @scripts/lib/check-capsule-boundary@ U8C (it needs root for its
accounts); on the real Mac it is the qualification's admission scenario.
-}
module Lockstep.SupervisorAttestationTest
  ( tests
  ) where

import Control.Concurrent (forkIO, killThread, threadDelay)
import Control.Exception (IOException, bracket, try)
import Control.Monad (forever, unless)
import Data.ByteString qualified as BS
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time.Clock.POSIX (getPOSIXTime)
import Flipstone.Prelude
import System.Directory (copyFile, createDirectory, createDirectoryIfMissing, doesFileExist, listDirectory, removeFile, renameFile)
import System.IO (FilePath, writeFile)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (setFileMode)
import System.Process qualified as Process
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Application.EngineWorker (PassFailure (..), engineOnceAttested)
import Lockstep.Effects.HostBoundary (attestThroughRunner)
import Lockstep.Foundation.ControlProtocol (ChannelKey, parseChannelKey, signBody)
import Lockstep.Kernel.HostBoundary (Attestation (..), BoundaryMode (..), boundaryDecision)
import Lockstep.Kernel.Plan (PlanMode (..))
import Lockstep.Support.Scheduling (Scenario (..), acceptedCount, approveIn, count, engineFor, folders, planOf, projectWith, valueFiles, valueScripts, valueUnit, withScenario)

tests :: TestTree
tests =
  testGroup
    "U8C R1 the Supervisor's attestation through the host helper over the runner channel"
    [ testCase "the real helper with no capsule mode answers, signed: never admitted (capsule-boundary-unconfigured)" realUnconfigured
    , testCase "the real helper with capsule mode asked for but unavailable: never admitted (capsule-mode-unavailable)" realUnavailable
    , testCase "only a fresh, signed, matching pass for this configuration admits" adversarial
    , testCase "no helper at all: unverified, within the Supervisor's bound" noAnswer
    , testCase "through the real engine: admitted, held on policy loss and on a stopped helper, resumed by a replacement" throughEngine
    ]

digestText :: T.Text
digestText =
  T.replicate 64 "c"

expected :: T.Text
expected =
  "sha256:" <> digestText

-- The real helper ---------------------------------------------------------------------------

-- | The real helper (and its capsule files) with --runner on a throwaway state; SETUP prepares the state first.
withRealHelper :: (FilePath -> IO ()) -> (FilePath -> Assertion) -> Assertion
withRealHelper setup body =
  withSystemTempDirectory "lockstep-u8c-helper" $ \tmp -> do
    let
      state = tmp <> "/state"
    createDirectoryIfMissing True (tmp <> "/scripts/capsule")
    createDirectoryIfMissing True (tmp <> "/scripts/lib")
    traverse_
      (\f -> copyFile f (tmp <> "/" <> f) >> setFileMode (tmp <> "/" <> f) 0o755)
      ["scripts/control-helper", "scripts/capsule/helper-capsule.sh", "scripts/capsule/boundary-lib.sh", "scripts/lib/bounded"]
    traverse_ (\d -> createDirectory d >> setFileMode d 0o700) [state, state <> "/helper", state <> "/pane"]
    writeFile (state <> "/helper/channel.key") (L.replicate 64 'a')
    setup state
    let
      start =
        Process.createProcess
          (Process.proc (tmp <> "/scripts/control-helper") ["--state", state, "--instance", "u8ct", "--runner"])
            { Process.std_in = Process.NoStream
            , Process.std_out = Process.NoStream
            , Process.std_err = Process.NoStream
            }
      stop (_, _, _, handle) = Process.terminateProcess handle >> void (Process.waitForProcess handle)
    bracket start stop $ \_ -> do
      ready <- waitForFile 100 (state <> "/runner/channel.key")
      unless ready (assertFailure "the helper did not make the runner key")
      -- the helper is serving once it has logged its start
      started <- waitFor 100 (fmap (T.isInfixOf "started (pid" . T.pack) (readFileOr (state <> "/helper/helper.log")))
      unless started (assertFailure "the helper did not start")
      body (state <> "/runner")

realUnconfigured :: Assertion
realUnconfigured =
  withRealHelper (const (pure ())) $ \runner -> do
    got <- attestThroughRunner runner expected
    got @?= AttestationFailed "capsule-boundary-unconfigured"
    -- no expected configuration digest at all: unverified, the helper is not even asked
    attestThroughRunner runner "" >>= (@?= AttestationUnverified)
    attestThroughRunner runner ("sha256:" <> T.replicate 63 "c") >>= (@?= AttestationUnverified)

realUnavailable :: Assertion
realUnavailable =
  withRealHelper malformedCapsule $ \runner ->
    attestThroughRunner runner expected >>= (@?= AttestationFailed "capsule-mode-unavailable")
 where
  malformedCapsule state = do
    createDirectory (state <> "/capsule")
    setFileMode (state <> "/capsule") 0o700
    writeFile (state <> "/capsule/config") "lockstep-capsule 2\nnot a configuration\n"
    setFileMode (state <> "/capsule/config") 0o600

-- The adversarial stand-in helper -------------------------------------------------------------

-- | What the stand-in does with a request: (request id, challenge, now) -> the bytes it places as the result, if any.
type Answer = ChannelKey -> T.Text -> T.Text -> Integer -> Maybe BS.ByteString

-- | An answer chosen by the number of requests the stand-in has answered before this one.
type Responder = Int -> Answer

keyHex :: BS.ByteString
keyHex =
  "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"

-- | A runner directory with the channel key and a stand-in serving it with the current responder until the body ends.
withStandIn :: Answer -> (FilePath -> IORef (Maybe Responder) -> IORef Int -> Assertion) -> Assertion
withStandIn first body =
  withSystemTempDirectory "lockstep-u8c-standin" $ \tmp -> do
    let
      runner = tmp <> "/runner"
    traverse_ (\d -> createDirectory d >> setFileMode d 0o700) [runner, runner <> "/requests", runner <> "/results", runner <> "/work"]
    BS.writeFile (runner <> "/channel.key") keyHex
    key <- maybe (assertFailure "the stand-in key does not parse") pure (parseChannelKey keyHex)
    current <- newIORef (Just (const first))
    answered <- newIORef 0
    bracket (forkIO (serve key runner current answered)) killThread (const (body runner current answered))

serve :: ChannelKey -> FilePath -> IORef (Maybe Responder) -> IORef Int -> IO ()
serve key runner current answered =
  forever $ do
    names <- fromRight [] <$> (try (listDirectory (runner <> "/requests")) :: IO (Either IOException [FilePath]))
    traverse_ one [n | n <- names, ".rreq" `L.isSuffixOf` n, not ("." `L.isPrefixOf` n)]
    threadDelay 50000
 where
  one name = do
    let
      path = runner <> "/requests/" <> name
      rid = T.pack (L.take 32 name)
    bytes <- BS.readFile path
    removeFile path
    let
      challenge = maybe "" (T.drop (T.length "expect attest-")) (L.find (T.isPrefixOf "expect ") (T.lines (TE.decodeLatin1 bytes)))
    responder <- readIORef current
    n <- readIORef answered
    writeIORef answered (n + 1)
    now <- floor <$> getPOSIXTime
    case responder >>= \r -> r n key rid challenge now of
      Nothing -> pure ()
      Just answer -> do
        BS.writeFile (runner <> "/results/.tmp-" <> name) answer
        renameFile (runner <> "/results/.tmp-" <> name) (runner <> "/results/" <> T.unpack rid <> ".res")

-- | A signed answer as the real helper writes one.
answerWith :: ChannelKey -> T.Text -> T.Text -> T.Text -> Integer -> [(T.Text, T.Text)] -> BS.ByteString
answerWith key rid op outcome at fields =
  signBody key . TE.encodeUtf8 . T.unlines $
    ["lockstep-control-result 1", "id " <> rid, "op " <> op, "outcome " <> outcome, "reason -", "started " <> tshow at, "finished " <> tshow at]
      <> ["field " <> k <> " " <> v | (k, v) <- fields]
      <> ["detail stand-in"]

tshow :: Integer -> T.Text
tshow =
  T.pack . show

honest :: T.Text -> Answer
honest decision key rid challenge now =
  Just (answerWith key rid "attest-boundary" "ok" now (fieldsFor challenge decision digestText))

fieldsFor :: T.Text -> T.Text -> T.Text -> [(T.Text, T.Text)]
fieldsFor challenge decision config =
  [("challenge", challenge), ("decision", decision), ("config-sha256", config), ("rules-sha256", digestText), ("runtime-release", digestText), ("boundary-uid", "401")]

adversarial :: Assertion
adversarial =
  withStandIn (honest "pass") $ \runner current _ -> do
    let
      with responder want label = do
        writeIORef current (Just (const responder))
        got <- attestThroughRunner runner expected
        assertBool (label <> ": got " <> show got <> ", wanted " <> show want) (got == want)
      otherKey = maybe (Left ()) Right (parseChannelKey (BS.map (\c -> if c == 48 then 49 else c) keyHex))
    with (honest "pass") AttestationPassed "an honest pass"
    with (honest "fail anchor-absent") (AttestationFailed "anchor-absent") "an honest refusal"
    with (honest "unverified") AttestationUnverified "an honest unverified"
    case otherKey of
      Left () -> assertFailure "the other key does not parse"
      Right k -> with (\_ rid c now -> Just (answerWith k rid "attest-boundary" "ok" now (fieldsFor c "pass" digestText))) AttestationUnverified "forged (another key)"
    with (\key rid c now -> Just (BS.map (\b -> if b == 112 then 113 else b) (answerWith key rid "attest-boundary" "ok" now (fieldsFor c "pass" digestText)))) AttestationUnverified "altered after signing"
    with (\key rid c now -> Just (answerWith key rid "attest-boundary" "ok" now (fieldsFor c "pass" digestText <> [("padding", T.replicate 17000 "x")]))) AttestationUnverified "oversized (signed)"
    with (\key rid c now -> Just (answerWith key rid "attest-boundary" "ok" (now - 600) (fieldsFor c "pass" digestText))) AttestationUnverified "stale (an old answer)"
    with (\key rid c now -> Just (answerWith key rid "attest-boundary" "ok" (now + 600) (fieldsFor c "pass" digestText))) AttestationUnverified "from the future"
    with (\key rid _ now -> Just (answerWith key rid "attest-boundary" "ok" now (fieldsFor (T.replicate 32 "0") "pass" digestText))) AttestationUnverified "another challenge (replayed answer)"
    with (\key _ c now -> Just (answerWith key (T.replicate 32 "e") "attest-boundary" "ok" now (fieldsFor c "pass" digestText))) AttestationUnverified "another request's id"
    with (\key rid c now -> Just (answerWith key rid "run-write" "ok" now (fieldsFor c "pass" digestText))) AttestationUnverified "another operation"
    with (\key rid c now -> Just (answerWith key rid "attest-boundary" "refused" now (fieldsFor c "pass" digestText))) AttestationUnverified "a refusal that says pass"
    with (\key rid c now -> Just (answerWith key rid "attest-boundary" "ok" now (fieldsFor c "pass" (T.replicate 64 "d")))) (AttestationFailed "helper-identity-mismatch") "another configuration"
    with (\_ _ _ _ -> Just "lockstep-control-result 1\ngarbage\n") AttestationUnverified "malformed"
    with (\_ _ _ _ -> Just "") AttestationUnverified "empty"

noAnswer :: Assertion
noAnswer =
  withStandIn (\_ _ _ _ -> Nothing) $ \runner _ _ -> do
    t0 <- getPOSIXTime
    got <- attestThroughRunner runner expected
    t1 <- getPOSIXTime
    got @?= AttestationUnverified
    assertBool ("the Supervisor waited " <> show (t1 - t0) <> " (more than 25 s)") (t1 - t0 <= 25)

-- Through the real engine ---------------------------------------------------------------------

prefix :: T.Text
prefix =
  "test-u8c-attest-"

held :: T.Text -> [(T.Text, Either PassFailure T.Text)] -> Bool
held code =
  L.elem (T.pack "host boundary", Left (PassRefused code))

throughEngine :: Assertion
throughEngine =
  withStandIn (honest "pass") $ \runner current answered ->
    withScenario $ \sc -> do
      (view, _) <- projectWith sc prefix "attested" (valueFiles 1) True
      void (approveIn sc prefix view "attested" (planOf "Values" Brownfield [valueUnit 1] []))
      engine <- engineFor sc [valueScripts 1]
      let
        boundary = boundaryDecision BoundaryRequired <$> attestThroughRunner runner expected
        pass = engineOnceAttested (scRuntime sc) engine (folders sc) boundary
      -- admitted through the helper's answer: work is handed over and started
      first <- pass
      assertBool ("a helper pass held the work: " <> show first) (not (L.any (\(n, _) -> n == "host boundary") first))
      traverse_ (const pass) [1 :: Int, 2]
      invocations <- count sc "lockstep_invocations"
      assertBool "a helper pass admitted no work" (invocations > 0)
      -- (review P9) work is still pending, so "nothing new happens" below means something
      acceptedCount sc >>= (@?= 0)
      active <- count sc "lockstep_transactions"
      assertBool "no transaction was started to hold" (active > 0)
      -- (review P2) the policy lost INSIDE a pass: its first check passes, every later one fails. The per-step
      -- re-check holds the fix where it is; no role runs.
      n0 <- readIORef answered
      writeIORef current (Just (\n -> if n == n0 then honest "pass" else honest "fail anchor-absent"))
      inside <- pass
      assertBool ("a policy lost inside the pass did not hold it: " <> show inside) (held "host-boundary-lost anchor-absent" inside)
      count sc "lockstep_invocations" >>= (@?= invocations)
      records <- count sc "lockstep_transaction_records"
      -- the policy lost after that admission: the next passes hold with the helper's code; nothing new happens
      writeIORef current (Just (const (honest "fail anchor-absent")))
      lost <- traverse (const pass) [1 :: Int, 2]
      assertBool ("a lost policy did not hold: " <> show lost) (L.all (held "host-boundary-lost anchor-absent") lost)
      count sc "lockstep_invocations" >>= (@?= invocations)
      count sc "lockstep_transaction_records" >>= (@?= records)
      -- the helper stopped (nothing answers): held, unverified
      writeIORef current Nothing
      stopped <- pass
      -- (the stopped stand-in left this check's request unanswered; it is not served later)
      assertBool ("a stopped helper did not hold: " <> show stopped) (held "host-boundary-lost unverified" stopped)
      count sc "lockstep_invocations" >>= (@?= invocations)
      -- a replacement helper that passes: the work goes on to acceptance
      writeIORef current (Just (const (honest "pass")))
      let
        until' n = do
          a <- acceptedCount sc
          if a == 1 || n == (0 :: Int) then pure () else pass >> until' (n - 1)
      until' 120
      acceptedCount sc >>= (@?= 1)

-- Small helpers -------------------------------------------------------------------------------

waitForFile :: Int -> FilePath -> IO Bool
waitForFile ticks path =
  waitFor ticks (doesFileExist path)

waitFor :: Int -> IO Bool -> IO Bool
waitFor ticks check = do
  ok <- check
  if ok || ticks <= 0
    then pure ok
    else threadDelay 100000 >> waitFor (ticks - 1) check

readFileOr :: FilePath -> IO String
readFileOr path =
  either (const "") (T.unpack . TE.decodeLatin1) <$> (try (BS.readFile path) :: IO (Either IOException BS.ByteString))
