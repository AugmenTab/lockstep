{- | The service's side of the execution VMs (the launcher's side is
@runtime/vm/vms.sh@).

The service asks the launcher for the VMs it needs by writing
@vms.desired@ in its state directory and reads the answer in @vms.status@.
It then reaches each VM over SSH, as the VM's service account, with the key
and pinned host keys the launcher mounts read-only at @/vm@, and runs only
Lockstep's own programs there: the guest executor, as root for the
Supervisor's own steps (restoring a workspace, listing what checks generated,
confirming the candidate is intact, ending a role's processes) and as a
role's account for that role's tool calls: @engineer@ for the Implementer,
@check@ for the Planner, the Reviewer and every check. Neither role account
has sudo or can become the other. Nothing a VM prints is trusted beyond being
data: the exit status the service relies on is the one SSH reports for the
command it ran.
-}
module Lockstep.Effects.Vm
  ( VmName
  , vmNameText
  , developmentVm
  , verifierVm
  , VmAllocation (..)
  , defaultAllocation
  , allocationProblem
  , VmSpec (..)
  , developmentSpec
  , verifierSpec
  , requestVms
  , VmUsage (..)
  , Measured (..)
  , readUsage
  , vmStarted
  , VmsAnswer (..)
  , vmsAnswer
  , waitReachable
  , vmInstance
  , Account (..)
  , accountName
  , Workspace (..)
  , workspacePath
  , restoreWorkspace
  , collectWorkspace
  , generatedOutputs
  , cleanWorkspace
  , programsIn
  , foundPrograms
  , workspaceIntact
  , settleAccounts
  , toolCall
  , cancelToolCall
  , runCheck
  , ArtifactFailure (..)
  , transferArtifact
  , fetchFile
  , shellQuote
  ) where

import Control.Concurrent (threadDelay)
import Control.Exception (evaluate, throwIO, try)
import Crypto.Hash qualified as Hash
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BS8
import Data.Char (isDigit)
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Time (UTCTime)
import Flipstone.Prelude
import GHC.Clock (getMonotonicTimeNSec)
import GHC.Float (Double)
import System.Directory (doesFileExist, getModificationTime, renameFile)
import System.Exit (ExitCode (..))
import System.IO (FilePath, Handle)
import System.IO.Error (isDoesNotExistError)
import System.Process qualified as Process
import System.Timeout (timeout)
import Text.Read (readMaybe)
import Text.Show (Show, show)

import Lockstep.Effects.Process (RunResult (..), newCancel, runDirect, runDirectInput)
import Lockstep.Kernel.Identity (ProjectId (..), identityText)
import Lockstep.Kernel.Runner (Limits (..), RunOutcome (..), RunSpec (..), runnerEnvironment)

-- | A VM's name, as the launcher and the SSH configuration know it.
newtype VmName
  = VmName T.Text
  deriving (Eq)

vmNameText :: VmName -> T.Text
vmNameText (VmName name) =
  name

-- | The project's development VM, shared by its Planner and Implementer.
developmentVm :: ProjectId -> VmName
developmentVm project =
  VmName (T.pack "dev-" <> T.filter (/= '-') (identityText project))

-- | One of the installation's verifier slots (1 or 2).
verifierVm :: Int -> VmName
verifierVm slot =
  VmName (T.pack "verify-" <> T.pack (show slot))

-- | What each VM is given (R2-B7: configured, within bounds).
data VmAllocation
  = VmAllocation
  { allocationCpus :: Int
  , allocationMemoryMib :: Int
  , allocationDiskGib :: Int
  }
  deriving (Eq, Show)

{- | Two virtual CPUs, 2 GiB, a 16 GiB copy-on-write disk: measured enough for
the guest (about 220 MiB used after boot) and a small project's tools, far
below the 8 GiB the earlier runtime reserved (R2 VM measurements).
-}
defaultAllocation :: VmAllocation
defaultAllocation =
  VmAllocation {allocationCpus = 2, allocationMemoryMib = 2048, allocationDiskGib = 16}

-- | Why an allocation is refused: 1–8 CPUs, 1024–16384 MiB, 8–256 GiB.
allocationProblem :: VmAllocation -> Maybe T.Text
allocationProblem allocation
  | allocationCpus allocation < 1 || allocationCpus allocation > 8 = Just (T.pack "a VM may have 1 to 8 CPUs")
  | allocationMemoryMib allocation < 1024 || allocationMemoryMib allocation > 16384 = Just (T.pack "a VM may have 1024 to 16384 MiB of memory")
  | allocationDiskGib allocation < 8 || allocationDiskGib allocation > 256 = Just (T.pack "a VM's disk may be 8 to 256 GiB")
  | otherwise = Nothing

