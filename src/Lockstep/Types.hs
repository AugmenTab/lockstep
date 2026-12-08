{-# LANGUAGE QuasiQuotes #-}
{-# LANGUAGE RoleAnnotations #-}

-- | The request-handling monad: a ReaderT over the application context, with Orville's state.
module Lockstep.Types
  ( Lockstep
  , runLockstep
  , AppContext (..)
  , getConfig
  , log
  ) where

import Control.Exception.Safe (MonadCatch, MonadThrow)
import Control.Monad.Reader (MonadReader, ReaderT, asks, local, runReaderT)
import Data.String.Interpolate qualified as Interpolate
import Flipstone.Prelude
import Network.Wai qualified as Wai
import Orb qualified
import Orville.PostgreSQL qualified as O
import System.Log.FastLogger qualified as FL
import Text.Show (show)
import UnliftIO (MonadUnliftIO)

import Lockstep.Config qualified as Config

type role Lockstep nominal

newtype Lockstep a
  = Lockstep
  { unLockstep :: ReaderT AppContext IO a
  }
  deriving
    ( Applicative
    , Functor
    , Monad
    , MonadCatch
    , MonadIO
    , MonadReader AppContext
    , MonadThrow
    , MonadUnliftIO
    , O.MonadOrville
    , O.MonadOrvilleControl
    )

instance Orb.HasLogger Lockstep where
  log exception =
    log $ "EXCEPTION " <> show exception

instance Orb.HasRequest Lockstep where
  request = asks request

instance Orb.HasRespond Lockstep where
  respond = asks respond

instance O.HasOrvilleState Lockstep where
  askOrvilleState =
    asks orvilleState

  localOrvilleState fn =
    local $ \ctx ->
      ctx {orvilleState = fn (orvilleState ctx)}

runLockstep :: AppContext -> Lockstep a -> IO a
runLockstep ctx action =
  runReaderT (unLockstep action) ctx

data AppContext
  = AppContext
  { config :: Config.SystemConfig
  , orvilleState :: O.OrvilleState
  , request :: Wai.Request
  , respond :: Wai.Response -> IO Wai.ResponseReceived
  , logger :: FL.LogStr -> IO ()
  }

getConfig :: (Config.SystemConfig -> a) -> Lockstep a
getConfig getter =
  asks (getter . config)

log :: FL.ToLogStr msg => msg -> Lockstep ()
log msg = do
  appLogger <- asks logger
  liftIO . appLogger $ FL.toLogStr msg <> [Interpolate.i|\n|]
