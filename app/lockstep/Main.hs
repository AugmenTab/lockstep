{- | The Lockstep service.

@lockstep serve@ runs the web service. @lockstep grant@ prints a one-time
token that opens a session; the launcher puts it in the address it opens, so
only someone who can run commands on this computer can sign in.

Both read the configuration file named by @LOCKSTEP_CONFIG@.
-}
module Main
  ( main
  ) where

import Control.Monad ((>=>))
import Data.Text qualified as T
import Data.Text.IO qualified as TIO
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import System.Environment (getArgs, lookupEnv)
import System.Exit (exitFailure)
import System.IO (hPutStrLn, stderr)

import Lockstep.Config qualified as Config
import Lockstep.Server (serve)
import Lockstep.Session (findOwner, mintLaunchGrant)

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["serve"] -> withConfig (serve >=> either failWith pure)
    ["grant"] -> withConfig grant
    _ -> failWith (T.pack "usage: lockstep serve | lockstep grant")

grant :: Config.SystemConfig -> IO ()
grant config = do
  pool <- O.createConnectionPool (Config.connectionOptions (Config.databaseConfig config))
  token <-
    O.runOrville pool $ do
      owner <- findOwner
      traverse mintLaunchGrant owner
  case token of
    Nothing -> failWith (T.pack "Lockstep has not finished starting. Wait for it to start, then try again.")
    Just t -> TIO.putStrLn t

withConfig :: (Config.SystemConfig -> IO ()) -> IO ()
withConfig run = do
  path <- lookupEnv "LOCKSTEP_CONFIG"
  case path of
    Nothing -> failWith (T.pack "LOCKSTEP_CONFIG is not set; it must name the configuration file the launcher writes.")
    Just p -> Config.loadSystemConfig p >>= either (failWith . T.pack . Config.renderConfigError) run

failWith :: T.Text -> IO a
failWith message = do
  hPutStrLn stderr (T.unpack message)
  exitFailure