data VmSpec
  = VmSpec
  { specKind :: T.Text
  , specName :: VmName
  , specAllocation :: VmAllocation
  , specToken :: Maybe T.Text
  -- ^ a verifier's: new for each start, written into it ('vmInstance')
  }

developmentSpec :: VmAllocation -> ProjectId -> VmSpec
developmentSpec allocation project =
  VmSpec (T.pack "dev") (developmentVm project) allocation Nothing

verifierSpec :: VmAllocation -> Int -> T.Text -> VmSpec
verifierSpec allocation slot token =
  VmSpec (T.pack "verify") (verifierVm slot) allocation (Just token)

-- | One running VM as the launcher last measured it ('readUsage'); Nothing where it could not.
data VmUsage
  = VmUsage
  { usageName :: T.Text
  , usageReserved :: Maybe VmAllocation
  , usageResidentKib :: Maybe Int
  , usageCpuPercent :: Maybe Double
  , usageDiskUsedKib :: Maybe Int
  }

-- | The host and Lockstep's running VMs, as the launcher last measured them.
data Measured
  = Measured
  { measuredCpus :: Maybe Int
  , measuredMemoryMib :: Maybe Int
  , measuredFreeDiskGib :: Maybe Int
  , measuredVms :: [VmUsage]
  , measuredAt :: Maybe UTCTime
  -- ^ when the measurement was written
  }

{- | The launcher's latest measurement (@vms.usage@, written every second
while it runs); Nothing when there is none.
-}
readUsage :: FilePath -> IO (Maybe Measured)
readUsage stateDirectory = do
  let
    path = stateDirectory <> "/vms.usage"
  exists <- doesFileExist path
  if not exists
    then pure Nothing
    else do
      written <- getModificationTime path
      fields <- fmap (T.splitOn (T.pack "\t")) . T.lines . TE.decodeUtf8With lenientDecode <$> BS.readFile path
      let
        number t = readMaybe (T.unpack t) :: Maybe Int
        host = [(number c, number m, number f) | [k, c, m, f] <- fields, k == T.pack "host"]
        vms =
          [ VmUsage
              { usageName = name
              , usageReserved = VmAllocation <$> number c <*> number m <*> number d
              , usageResidentKib = number rss
              , usageCpuPercent = readMaybe (T.unpack cpu)
              , usageDiskUsedKib = number used
              }
          | [k, name, c, m, d, rss, cpu, used] <- fields
          , k == T.pack "vm"
          ]
      pure $ case host of
        (c, m, f) : _ -> Just (Measured c m f vms (Just written))
        [] -> Nothing

{- | Asks the launcher for exactly these VMs (every other one is stopped), as
a new request, naming each VM of the second list that the answer must say is
stopped, even one that was never made; the request's id is returned.
-}
requestVms :: FilePath -> [VmSpec] -> [VmName] -> IO T.Text
requestVms stateDirectory specs confirm = do
  stamp <- getMonotonicTimeNSec
  let
    request = T.pack (show stamp)
    line spec =
      T.intercalate
        (T.pack "\t")
        ( [ specKind spec
          , vmNameText (specName spec)
          , T.pack (show (allocationCpus (specAllocation spec)))
          , T.pack (show (allocationMemoryMib (specAllocation spec)))
          , T.pack (show (allocationDiskGib (specAllocation spec)))
          ]
            <> maybe [] pure (specToken spec)
        )
    stop name = T.pack "stop\t" <> vmNameText name
    body = T.unlines ((T.pack "request\t" <> request) : fmap line specs <> fmap stop confirm)
    target = stateDirectory <> "/vms.desired"
  BS.writeFile (target <> ".partial") (TE.encodeUtf8 body)
  renameFile (target <> ".partial") target
  pure request

-- | The launcher's answer to one request.
data VmsAnswer
  = VmsAnswer
  { answerStarted :: [(T.Text, Either T.Text ())]
  -- ^ each VM named: started, or why not
  , answerStopFailures :: [(T.Text, T.Text)]
  -- ^ each VM it could not confirm stopped, and why
  , answerStopped :: [T.Text]
  {- ^ each VM not named that it confirmed is not running (stopped now, or
  already): only these are known to be stopped
  -}
  }

