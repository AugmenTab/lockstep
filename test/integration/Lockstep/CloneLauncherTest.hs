{- | Cloning a remote repository on the owner's computer (the real launcher's
@clone-one@ and its watcher's look, and the service's 'cloneRepository'), with
only the network stood in for: a @git@ ahead of the real one on the
launcher's search path reads @https://example.invalid/NAME@ from a local
repository, records each address it is asked for (a credential would be used
only then), and can hold a clone until the test lets it go (and leave behind
a process of its own that does not name the clone).

A clone goes only into the directory the folder's authorization (its grant)
was bound to, checked as the folders are, before Git is asked for anything
and again when the clone ends; each attempt has its own exchange and clone
directory, so a withdrawn or late one never answers another. An attempt is
settled only once its lock shows every one of its processes has ended: an
answer it gave stands until the service no longer asks for it, and what it
left is removed only from inside the very directory it was made in.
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
import System.Posix.Signals (sigKILL, signalProcess)
import System.Process (readProcess, readProcessWithExitCode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertEqual, assertFailure, testCase)
import Text.Read (readMaybe)
import Text.Show (show)
import UnliftIO qualified

import Lockstep.Effects.GitSupervisor (cloneRepository, cloneRepositoryWith)
import Lockstep.Support.Service (Service (..), applyFolders, eventually, git, runLauncherWith, stubDirectory, withService)

tests :: TestTree
tests =
  testGroup
    "Cloning on the owner's computer (real launcher; only the network stood in for)"
    [ testCase "PR6 review C1: a clone goes only into the directory its grant was bound to; a superseded grant or a swapped folder is refused before Git is asked for anything" boundToGrant
    , testCase "PR6 review C1: a folder swapped while it is being cloned gets nothing, and the clone is removed from the directory it was made in" swappedWhileCloning
    , testCase "PR6 review C2: a retry withdraws the attempt still cloning; it answers nothing and removes its clone; the new one, from another source, is its own" withdrawnAttempt
    , testCase "PR6 review C2: an attempt that ended without answering is answered as interrupted; what it left is removed once it is no longer asked for; a running one is left alone" endedAttempt
    , testCase "PR6 review 2: an attempt is alive while any of its processes lives, even one that does not name its clone" survivingDescendant
    , testCase "PR6 review 2: an answer given before the attempt was interrupted stands, with its clone, until the service no longer asks for it" answerStands
    , testCase "PR6 review 2: what an ended attempt left is not touched when its folder's path now names another directory" orphanElsewhere
    , testCase "PR6 review 3: a clone answered ok is still asked for while the service takes it; a look meanwhile leaves it, and the exchange is cleaned up after" heldHandoff
    ]

