{- | The service's side of the execution VMs (the launcher's side is
@runtime/vm/vms.sh@).

The service asks the launcher for the VMs it needs by writing
@vms.desired@ in its state directory and reads the answer in @vms.status@.
It then reaches each VM over SSH with the key and pinned host keys the
launcher mounts read-only at @/vm@, and runs only Lockstep's own programs
there: the guest executor for a tool call, a workspace restore or collection,
and a check's command as the unprivileged user @check@. Nothing a VM prints is
trusted beyond being data: the exit status the service relies on is the one
SSH reports for the command it ran.
-}
module Lockstep.Effects.Vm
  ( VmName
  , vmNameText
  , developmentVm
  , verifierVm
  , VmSpec (..)
  , developmentSpec
  , verifierSpec
  , requestVms
  , vmStarted
  , vmsAnswered
  , waitReachable
  , Workspace (..)
  , workspacePath
  , restoreWorkspace
  , collectWorkspace
  , ignoredOutputs
  , toolCall
  , cancelToolCall
  , runCheck
  , fetchFile
  , shellQuote
  ) where

import Control.Concurrent (threadDelay)
import Data.ByteString qualified as BS
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import GHC.Clock (getMonotonicTimeNSec)
import System.Directory (doesFileExist, renameFile)
import System.IO (FilePath)
import Text.Show (show)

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

-- | The installation's one verification slot.
verifierVm :: VmName
verifierVm =
  VmName (T.pack "verify")

data VmSpec
  = VmSpec
  { specKind :: T.Text
  , specName :: VmName
  , specCpus :: Int
  , specMemoryMib :: Int
  , specDiskGib :: Int
  }

{- | Two virtual CPUs, 2 GiB, a 16 GiB copy-on-write disk: measured enough for
the guest (about 220 MiB used after boot) and a small project's tools, far
below the 8 GiB the earlier runtime reserved (R2 VM measurements).
-}
developmentSpec :: ProjectId -> VmSpec
developmentSpec project =
  VmSpec (T.pack "dev") (developmentVm project) 2 2048 16

verifierSpec :: VmSpec
verifierSpec =
  VmSpec (T.pack "verify") verifierVm 2 2048 16

{- | Asks the launcher for exactly these VMs (every other one is stopped), as
a new request; its id is returned.
-}
requestVms :: FilePath -> [VmSpec] -> IO T.Text
requestVms stateDirectory specs = do
  stamp <- getMonotonicTimeNSec
  let
    request = T.pack (show stamp)
    line spec =
      T.intercalate
        (T.pack "\t")
        [specKind spec, vmNameText (specName spec), T.pack (show (specCpus spec)), T.pack (show (specMemoryMib spec)), T.pack (show (specDiskGib spec))]
    body = T.unlines ((T.pack "request\t" <> request) : fmap line specs)
    target = stateDirectory <> "/vms.desired"
  BS.writeFile (target <> ".partial") (TE.encodeUtf8 body)
  renameFile (target <> ".partial") target
  pure request

{- | The launcher's answer for the request about the VM: @Right True@ once it
was started, @Left@ the reason it could not be, @Right False@ while the
request has not been answered.
-}
vmStarted :: FilePath -> T.Text -> VmName -> IO (Either T.Text Bool)
vmStarted stateDirectory request name = do
  let
    path = stateDirectory <> "/vms.status"
  exists <- doesFileExist path
  if not exists
    then pure (Right False)
    else do
      lines' <- T.lines . TE.decodeUtf8With lenientDecode <$> BS.readFile path
      let
        fields = fmap (T.splitOn (T.pack "\t")) lines'
      pure $ case fields of
        [k, r] : rest
          | k == T.pack "request" && r == request ->
              case L.find (\f -> L.take 2 f == [T.pack "vm", vmNameText name]) rest of
                Just (_ : _ : state : detail) | state == T.pack "started" -> Right True | otherwise -> Left (T.intercalate (T.pack " ") detail)
                _ -> Left (T.pack "the launcher did not start it")
        _ -> Right False

-- | Whether the launcher has answered the request (applied it: every VM it does not name is stopped).
vmsAnswered :: FilePath -> T.Text -> IO Bool
vmsAnswered stateDirectory request = do
  let
    path = stateDirectory <> "/vms.status"
  exists <- doesFileExist path
  if not exists
    then pure False
    else do
      contents <- TE.decodeUtf8With lenientDecode <$> BS.readFile path
      pure (L.take 1 (T.lines contents) == [T.pack "request\t" <> request])

-- | Waits until the VM answers over SSH (its first boot can take a minute), or the time runs out.
waitReachable :: VmName -> Int -> IO (Either T.Text ())
waitReachable name seconds = do
  started <- getMonotonicTimeNSec
  let
    deadline = started + fromIntegral seconds * 1000000000
    loop = do
      result <- ssh name [T.pack "cloud-init", T.pack "status", T.pack "--wait"] Nothing 600000 65536
      case result of
        Right r | resultOutcome r == Exited 0 || resultOutcome r == Exited 2 -> pure (Right ())
        _ -> do
          now <- getMonotonicTimeNSec
          if now > deadline
            then pure (Left (T.pack "the VM did not become reachable in time"))
            else threadDelay 3000000 >> loop
  loop

