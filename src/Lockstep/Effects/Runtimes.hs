{- | The provider accounts' runtimes, as the service asks the launcher for
them: it publishes @providers.desired@ in its state directory (a first line
@request TAB id@, then @runtime TAB NAME TAB PROVIDER TAB ACCOUNT@ per
account, ACCOUNT its durable identity) and the launcher's watcher starts each
one named that is not running, over a credentials volume bound to that account
and installation (a volume bound to anything else is refused), stops every
other one, and answers in @providers.status@ (@ok TAB NAME@ or
@error TAB NAME TAB REASON@) for exactly that request.

The service names every account that is connected or has an invocation not
known to have ended, so the launcher never stops a runtime whose process may
still run; a request is written only when that list changes.
-}
module Lockstep.Effects.Runtimes
  ( requestRuntimes
  , runtimeState
  ) where

import Control.Exception (IOException, try)
import Control.Monad (unless)
import Data.ByteString qualified as BS
import Data.List qualified as L
import Data.Maybe (isJust)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import GHC.Clock (getMonotonicTimeNSec)
import System.Directory (renameFile)
import System.IO (FilePath)
import Text.Show (show)

import Lockstep.Kernel.Provider (Runtime (..), providerText)

desiredPath :: FilePath -> FilePath
desiredPath stateDirectory =
  stateDirectory <> "/providers.desired"

readLines :: FilePath -> IO [[T.Text]]
readLines path = do
  read' <- try (BS.readFile path)
  pure $ case read' of
    Left (_ :: IOException) -> []
    Right bytes -> fmap (T.splitOn (T.pack "\t")) (T.lines (TE.decodeUtf8With lenientDecode bytes))

runtimeLine :: Runtime -> [T.Text]
runtimeLine runtime =
  [T.pack "runtime", runtimeName runtime, providerText (runtimeProvider runtime), runtimeAccount runtime]

-- | Asks for exactly these runtimes, as a new request, unless they are what is asked for already.
requestRuntimes :: FilePath -> [Runtime] -> IO ()
requestRuntimes stateDirectory runtimes = do
  current <- readLines (desiredPath stateDirectory)
  let
    wanted = L.sort (fmap runtimeLine (L.nub runtimes))
    asked = L.sort [l | l@(k : _) <- current, k == T.pack "runtime"]
  unless (wanted == asked && not (L.null current)) $ do
    stamp <- getMonotonicTimeNSec
    let
      body = T.unlines ((T.pack "request\t" <> T.pack (show stamp)) : fmap (T.intercalate (T.pack "\t")) wanted)
      target = desiredPath stateDirectory
    BS.writeFile (target <> ".partial") (TE.encodeUtf8 body)
    renameFile (target <> ".partial") target

{- | Whether the account's runtime is running, as the launcher last said for
the current request: Right once it said so; otherwise why nothing is sent on
the account yet.
-}
runtimeState :: FilePath -> Runtime -> IO (Either T.Text ())
runtimeState stateDirectory runtime = do
  desired <- readLines (desiredPath stateDirectory)
  status <- readLines (stateDirectory <> "/providers.status")
  let
    requestOf rows = case rows of
      [k, r] : _ | k == T.pack "request" -> Just r
      _ -> Nothing
    asked = runtimeLine runtime `L.elem` desired
    current = isJust (requestOf desired) && requestOf desired == requestOf status
    running = L.or [v == T.pack "ok" | v : name : _ <- status, name == runtimeName runtime]
    failed = [T.intercalate (T.pack " ") rest | v : name : rest <- status, v == T.pack "error", name == runtimeName runtime]
  pure $ case failed of
    _ | not asked -> Left (T.pack "Waiting: the account's runtime has not been asked for yet.")
    _ | not current -> Left (T.pack "Waiting: the account's runtime is starting.")
    reason : _ -> Left (T.pack "Waiting: the account's runtime could not start (" <> reason <> T.pack "). Run ./lockstep diagnose.")
    [] | running -> Right ()
    [] -> Left (T.pack "Waiting: the account's runtime is starting.")
