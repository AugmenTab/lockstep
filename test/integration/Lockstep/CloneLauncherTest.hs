{- | Cloning a remote repository on the owner's computer (the real launcher's
@clone-one@ and its watcher's look, and the service's 'cloneRepository'), with
only the network stood in for: a @git@ ahead of the real one on the
launcher's search path reads @https://example.invalid/NAME@ from a local
repository, records each address it is asked for (a credential would be used
only then), and can hold a clone until the test lets it go.

A clone goes only into the directory the folder's authorization (its grant)
was bound to, checked as the folders are, before Git is asked for anything
and again when the clone ends; each attempt has its own exchange and clone
directory, so a withdrawn or late one never answers another, and one whose
process is gone is cleaned up rather than blocking the next.
-}
module Lockstep.CloneLauncherTest
  ( tests
  ) where

import Control.Monad (unless)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import System.Directory (canonicalizePath, createDirectory, createDirectoryIfMissing, doesFileExist, doesPathExist, findExecutable, listDirectory, removeFile, renameDirectory)
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..))
import System.IO (FilePath)
import System.Posix.Files (setFileMode)
import System.Process (readProcess)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertEqual, assertFailure, testCase)
import Text.Show (show)
import UnliftIO qualified

import Lockstep.Effects.GitSupervisor (cloneRepository)
import Lockstep.Support.Service (Service (..), applyFolders, eventually, git, runLauncherWith, stubDirectory, withService)

tests :: TestTree
tests =
  testGroup
    "Cloning on the owner's computer (real launcher; only the network stood in for)"
    [ testCase "PR6 review C1: a clone goes only into the directory its grant was bound to; a superseded grant or a swapped folder is refused before Git is asked for anything" boundToGrant
    , testCase "PR6 review C1: a folder swapped while it is being cloned gets nothing, and the clone is removed from the directory it was made in" swappedWhileCloning
    , testCase "PR6 review C2: a retry withdraws the attempt still cloning; it answers nothing and removes its clone; the new one, from another source, is its own" withdrawnAttempt
    , testCase "PR6 review C2: a marker whose process is gone is cleaned up and answered; a live one is left; the next attempt is not blocked" orphanedMarker
    ]

-- | A service with one folder shared read-write under grant @R.1@, two remote repositories, and the stand-in Git.
data Bench
  = Bench
  { benchService :: Service
  , benchFolder :: FilePath
  , benchEnv :: [(String, String)]
  , benchCalls :: FilePath
  , benchHold :: FilePath
  }

token :: String
token =
  "0b0e5c1a-7777-4a1a-9a1a-000000000007"

grant :: String
grant =
  "R.1"

withBench :: (Bench -> Assertion) -> Assertion
withBench action =
  withService $ \service -> do
    -- The service's own folder request is decided first, so it never rewrites the folders below.
    _ <- applyFolders service
    let
      home = serviceHome service
      root = serviceRoot service
      folder = home <> "/proj"
      sources = root <> "/sources"
      stub = root <> "/gitstub"
      calls = root <> "/clone-calls"
      hold = root <> "/clone-hold"
    createDirectory folder
    createDirectoryIfMissing True stub
    for_ ["one", "two"] $ \name -> do
      createDirectoryIfMissing True (sources <> "/" <> name)
      _ <- git (sources <> "/" <> name) ["init", "-q", "-b", "main"]
      git (sources <> "/" <> name) ["-c", "user.name=Owner", "-c", "user.email=owner@example.invalid", "commit", "-q", "--allow-empty", "-m", name]
    realGit <- findExecutable "git" >>= maybe (assertFailure "git is not on the test's search path") pure
    BS.writeFile
      (stub <> "/git")
      ( TE.encodeUtf8 . T.pack . L.unlines $
          [ "#!/bin/bash"
          , "args=()"
          , "for a in \"$@\"; do"
          , "  case $a in"
          , "    https://example.invalid/*) printf '%s\\n' \"$a\" >> " <> calls <> "; a=" <> sources <> "/${a#https://example.invalid/} ;;"
          , "  esac"
          , "  args+=(\"$a\")"
          , "done"
          , "if [ -e " <> hold <> " ]; then : > " <> hold <> ".reached; while [ -e " <> hold <> " ]; do sleep 0.1; done; fi"
          , "GIT_ALLOW_PROTOCOL=file exec " <> realGit <> " \"${args[@]}\""
          ]
      )
    setFileMode (stub <> "/git") 0o755
    path <- fromMaybe "/usr/local/bin:/usr/bin:/bin" <$> lookupEnv "PATH"
    source <- canonicalizePath folder
    identity <- identityOf source
    -- As the launcher shares and binds it: the grant, its directory's identity, and where it is.
    BS.writeFile (serviceState service <> "/mounts.running") (line [grant, identity, "rw", source, folder])
    BS.writeFile (serviceState service <> "/mounts.grants") (line [grant, identity, source, folder])
    action (Bench service folder [("PATH", stub <> ":" <> stubDirectory service <> ":" <> path)] calls hold)
 where
  line fields =
    TE.encodeUtf8 (T.pack (L.intercalate "\t" fields <> "\n"))