-- | Where a role works in a VM.
data Workspace
  = -- | the development VM's persistent workspace, as user @lockstep@
    DevelopmentWorkspace
  | -- | the verifier's workspace, owned by the unprivileged user @check@
    CheckWorkspace

workspacePath :: Workspace -> T.Text
workspacePath workspace =
  T.pack $
    case workspace of
      DevelopmentWorkspace -> "/home/lockstep/work"
      CheckWorkspace -> "/home/check/work"

-- | The guest executor, as the workspace's user.
guestExec :: Workspace -> [T.Text] -> [T.Text]
guestExec workspace args =
  case workspace of
    DevelopmentWorkspace -> [T.pack "python3", T.pack "/opt/lockstep/guest-exec"] <> args
    CheckWorkspace -> fmap T.pack ["sudo", "-n", "-u", "check", "-H", "python3", "/opt/lockstep/guest-exec"] <> args

{- | Replaces the workspace with exactly these frames
('Lockstep.Kernel.Candidate'), and records them as the workspace's own Git
baseline (every file, ignored or not), so the roles can see what they changed.
-}
restoreWorkspace :: VmName -> Workspace -> BS.ByteString -> IO (Either T.Text ())
restoreWorkspace name workspace frames = do
  result <- ssh name (guestExec workspace [T.pack "--restore", T.pack "--workspace", workspacePath workspace]) (Just frames) 600000 1048576
  pure (ranOk (T.pack "restore") result)

-- | The workspace as frames: every file Git would consider (tracked, and new files not ignored).
collectWorkspace :: VmName -> Workspace -> IO (Either T.Text BS.ByteString)
collectWorkspace name workspace = do
  result <- ssh name (guestExec workspace [T.pack "--collect", T.pack "--workspace", workspacePath workspace]) Nothing 600000 (64 * 1048576)
  pure (resultStdout <$ ranOk (T.pack "collect") result <*> result)

-- | The files Git ignores in the workspace (build outputs), as a person reads them; at most 200.
ignoredOutputs :: VmName -> Workspace -> IO [T.Text]
ignoredOutputs name workspace = do
  result <- ssh name (guestExec workspace [T.pack "--ignored", T.pack "--workspace", workspacePath workspace]) Nothing 120000 65536
  pure $ case result of
    Right r | resultOutcome r == Exited 0 -> L.take 200 (T.lines (TE.decodeUtf8With lenientDecode (resultStdout r)))
    _ -> []

{- | One tool call of a role, already checked against the role's tools, run
in the workspace: the guest executor's answer, or why there is none.
-}
toolCall :: VmName -> Workspace -> T.Text -> Int -> BS.ByteString -> IO (Either T.Text BS.ByteString)
toolCall name workspace op seconds request = do
  result <-
    ssh
      name
      ( guestExec
          workspace
          [ T.pack "--workspace"
          , workspacePath workspace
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

cancelToolCall :: VmName -> Workspace -> Int -> IO ()
cancelToolCall name workspace sequenceNumber =
  void (ssh name (guestExec workspace [T.pack "--cancel", T.pack (show sequenceNumber)]) Nothing 30000 4096)

{- | Runs a check's command in the verifier's workspace as @check@ (no
sudo), with bash, within the limit. The result is the one SSH reports.
-}
runCheck :: VmName -> T.Text -> Int -> IO (Either T.Text RunResult)
runCheck name command seconds =
  ssh
    name
    [ T.pack "sudo"
    , T.pack "-n"
    , T.pack "-u"
    , T.pack "check"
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

-- | A file of the verifier's workspace (an artifact a check built), at most 64 MiB.
fetchFile :: VmName -> T.Text -> IO (Either T.Text BS.ByteString)
fetchFile name path = do
  result <-
    ssh
      name
      (guestExec CheckWorkspace [T.pack "--fetch", path, T.pack "--workspace", workspacePath CheckWorkspace])
      Nothing
      120000
      (64 * 1048576)
  pure (resultStdout <$ ranOk (T.pack "fetch") result <*> result)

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
        { runArgv = [T.pack "ssh", T.pack "-F", T.pack "/vm/ssh_config", vmNameText name, T.pack "--", T.unwords (fmap shellQuote remote)]
        , runDirectory = T.pack "/"
        , runEnvironment = runnerEnvironment (T.pack "/tmp")
        , runLimits = Limits {limitWallMillis = millis, limitStdoutBytes = outputLimit, limitStderrBytes = 262144}
        }
  maybe (runDirect cancel spec) (runDirectInput cancel spec) input

-- | One argument for a POSIX shell: single-quoted, each quote closed, escaped and reopened.
shellQuote :: T.Text -> T.Text
shellQuote text =
  T.pack "'" <> T.replace (T.pack "'") (T.pack "'\\''") text <> T.pack "'"