{- | The launcher's answer to the request, once it has answered it (Nothing
until then): for each VM named, started or why not; for every other VM it
has, stopped (now or already) or why it could not be.
-}
vmsAnswer :: FilePath -> T.Text -> IO (Maybe VmsAnswer)
vmsAnswer stateDirectory request = do
  let
    path = stateDirectory <> "/vms.status"
  -- The launcher replaces the file by renaming another onto it; across the shared folder it can be missing for a moment, which is no answer yet.
  read' <- try (BS.readFile path)
  case read' of
    Left e
      | isDoesNotExistError e -> pure Nothing
      | otherwise -> throwIO e
    Right bytes -> do
      let
        fields = fmap (T.splitOn (T.pack "\t")) (T.lines (TE.decodeUtf8With lenientDecode bytes))
      pure $ case fields of
        [k, r] : rest
          | k == T.pack "request" && r == request ->
              Just
                VmsAnswer
                  { answerStarted =
                      [ (name, if state == T.pack "started" then Right () else Left (T.intercalate (T.pack " ") detail))
                      | vm : name : state : detail <- rest
                      , vm == T.pack "vm"
                      , state `L.elem` [T.pack "started", T.pack "failed"]
                      ]
                  , answerStopFailures =
                      [ (name, T.intercalate (T.pack " ") detail)
                      | vm : name : state : detail <- rest
                      , vm == T.pack "vm"
                      , state == T.pack "stop-failed"
                      ]
                  , answerStopped =
                      [ name
                      | vm : name : state : _ <- rest
                      , vm == T.pack "vm"
                      , state == T.pack "stopped"
                      ]
                  }
        _ -> Nothing

{- | The launcher's answer for the request about the VM: @Right True@ once it
was started, @Left@ the reason it could not be, @Right False@ while the
request has not been answered.
-}
vmStarted :: FilePath -> T.Text -> VmName -> IO (Either T.Text Bool)
vmStarted stateDirectory request name = do
  answer <- vmsAnswer stateDirectory request
  pure $ case answer of
    Nothing -> Right False
    Just a ->
      case L.lookup (vmNameText name) (answerStarted a) of
        Just (Right ()) -> Right True
        Just (Left reason) -> Left reason
        Nothing -> Left (T.pack "the launcher did not start it")

-- | Waits for first boot and the independently started SSH forward within one budget.
waitReachable :: VmName -> Int -> IO (Either T.Text ())
waitReachable name seconds = do
  started <- getMonotonicTimeNSec
  let
    deadline = started + fromIntegral seconds * 1000000000
    remaining now = if now >= deadline then 1 else max 1 (fromIntegral ((deadline - now) `div` 1000000))
    loop = do
      before <- getMonotonicTimeNSec
      result <- ssh name [T.pack "cloud-init", T.pack "status", T.pack "--wait"] Nothing (remaining before) 65536
      case result of
        Right r | resultOutcome r == Exited 0 || resultOutcome r == Exited 2 -> do
          probe <- try (BS.readFile "/probe-forward")
          case probe of
            Left e
              | isDoesNotExistError e -> pure (Left (T.pack "the VM network probe is missing"))
              | otherwise -> throwIO e
            Right script -> do
              now <- getMonotonicTimeNSec
              path <- ssh name (fmap T.pack ["python3", "-I", "-", "30"]) (Just script) (min 35000 (remaining now)) 4096
              pure $ case path of
                Right reply | resultOutcome reply == Exited 0 -> Right ()
                _ -> Left (T.pack "the VM network forward did not reach the egress boundary in time")
        _ -> do
          now <- getMonotonicTimeNSec
          if now > deadline
            then pure (Left (T.pack "the VM did not become reachable in time"))
            else threadDelay 3000000 >> loop
  loop

