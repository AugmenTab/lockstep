{- | Filesystem checks shared by the Supervisor's writes into a working tree
(the Git snapshot and the engine's extra files), and the identity of a
directory as this process sees it.
-}
module Lockstep.Foundation.Filesystem
  ( linkedOrUnreadable
  , directoryIdentity
  ) where

import Control.Exception (IOException, try)
import Data.Text qualified as T
import Flipstone.Prelude
import System.Directory (pathIsSymbolicLink)
import System.IO (FilePath)
import System.IO.Error (isDoesNotExistError)
import System.Posix.Files (deviceID, fileID, getSymbolicLinkStatus, isDirectory)
import Text.Show (show)

{- | Whether a path on the way to a write must stop it: it is a symbolic
link, or it cannot be checked. A path that is not there yet is no link; any
other failure to check it fails closed.
-}
linkedOrUnreadable :: FilePath -> IO Bool
linkedOrUnreadable path = do
  checked <- try (pathIsSymbolicLink path)
  pure $
    case checked of
      Right isLink -> isLink
      Left e -> not (isDoesNotExistError e)

{- | The device and inode of a directory (not through a link), as this
process sees them; nothing for anything else. These numbers stay the same for
one directory while it exists, so the same numbers seen twice, with no other
directory made there in between, are the same directory. They are not the
host's numbers and need not survive a restart of the service.
-}
directoryIdentity :: FilePath -> IO (Maybe T.Text)
directoryIdentity path = do
  status <- try (getSymbolicLinkStatus path)
  pure $
    case status of
      Right s | isDirectory s -> Just (T.pack (show (deviceID s) <> ":" <> show (fileID s)))
      Right _ -> Nothing
      Left (_ :: IOException) -> Nothing