-- | A directory's device and inode, as the launcher reads them.
identityOf :: FilePath -> IO String
identityOf dir =
  L.takeWhile (/= '\n') <$> readProcess "stat" ["-c", "%d:%i", dir] ""

clonesOf :: Bench -> FilePath
clonesOf bench =
  serviceState (benchService bench) <> "/clones"

-- | Asks for an attempt as the service does.
request :: Bench -> String -> String -> String -> IO ()
request bench attempt grant' name = do
  createDirectoryIfMissing True (clonesOf bench)
  BS.writeFile
    (clonesOf bench <> "/" <> attempt <> ".request")
    (TE.encodeUtf8 (T.pack ("repo\t" <> benchFolder bench <> "\ngrant\t" <> grant' <> "\naddress\thttps://example.invalid/" <> name <> "\n")))

cloneOne :: Bench -> String -> IO T.Text
cloneOne bench attempt = do
  (code, out) <- runLauncherWith (benchService bench) (benchEnv bench) ["clone-one", attempt]
  case code of
    ExitSuccess -> pure out
    ExitFailure n -> assertFailure ("clone-one failed (" <> show n <> "): " <> T.unpack out)

statusOf :: Bench -> String -> IO (Maybe T.Text)
statusOf bench attempt = do
  let
    file = clonesOf bench <> "/" <> attempt <> ".status"
  present <- doesFileExist file
  if present then Just . T.strip . TE.decodeUtf8 <$> BS.readFile file else pure Nothing

gitCalls :: Bench -> IO Int
gitCalls bench = do
  present <- doesFileExist (benchCalls bench)
  if present then L.length . T.lines . TE.decodeUtf8 <$> BS.readFile (benchCalls bench) else pure 0

-- | What the folder holds, dot entries too.
entries :: FilePath -> IO [FilePath]
entries dir =
  L.sort <$> listDirectory dir

attemptId :: String -> String
attemptId suffix =
  token <> "-" <> suffix

boundToGrant :: Assertion
boundToGrant =
  withBench $ \bench -> do
    let
      folder = benchFolder bench
      first = attemptId "a1"
    request bench first grant "one"
    _ <- cloneOne bench first
    assertEqual "the clone is answered" (Just (T.pack "ok")) =<< statusOf bench first
    assertEqual "into this attempt's own directory" [".lockstep-clone-" <> first] =<< entries folder
    assertEqual "from the address asked for" (T.pack "one") =<< git (folder <> "/.lockstep-clone-" <> first) ["log", "-1", "--format=%s"]
    assertEqual "its marker is gone" False =<< doesPathExist (clonesOf bench <> "/" <> first <> ".running")
    asked <- gitCalls bench
    -- Authorized again since (grant R.1 now): an attempt under R.0 is refused.
    let
      superseded = attemptId "a2"
    request bench superseded "R.0" "one"
    _ <- cloneOne bench superseded
    said <- statusOf bench superseded
    assertBool ("a superseded authorization is refused: " <> show said) (maybe False (T.isInfixOf (T.pack "under this authorization")) said)
    -- Another directory put at the folder's path.
    renameDirectory folder (folder <> "-original")
    createDirectory folder
    let
      swapped = attemptId "a3"
    request bench swapped grant "one"
    _ <- cloneOne bench swapped
    said' <- statusOf bench swapped
    assertBool ("a swapped folder is refused: " <> show said') (maybe False (T.isInfixOf (T.pack "no longer the one you authorized")) said')
    assertEqual "Git was asked for nothing for either: no sign-in was used" asked =<< gitCalls bench
    assertEqual "nothing was written in the new folder" [] =<< entries folder
    assertEqual "nor in the original" [".lockstep-clone-" <> first] =<< entries (folder <> "-original")

swappedWhileCloning :: Assertion
swappedWhileCloning =
  withBench $ \bench -> do
    let
      folder = benchFolder bench
      attempt = attemptId "b1"
    request bench attempt grant "one"
    BS.writeFile (benchHold bench) BS.empty
    UnliftIO.withAsync (cloneOne bench attempt) $ \running -> do
      eventually "the clone to start" (doesFileExist (benchHold bench <> ".reached"))
      renameDirectory folder (folder <> "-moved")
      createDirectory folder
      removeFile (benchHold bench)
      _ <- UnliftIO.wait running
      said <- statusOf bench attempt
      assertBool ("the clone of a folder swapped meanwhile is refused: " <> show said) (maybe False (T.isInfixOf (T.pack "changed while it was being cloned")) said)
    assertEqual "nothing in the folder now at the path" [] =<< entries folder
    assertEqual "and the clone is removed from the directory it was made in" [] =<< entries (folder <> "-moved")

withdrawnAttempt :: Assertion
withdrawnAttempt =
  withBench $ \bench -> do
    let
      folder = benchFolder bench
      service = benchService bench
      earlier = attemptId "c1"
      leftover = folder <> "/.lockstep-clone-" <> attemptId "dead"
    -- What an attempt whose process is long gone left, with no marker.
    createDirectory leftover
    request bench earlier grant "one"
    BS.writeFile (benchHold bench) BS.empty
    UnliftIO.withAsync (cloneOne bench earlier) $ \running -> do
      eventually "the earlier clone to start" (doesFileExist (benchHold bench <> ".reached"))
      -- Try again (or the service restarted), now from another source: a new attempt.
      UnliftIO.withAsync (cloneRepository (serviceState service) folder (T.pack grant) (T.pack token) (T.pack "https://example.invalid/two") Nothing) $ \retried -> do
        let
          newer = do
            files <- listDirectory (clonesOf bench)
            pure [L.take (L.length file - L.length ".request") file | file <- files, ".request" `L.isSuffixOf` file, file /= earlier <> ".request"]
        eventually "the new attempt to be asked for" (not . L.null <$> newer)
        assertEqual "the earlier attempt is withdrawn" False =<< doesFileExist (clonesOf bench <> "/" <> earlier <> ".request")
        assertEqual "what nothing works on is removed" False =<< doesPathExist leftover
        removeFile (benchHold bench)
        _ <- UnliftIO.wait running
        assertEqual "the withdrawn attempt answers nothing" Nothing =<< statusOf bench earlier
        assertEqual "and removed its clone" False =<< doesPathExist (folder <> "/.lockstep-clone-" <> earlier)
        attempts <- newer
        case attempts of
          [attempt] -> void (cloneOne bench attempt)
          _ -> assertFailure ("one new attempt was expected: " <> show attempts)
        result <- UnliftIO.wait retried
        assertEqual "the new attempt is set up" (Right ()) result
    assertEqual "as the repository's starting directory alone" [".lockstep-start-" <> token] =<< entries folder
    assertEqual "from the source it asked for" (T.pack "two") =<< git (folder <> "/.lockstep-start-" <> token) ["log", "-1", "--format=%s"]
    assertEqual "nothing of the exchange is left" [] =<< listDirectory (clonesOf bench)

orphanedMarker :: Assertion
orphanedMarker =
  withBench $ \bench -> do
    let
      folder = benchFolder bench
      service = benchService bench
      gone = attemptId "d1"
      live = attemptId "d2"
      look = do
        (code, out) <- runLauncherWith service (benchEnv bench) ["folders"]
        unless (code == ExitSuccess) (assertFailure ("./lockstep folders failed: " <> T.unpack out))
    -- An attempt whose launcher was killed mid-clone: its marker names a process that is gone, and its clone directory.
    request bench gone grant "one"
    createDirectory (folder <> "/.lockstep-clone-" <> gone)
    BS.writeFile (clonesOf bench <> "/" <> gone <> ".running") (TE.encodeUtf8 (T.pack ("999999\t" <> folder <> "/.lockstep-clone-" <> gone <> "\n")))
    look
    said <- statusOf bench gone
    assertBool ("it is answered as interrupted: " <> show said) (maybe False (T.isInfixOf (T.pack "interrupted")) said)
    assertEqual "its marker is removed" False =<< doesPathExist (clonesOf bench <> "/" <> gone <> ".running")
    assertEqual "and its clone directory" [] =<< entries folder
    -- The next attempt runs, in the background as the watcher starts it; while it runs, its marker is left alone.
    request bench live grant "two"
    BS.writeFile (benchHold bench) BS.empty
    look
    eventually "the next clone to start" (doesFileExist (benchHold bench <> ".reached"))
    look
    assertEqual "a running attempt is not taken for an orphan" Nothing =<< statusOf bench live
    assertEqual "its marker stays" True =<< doesPathExist (clonesOf bench <> "/" <> live <> ".running")
    removeFile (benchHold bench)
    eventually "the next attempt to be answered" ((== Just (T.pack "ok")) <$> statusOf bench live)
    eventually "its marker to be removed" (not <$> doesPathExist (clonesOf bench <> "/" <> live <> ".running"))
    assertEqual "its clone is there" (T.pack "two") =<< git (folder <> "/.lockstep-clone-" <> live) ["log", "-1", "--format=%s"]