-- | The token the VM was started with (a verifier's), as it says it.
vmInstance :: VmName -> IO (Either T.Text T.Text)
vmInstance name = do
  result <- ssh name [T.pack "cat", T.pack "/opt/lockstep/instance"] Nothing 30000 4096
  pure (T.strip . TE.decodeUtf8With lenientDecode . resultStdout <$ ranOk (T.pack "instance") result <*> result)

-- | Whose processes a role's tool call runs as.
data Account
  = -- | the Implementer: the only account that may change the workspace
    Engineer
  | -- | the Planner, the Reviewer and every check: reads the workspace, adds outputs at most
    Checker
  deriving (Eq)

accountName :: Account -> T.Text
accountName account =
  T.pack $
    case account of
      Engineer -> "engineer"
      Checker -> "check"

-- | Where a role works in a VM.
data Workspace
  = -- | the development VM's persistent workspace, the Implementer's
    DevelopmentWorkspace
  | -- | the verifier's workspace: the candidate, protected; the checks add outputs beside it
    CheckWorkspace

-- | Outside every account's home, so no role can replace it.
workspacePath :: Workspace -> T.Text
workspacePath _ =
  T.pack "/srv/lockstep/work"

{- | The guest executor, as root (the Supervisor's own steps) or as an
account; root's, with Python isolated (@-I@: no environment, user site or
current directory is consulted), so nothing a role can write is loaded.
-}
guestExec :: Maybe Account -> [T.Text] -> [T.Text]
guestExec account args =
  case account of
    Nothing -> fmap T.pack ["sudo", "-n", "python3", "-I", "/opt/lockstep/guest-exec"] <> args
    Just a -> fmap T.pack ["sudo", "-n", "-u"] <> [accountName a] <> fmap T.pack ["-H", "python3", "-I", "/opt/lockstep/guest-exec"] <> args

{- | Replaces the workspace with exactly these frames
('Lockstep.Kernel.Candidate'), and records them as the workspace's own Git
baseline, after ending every process of a role's account (refused if one
cannot be ended). The development workspace is then the Implementer's; the
verifier's is protected: its files stay root's, so a check adds outputs but
cannot change, remove or rename a file of the candidate.
-}
restoreWorkspace :: VmName -> Workspace -> BS.ByteString -> IO (Either T.Text ())
restoreWorkspace name workspace frames = do
  let
    mode =
      case workspace of
        DevelopmentWorkspace -> [T.pack "--workspace", workspacePath workspace, T.pack "--owner", accountName Engineer]
        CheckWorkspace -> [T.pack "--protect", T.pack "--workspace", workspacePath workspace]
  result <- ssh name (guestExec Nothing (T.pack "--restore" : mode)) (Just frames) 600000 1048576
  pure (ranOk (T.pack "restore") result)

-- | The workspace as frames: every file Git would consider (tracked, and new files not ignored).
collectWorkspace :: VmName -> Workspace -> IO (Either T.Text BS.ByteString)
collectWorkspace name workspace = do
  result <- ssh name (guestExec (Just Engineer) [T.pack "--collect", T.pack "--workspace", workspacePath workspace]) Nothing 600000 (64 * 1048576)
  pure (resultStdout <$ ranOk (T.pack "collect") result <*> result)

-- | What is in the workspace but not in its baseline (what checks generated), as a person reads it; at most 200.
generatedOutputs :: VmName -> Workspace -> IO [T.Text]
generatedOutputs name workspace = do
  result <- ssh name (guestExec Nothing [T.pack "--generated", T.pack "--workspace", workspacePath workspace]) Nothing 120000 65536
  pure $ case result of
    Right r | resultOutcome r == Exited 0 -> L.take 200 (T.lines (TE.decodeUtf8With lenientDecode (resultStdout r)))
    _ -> []

{- | Removes what is in the workspace but not in its baseline, but the kept
outputs (a path, or a directory ending in @/@): what one check left, before
the next runs. What it removed, or why it could not.
-}
cleanWorkspace :: VmName -> Workspace -> [T.Text] -> IO (Either T.Text [T.Text])
cleanWorkspace name workspace keep = do
  result <- ssh name (guestExec Nothing ([T.pack "--clean", T.pack "--workspace", workspacePath workspace] <> L.concatMap (\k -> [T.pack "--keep", k]) keep)) Nothing 300000 1048576
  pure (T.lines . TE.decodeUtf8With lenientDecode . resultStdout <$ ranOk (T.pack "clean") result <*> result)

{- | Which of the programs the VM's image provides, on the search path the
role accounts' commands get; or why it could not be told.
-}
programsIn :: VmName -> [T.Text] -> IO (Either T.Text [(T.Text, Bool)])
programsIn name programs = do
  result <- ssh name (guestExec Nothing (T.pack "--which" : programs)) Nothing 60000 65536
  pure $ case result of
    Right r | resultOutcome r == Exited 0 -> Right (foundPrograms (TE.decodeUtf8With lenientDecode (resultStdout r)))
    other -> Left (either id (T.pack . show . resultOutcome) other)

