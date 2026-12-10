{- | Places where a test can hold the real service process, to kill it at
exactly that moment (R2 carry-forward: interruption by a real process's
death, not a cancelled thread).

When the environment variable @LOCKSTEP_SYNC@ names a directory holding
@NAME.hold@, the service writes @NAME.reached@ there and waits until the hold
is removed. The launcher never sets @LOCKSTEP_SYNC@, so in an installation
this does nothing.
-}
module Lockstep.Effects.Sync
  ( SyncPoint (..)
  , syncPoint
  ) where

import Control.Concurrent (threadDelay)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Flipstone.Prelude
import System.Directory (doesFileExist)
import System.Environment (lookupEnv)
import System.IO (FilePath)

-- | The places a test may hold the service at.
data SyncPoint
  = -- | a folder's authorization is written, its transaction not yet committed
    AuthorizationOpen
  | -- | a folder's authorization is committed, not yet published to the launcher
    AuthorizationCommitted

syncName :: SyncPoint -> FilePath
syncName point =
  case point of
    AuthorizationOpen -> "authorization-open"
    AuthorizationCommitted -> "authorization-committed"

-- | Holds here while a test asks for it (see the module's description).
syncPoint :: MonadIO m => SyncPoint -> m ()
syncPoint point =
  liftIO $ do
    directory <- lookupEnv "LOCKSTEP_SYNC"
    for_ directory $ \d -> do
      let
        hold = d <> "/" <> syncName point <> ".hold"
        wait = do
          held <- doesFileExist hold
          when held (threadDelay 100000 >> wait)
      held <- doesFileExist hold
      when held $ do
        BS.writeFile (d <> "/" <> syncName point <> ".reached") BS.empty
        wait
