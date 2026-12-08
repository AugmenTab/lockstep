{-# LANGUAGE DataKinds #-}
{-# LANGUAGE EmptyCase #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE UndecidableInstances #-}

{- | Who may call a handler (Artificer's permission actions). Every page and
change needs the owner's session: a valid, unexpired, unrevoked session cookie.
Reaching the service from this computer is not enough. Without a session the
person is sent to a page that says how to open Lockstep again.
-}
module Lockstep.Handler
  ( OwnerSession (..)
  , mkOwnerSession
  , SessionRequired (..)
  , Public (..)
  , mkPublic
  , Never
  , sessionToken
  ) where

import Control.Monad.Reader (asks)
import Data.ByteString qualified as BS
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import Network.HTTP.Types qualified as HTTP
import Network.Wai qualified as Wai
import Orb qualified
import Web.Cookie qualified as Cookie

import Lockstep.Routes.Common qualified as Common
import Lockstep.Session (Owner, sessionCookieName, sessionForToken)
import Lockstep.Types (AppContext (request), Lockstep)

data OwnerSession = OwnerSession

mkOwnerSession :: Orb.HandlerRequest route -> OwnerSession
mkOwnerSession _ =
  OwnerSession

instance Orb.PermissionAction OwnerSession where
  type PermissionActionResult OwnerSession = Owner
  type PermissionActionError OwnerSession = SessionRequired
  type PermissionActionMonad OwnerSession = Lockstep

  checkPermissionAction OwnerSession = do
    req <- asks request
    case sessionToken req of
      Nothing -> pure (Left SessionRequired)
      Just token -> maybe (Left SessionRequired) Right <$> sessionForToken token

-- | The session cookie's value, if the request carries one.
sessionToken :: Wai.Request -> Maybe T.Text
sessionToken req = do
  header <- L.lookup HTTP.hCookie (Wai.requestHeaders req)
  value <- L.lookup sessionCookieName (Cookie.parseCookies header)
  if BS.null value then Nothing else Just (TE.decodeUtf8With lenientDecode value)

data SessionRequired = SessionRequired

instance Orb.PermissionError SessionRequired where
  type
    PermissionErrorConstraints SessionRequired tags =
      Orb.HasResponseCodeWithType tags "303" Orb.NoContent

  type
    PermissionErrorMonad SessionRequired =
      Lockstep

  returnPermissionError SessionRequired =
    Orb.return303WithHeaders
      [(HTTP.hLocation, TE.encodeUtf8 (Common.linkText Common.sessionEndedLink))]
      Orb.NoContent

-- | Pages anyone may open: opening a session, the health check, assets.
data Public = Public

mkPublic :: Orb.HandlerRequest route -> Public
mkPublic _ =
  Public

-- | A permission that cannot fail.
data Never

instance Orb.PermissionAction Public where
  type PermissionActionResult Public = ()
  type PermissionActionError Public = Never
  type PermissionActionMonad Public = Lockstep

  checkPermissionAction Public =
    pure (Right ())

instance Orb.PermissionError Never where
  type PermissionErrorConstraints Never _tags = ()
  type PermissionErrorMonad Never = Lockstep

  returnPermissionError never =
    case never of {}