-- | The guest executor's @--which@ answer: each name, and whether a path was given for it.
foundPrograms :: T.Text -> [(T.Text, Bool)]
foundPrograms output =
  L.filter (not . T.null . fst) (fmap found (T.lines output))
 where
  found line =
    let
      (program, rest) = T.breakOn (T.pack "\t") line
    in
      (program, not (T.null (T.strip (T.drop 1 rest))))

{- | Whether every file of the workspace's baseline is still exactly there:
the paths changed or removed, or why it could not be told.
-}
workspaceIntact :: VmName -> Workspace -> IO (Either T.Text [T.Text])
workspaceIntact name workspace = do
  result <- ssh name (guestExec Nothing [T.pack "--intact", T.pack "--workspace", workspacePath workspace]) Nothing 120000 1048576
  pure $ case result of
    Right r
      | resultOutcome r == Exited 0 -> Right []
      | resultOutcome r == Exited 5 -> Right (T.lines (TE.decodeUtf8With lenientDecode (resultStdout r)))
    other -> Left (either id (T.pack . show . resultOutcome) other)

{- | Ends every process of these accounts in the VM: @Right ()@ only once the
VM says none is left (the exit status SSH reports).
-}
settleAccounts :: VmName -> [Account] -> IO (Either T.Text ())
settleAccounts name accounts = do
  result <- ssh name (guestExec Nothing (T.pack "--settle" : fmap accountName accounts)) Nothing 60000 65536
  pure (ranOk (T.pack "settle") result)

{- | One tool call of a role, already checked against the role's tools, run
in the workspace as the role's account: the guest executor's answer, or why
there is none.
-}
toolCall :: VmName -> Workspace -> Account -> T.Text -> T.Text -> Int -> BS.ByteString -> IO (Either T.Text BS.ByteString)
toolCall name workspace account invocation op seconds request = do
  result <-
    ssh
      name
      ( guestExec
          (Just account)
          [ T.pack "--workspace"
          , workspacePath workspace
          , T.pack "--invocation"
          , invocation
          , T.pack "--op"
          , op
          , T.pack "--limit-seconds"
          , T.pack (show seconds)
          , T.pack "--output-limit"
          , T.pack "1048576"
          ]
      )
      (Just request)
      ((seconds + 60) * 1000)
      (4 * 1048576)
  pure $ case result of
    Left code -> Left code
    Right r -> case resultOutcome r of
      Exited 0 -> Right (resultStdout r)
      TimedOut -> Left (T.pack "timed-out")
      other -> Left (T.pack "failed: " <> T.pack (show other))

-- | Ends one running call of the invocation: whether the VM says it is gone.
cancelToolCall :: VmName -> Account -> T.Text -> Int -> IO Bool
cancelToolCall name account invocation sequenceNumber = do
  result <- ssh name (guestExec (Just account) [T.pack "--cancel", invocation, T.pack (show sequenceNumber)]) Nothing 30000 4096
  pure (either (const False) (const True) (ranOk (T.pack "cancel") result))

{- | Runs a check's command in the verifier's workspace as @check@ (no
sudo), with bash, within the limit, and then ends whatever it left running.
The result is the one SSH reports; a check whose processes cannot be ended is
refused.
-}
runCheck :: VmName -> T.Text -> Int -> IO (Either T.Text RunResult)
runCheck name command seconds = do
  result <-
    ssh
      name
      [ T.pack "sudo"
      , T.pack "-n"
      , T.pack "-u"
      , accountName Checker
      , T.pack "-H"
      , T.pack "--"
      , T.pack "timeout"
      , T.pack "--kill-after=10"
      , T.pack (show seconds)
      , T.pack "bash"
      , T.pack "-c"
      , T.pack "cd " <> workspacePath CheckWorkspace <> T.pack " && " <> command
      ]
      Nothing
      ((seconds + 60) * 1000)
      1048576
  settled <- settleAccounts name [Checker]
  pure (either (\reason -> Left (T.pack "the check's processes could not be ended: " <> reason)) (const result) settled)

-- | Only an absent or invalid workspace file is evidence against the candidate.
data ArtifactFailure = MissingArtifact | UnreadableArtifact | ArtifactTooLarge | TransferFailed T.Text
  deriving (Eq, Show)

{- | Use the same pinned SSH connection and account as checks. Binary file
transfer has its own deadline and byte budget, independent of command logs.
-}
fetchFile :: VmName -> T.Text -> Handle -> IO (Either ArtifactFailure (Int64, T.Text))
fetchFile name path =
  transferArtifact "/usr/bin/ssh" (sshArguments name remote)
 where
  remote = guestExec (Just Checker) [T.pack "--fetch", path, T.pack "--workspace", workspacePath CheckWorkspace]