-- | A service with one folder shared read-write under grant @R.1@, two remote repositories, and the stand-in Git.
data Bench
  = Bench
  { benchService :: Service
  , benchFolder :: FilePath
  , benchSource :: FilePath
  -- ^ the folder as it physically is
  , benchIdentity :: String
  -- ^ its device and inode, as bound to the grant
  , benchEnv :: [(String, String)]
  , benchCalls :: FilePath
  , benchHold :: FilePath
  , benchDescendant :: FilePath
  -- ^ where the stand-in Git, asked to, writes its own pid and that of a process it leaves behind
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
      descendant = root <> "/clone-descendant"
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
          , "if [ -n \"${CLONE_DESCENDANT:-}\" ]; then sleep 600 > /dev/null 2>&1 < /dev/null & printf '%s %s\\n' \"$$\" \"$!\" > " <> descendant <> "; fi"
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
    action (Bench service folder source identity [("PATH", stub <> ":" <> stubDirectory service <> ":" <> path)] calls hold descendant)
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

exchangeFile :: Bench -> String -> String -> FilePath
exchangeFile bench attempt suffix =
  clonesOf bench <> "/" <> attempt <> suffix

-- | Asks for an attempt as the service does.
request :: Bench -> String -> String -> String -> IO ()
request bench attempt grant' name = do
  createDirectoryIfMissing True (clonesOf bench)
  BS.writeFile
    (exchangeFile bench attempt ".request")
    (TE.encodeUtf8 (T.pack ("repo\t" <> benchFolder bench <> "\ngrant\t" <> grant' <> "\naddress\thttps://example.invalid/" <> name <> "\n")))

-- | The service no longer asks: it used the answer, or withdrew the attempt.
withdraw :: Bench -> String -> IO ()
withdraw bench attempt =
  for_ [".request", ".status"] $ \suffix -> do
    present <- doesFileExist (exchangeFile bench attempt suffix)
    when present (removeFile (exchangeFile bench attempt suffix))

{- | An attempt whose processes have all ended, as the launcher recorded it:
its marker names the folder it cloned in, as checked, and its clone
directory is there.
-}
endedAttempt' :: Bench -> String -> IO ()
endedAttempt' bench attempt = do
  createDirectoryIfMissing True (clonesOf bench)
  createDirectory (benchFolder bench <> "/.lockstep-clone-" <> attempt)
  BS.writeFile (benchFolder bench <> "/.lockstep-clone-" <> attempt <> "/HEAD") (TE.encodeUtf8 (T.pack "ref: refs/heads/main\n"))
  BS.writeFile (exchangeFile bench attempt ".running") (TE.encodeUtf8 (T.pack (benchSource bench <> "\t" <> benchIdentity bench <> "\n")))

cloneOne :: Bench -> String -> IO T.Text
cloneOne bench attempt = do
  (code, out) <- runLauncherWith (benchService bench) (benchEnv bench) ["clone-one", attempt]
  case code of
    ExitSuccess -> pure out
    ExitFailure n -> assertFailure ("clone-one failed (" <> show n <> "): " <> T.unpack out)

-- | One look of the watcher (@./lockstep folders@ takes the same one), with the stand-in Git and any more of its environment.
look :: Bench -> [(String, String)] -> IO ()
look bench extra = do
  (code, out) <- runLauncherWith (benchService bench) (benchEnv bench <> extra) ["folders"]
  unless (code == ExitSuccess) (assertFailure ("./lockstep folders failed: " <> T.unpack out))

statusOf :: Bench -> String -> IO (Maybe T.Text)
statusOf bench attempt = do
  let
    file = exchangeFile bench attempt ".status"
  present <- doesFileExist file
  if present then Just . T.strip . TE.decodeUtf8 <$> BS.readFile file else pure Nothing

said :: T.Text -> Maybe T.Text -> Bool
said text =
  maybe False (T.isInfixOf text)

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
    asked <- gitCalls bench
    -- Authorized again since (grant R.1 now): an attempt under R.0 is refused.
    let
      superseded = attemptId "a2"
    request bench superseded "R.0" "one"
    _ <- cloneOne bench superseded
    refusal <- statusOf bench superseded
    assertBool ("a superseded authorization is refused: " <> show refusal) (said (T.pack "under this authorization") refusal)
    -- Another directory put at the folder's path.
    renameDirectory folder (folder <> "-original")
    createDirectory folder
    let
      swapped = attemptId "a3"
    request bench swapped grant "one"
    _ <- cloneOne bench swapped
    refusal' <- statusOf bench swapped
    assertBool ("a swapped folder is refused: " <> show refusal') (said (T.pack "no longer the one you authorized") refusal')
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
      refusal <- statusOf bench attempt
      assertBool ("the clone of a folder swapped meanwhile is refused: " <> show refusal) (said (T.pack "changed while it was being cloned") refusal)
    assertEqual "nothing in the folder now at the path" [] =<< entries folder
    assertEqual "and the clone is removed from the directory it was made in" [] =<< entries (folder <> "-moved")

withdrawnAttempt :: Assertion
withdrawnAttempt =
  withBench $ \bench -> do
    let
      folder = benchFolder bench
      service = benchService bench
      earlier = attemptId "c1"
      dead = attemptId "dead"
    -- What an attempt whose processes all ended long ago left, no longer asked for.
    endedAttempt' bench dead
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
        assertEqual "the earlier attempt is withdrawn" False =<< doesFileExist (exchangeFile bench earlier ".request")
        assertEqual "what an ended attempt left is not the service's to remove" True =<< doesPathExist (folder <> "/.lockstep-clone-" <> dead)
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
    -- The watcher's look settles every attempt that has ended and is no longer asked for.
    look bench []
    assertEqual "the folder holds the repository's starting directory alone" [".lockstep-start-" <> token] =<< entries folder
    assertEqual "from the source it asked for" (T.pack "two") =<< git (folder <> "/.lockstep-start-" <> token) ["log", "-1", "--format=%s"]
    assertEqual "nothing of the exchange is left" [] =<< listDirectory (clonesOf bench)

endedAttempt :: Assertion
endedAttempt =
  withBench $ \bench -> do
    let
      folder = benchFolder bench
      gone = attemptId "d1"
      live = attemptId "d2"
    -- Its launcher was stopped mid-clone, without answering; the service still asks.
    request bench gone grant "one"
    endedAttempt' bench gone
    look bench []
    answer <- statusOf bench gone
    assertBool ("it is answered as interrupted: " <> show answer) (said (T.pack "interrupted") answer)
    assertEqual "what it left stays while it is still asked for" True =<< doesPathExist (folder <> "/.lockstep-clone-" <> gone)
    withdraw bench gone
    look bench []
    assertEqual "once it is not, what it left is removed" [] =<< entries folder
    assertEqual "with its marker and lock" [] =<< listDirectory (clonesOf bench)
    -- The next attempt runs, started in the background by the watcher; while it runs, a look leaves it alone.
    request bench live grant "two"
    BS.writeFile (benchHold bench) BS.empty
    look bench []
    eventually "the next clone to start" (doesFileExist (benchHold bench <> ".reached"))
    look bench []
    assertEqual "a running attempt is not answered for it" Nothing =<< statusOf bench live
    removeFile (benchHold bench)
    eventually "the next attempt to be answered" ((== Just (T.pack "ok")) <$> statusOf bench live)
    assertEqual "its clone is there" (T.pack "two") =<< git (folder <> "/.lockstep-clone-" <> live) ["log", "-1", "--format=%s"]

survivingDescendant :: Assertion
survivingDescendant =
  withBench $ \bench -> do
    let
      attempt = attemptId "e1"
      extra = [("CLONE_DESCENDANT", "1")]
    request bench attempt grant "one"
    BS.writeFile (benchHold bench) BS.empty
    -- Started by the watcher, as it is in use: the attempt's lock is handed to it.
    look bench extra
    eventually "the clone to start" (doesFileExist (benchHold bench <> ".reached"))
    pids <- fmap (readMaybe . T.unpack) . T.words . TE.decodeUtf8 <$> BS.readFile (benchDescendant bench)
    (stub, left) <-
      case pids of
        [Just a, Just b] -> pure (a, b)
        _ -> assertFailure ("the stand-in Git did not say its processes: " <> show pids)
    -- The launcher's own processes and the stand-in Git are killed; a process they started, naming no clone, lives on.
    _ <- readProcessWithExitCode "pkill" ["-KILL", "-f", "clone-one " <> attempt] ""
    signalProcess sigKILL stub
    eventually "the launcher's processes to be gone" ((/= ExitSuccess) . (\(c, _, _) -> c) <$> readProcessWithExitCode "pgrep" ["-f", "clone-one " <> attempt] "")
    removeFile (benchHold bench)
    look bench []
    assertEqual "while any of its processes lives, it is not answered" Nothing =<< statusOf bench attempt
    assertEqual "nor settled" True =<< doesFileExist (exchangeFile bench attempt ".running")
    signalProcess sigKILL left
    eventually "the attempt to be answered once its last process has ended" $ do
      look bench []
      said (T.pack "interrupted") <$> statusOf bench attempt

answerStands :: Assertion
answerStands =
  withBench $ \bench -> do
    let
      folder = benchFolder bench
      attempt = attemptId "f1"
    -- It answered ok and was stopped before anything else: its marker and clone are there, nothing of it runs.
    request bench attempt grant "one"
    endedAttempt' bench attempt
    BS.writeFile (exchangeFile bench attempt ".status") (TE.encodeUtf8 (T.pack "ok\n"))
    look bench []
    assertEqual "its answer stands" (Just (T.pack "ok")) =<< statusOf bench attempt
    assertEqual "with its clone, for the service to take" True =<< doesPathExist (folder <> "/.lockstep-clone-" <> attempt <> "/HEAD")
    withdraw bench attempt
    look bench []
    assertEqual "once it is no longer asked for, its clone is removed" [] =<< entries folder
    assertEqual "with its marker and lock" [] =<< listDirectory (clonesOf bench)

orphanElsewhere :: Assertion
orphanElsewhere =
  withBench $ \bench -> do
    let
      folder = benchFolder bench
      attempt = attemptId "g1"
      name = "/.lockstep-clone-" <> attempt
    endedAttempt' bench attempt
    -- The folder was moved away, and another put at its path holding an entry of the same name.
    renameDirectory folder (folder <> "-moved")
    createDirectory folder
    createDirectory (folder <> name)
    BS.writeFile (folder <> name <> "/keep") (TE.encodeUtf8 (T.pack "not Lockstep's\n"))
    look bench []
    assertEqual "the other directory's entry is not touched" True =<< doesFileExist (folder <> name <> "/keep")
    assertEqual "nor what the attempt left, in the folder it was made in" True =<< doesPathExist (folder <> "-moved" <> name <> "/HEAD")
    assertEqual "its marker and lock are settled" [] =<< listDirectory (clonesOf bench)
    logged <- TE.decodeUtf8 <$> BS.readFile (serviceRoot (benchService bench) <> "/data/logs/clones.log")
    assertBool ("and the log says what was left: " <> T.unpack logged) (T.pack "left in place" `T.isInfixOf` logged)

heldHandoff :: Assertion
heldHandoff =
  withBench $ \bench -> do
    let
      folder = benchFolder bench
      service = benchService bench
      -- Nothing is asked for until the service has made its exchange directory.
      attempts = do
        made <- doesPathExist (clonesOf bench)
        files <- if made then listDirectory (clonesOf bench) else pure []
        pure [L.take (L.length file - L.length ".request") file | file <- files, ".request" `L.isSuffixOf` file]
    reached <- UnliftIO.newEmptyMVar
    release <- UnliftIO.newEmptyMVar
    -- The service, held after it has read ok and before it takes the clone.
    let
      held = UnliftIO.putMVar reached () >> UnliftIO.takeMVar release
    UnliftIO.withAsync (cloneRepositoryWith held (serviceState service) folder (T.pack grant) (T.pack token) (T.pack "https://example.invalid/one") Nothing) $ \consumer -> do
      eventually "the attempt to be asked for" (not . L.null <$> attempts)
      asked <- attempts
      attempt <-
        case asked of
          [one] -> pure one
          _ -> assertFailure ("one attempt was expected: " <> show asked)
      -- The watcher starts the attempt, as in use.
      look bench []
      UnliftIO.takeMVar reached
      eventually "the attempt's processes to end" ((/= ExitSuccess) . (\(c, _, _) -> c) <$> readProcessWithExitCode "pgrep" ["-f", "clone-one " <> attempt] "")
      -- Every process of the attempt has ended; the watcher looks while the service is still taking the clone.
      look bench []
      assertEqual "the attempt is still asked for" True =<< doesFileExist (exchangeFile bench attempt ".request")
      assertEqual "its answer stands" (Just (T.pack "ok")) =<< statusOf bench attempt
      assertEqual "and its clone is left for the service" True =<< doesPathExist (folder <> "/.lockstep-clone-" <> attempt <> "/HEAD")
      UnliftIO.putMVar release ()
      result <- UnliftIO.wait consumer
      assertEqual "the service takes the clone" (Right ()) result
      assertEqual "the request is gone once the clone is taken" False =<< doesFileExist (exchangeFile bench attempt ".request")
      assertEqual "and the answer" Nothing =<< statusOf bench attempt
    assertEqual "the starting directory holds the commit asked for" (T.pack "one") =<< git (folder <> "/.lockstep-start-" <> token) ["log", "-1", "--format=%s"]
    look bench []
    assertEqual "the folder holds the starting directory alone" [".lockstep-start-" <> token] =<< entries folder
    assertEqual "and the next look settles the rest of the exchange" [] =<< listDirectory (clonesOf bench)