sshArguments :: VmName -> [T.Text] -> [String]
sshArguments name remote =
  ["-F", "/vm/ssh_config", T.unpack (vmNameText name), "--", T.unpack (T.unwords (fmap shellQuote remote))]

{- | A 16-digit decimal size, exactly that many bytes, then the guest's
64-character SHA-256. Require EOF and a successful exit as well.
-}
transferArtifact :: FilePath -> [String] -> Handle -> IO (Either ArtifactFailure (Int64, T.Text))
transferArtifact program args destination = do
  let
    spec =
      (Process.proc program args)
        { Process.std_in = Process.NoStream
        , Process.std_out = Process.CreatePipe
        , Process.std_err = Process.NoStream
        , Process.close_fds = True
        , Process.cwd = Just "/"
        , Process.env = Just [(T.unpack k, T.unpack v) | (k, v) <- runnerEnvironment (T.pack "/tmp")]
        }
  result <- timeout 600000000 $
    Process.withCreateProcess spec $ \_ output _ child ->
      case output of
        Nothing -> pure (failure "no transfer pipe")
        Just source -> do
          header <- BS.hGet source 16
          if BS.null header
            then do
              code <- Process.waitForProcess child
              pure $ case code of
                ExitFailure 4 -> Left MissingArtifact
                ExitFailure 5 -> Left ArtifactTooLarge
                ExitFailure 7 -> Left UnreadableArtifact
                _ -> failure ("no length received, " <> show code)
            else case BS8.readInteger header of
              Just (size, rest)
                | BS.length header == 16 && BS.null rest && BS8.all isDigit header ->
                    if size > 2147483648
                      then pure (Left ArtifactTooLarge)
                      else copyBytes source child (fromInteger size) (fromInteger size) Hash.hashInit
              _ -> pure (failure "invalid artifact length")
  pure (fromMaybe (failure "transfer timed out after 600 seconds") result)
 where
  failure why = Left (TransferFailed (T.pack why))
  copyBytes source child size remaining context
    | remaining == (0 :: Int64) = do
        trailer <- BS.hGet source 65
        let
          digest = show (Hash.hashFinalize context :: Hash.Digest Hash.SHA256)
        if trailer /= BS8.pack digest
          then pure (failure "incomplete transfer or SHA-256 mismatch")
          else do
            code <- Process.waitForProcess child
            pure $ case code of
              ExitSuccess -> Right (size, T.pack digest)
              _ -> failure ("transfer failed after payload: " <> show code)
    | otherwise = do
        chunk <- BS.hGetSome source (fromIntegral (min 65536 remaining))
        if BS.null chunk
          then pure (failure ("transfer interrupted with " <> show remaining <> " bytes remaining"))
          else do
            BS.hPut destination chunk
            next <- evaluate (Hash.hashUpdate context chunk)
            copyBytes source child size (remaining - fromIntegral (BS.length chunk)) next

ranOk :: T.Text -> Either T.Text RunResult -> Either T.Text ()
ranOk what result =
  case result of
    Left code -> Left (what <> T.pack ": " <> code)
    Right r
      | resultOutcome r == Exited 0 -> Right ()
      | otherwise ->
          Left (what <> T.pack ": " <> T.pack (show (resultOutcome r)) <> T.pack " " <> T.take 400 (TE.decodeUtf8With lenientDecode (resultStderr r)))

{- | One command in the VM over SSH, its argument vector quoted for the VM's
shell (SSH joins its arguments into one command line).
-}
ssh :: VmName -> [T.Text] -> Maybe BS.ByteString -> Int -> Int -> IO (Either T.Text RunResult)
ssh name remote input millis outputLimit = do
  cancel <- newCancel
  let
    spec =
      RunSpec
        { runArgv = fmap T.pack ("ssh" : sshArguments name remote)
        , runDirectory = T.pack "/"
        , runEnvironment = runnerEnvironment (T.pack "/tmp")
        , runLimits = Limits {limitWallMillis = millis, limitStdoutBytes = outputLimit, limitStderrBytes = 262144}
        }
  maybe (runDirect cancel spec) (runDirectInput cancel spec) input

-- | One argument for a POSIX shell: single-quoted, each quote closed, escaped and reopened.
shellQuote :: T.Text -> T.Text
shellQuote text =
  T.pack "'" <> T.replace (T.pack "'") (T.pack "'\\''") text <> T.pack "'"
