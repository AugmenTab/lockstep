{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeFamilies #-}

{- | Opening and ending sessions.

The launcher mints a one-time grant and opens @/session/new#<grant>@. The
fragment never reaches a server; the page's script posts the grant to
@/session@, which redeems it once and answers with the session cookie
(HttpOnly, SameSite=Strict). Reaching the service from this computer is not
enough to use it.
-}
module Lockstep.Routes.Session
  ( SessionNew (..)
  , sessionNew
  , SessionCreate (..)
  , sessionCreate
  , SessionEnded (..)
  , sessionEnded
  , SessionRevoke (..)
  , sessionRevoke
  ) where

import Beeline.Routing qualified as R
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Render.ByteString (renderLazyHTML)
import Data.Bifunctor (first)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Network.HTTP.Types qualified as HTTP
import Orb qualified

import Lockstep.Components.Page (bareDocument)
import Lockstep.Components.Pages (sessionEndedPage, sessionOpeningPage)
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession, Public, mkOwnerSession, mkPublic)
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Respond (PageResponses, pageResponses)
import Lockstep.Session (Owner (..), expiredSessionCookie, redeemLaunchGrant, revokeSessions, sessionCookie, setCookieHeader)
import Lockstep.Types (Lockstep)
import Lockstep.Validation qualified as V

data SessionNew = SessionNew

sessionNew :: R.Router r => R.Builder r SessionNew SessionNew
sessionNew =
  Common.sessionNewPath SessionNew

instance Orb.HasHandler SessionNew where
  type HandlerResponses SessionNew = PageResponses
  type HandlerPermissionAction SessionNew = Public
  type HandlerMonad SessionNew = Lockstep

  routeHandler =
    Orb.Handler
      { Orb.handlerId = "Session.New"
      , Orb.requestBody = Orb.EmptyRequestBody
      , Orb.requestQuery = Orb.EmptyRequestQuery
      , Orb.requestHeaders = Orb.EmptyRequestHeaders
      , Orb.handlerResponseBodies = pageResponses
      , Orb.mkPermissionAction = mkPublic
      , Orb.handleRequest = \_ () ->
          Orb.return200 (bareDocument (T.pack "Opening Lockstep") sessionOpeningPage)
      }

data SessionCreate = SessionCreate

sessionCreate :: R.Router r => R.Builder r SessionCreate SessionCreate
sessionCreate =
  Common.sessionPath SessionCreate

type SessionCreateResponses =
  '[ Orb.Response204
   , Orb.Response400 Orb.BadRequestMessage
   , Orb.Response403 E.HTML
   , Orb.Response422 E.HTML
   , Orb.Response500 Orb.InternalServerError
   ]

instance Orb.HasHandler SessionCreate where
  type HandlerRequestBody SessionCreate = T.Text
  type HandlerResponses SessionCreate = SessionCreateResponses
  type HandlerPermissionAction SessionCreate = Public
  type HandlerMonad SessionCreate = Lockstep

  routeHandler =
    Orb.Handler
      { Orb.handlerId = "Session.Create"
      , Orb.requestBody = Orb.FormDataRequestBody (first (const ended) . V.runValidator (V.required F.tokenField V.text))
      , Orb.requestQuery = Orb.EmptyRequestQuery
      , Orb.requestHeaders = Orb.EmptyRequestHeaders
      , Orb.handlerResponseBodies =
          Orb.responseBodies
            . Orb.addResponse204
            . Orb.addResponseSchema400 Orb.badRequestMessageSchema
            . Orb.addResponseBody403 Orb.textHtml renderLazyHTML
            . Orb.addResponseBody422 Orb.textHtml renderLazyHTML
            . Orb.addResponseSchema500 Orb.internalServerErrorSchema
            $ Orb.noResponseBodies
      , Orb.mkPermissionAction = mkPublic
      , Orb.handleRequest = \req () -> do
          redeemed <- redeemLaunchGrant (Orb.reqBody req)
          case redeemed of
            Nothing -> Orb.return403 ended
            Just token ->
              Orb.return204WithHeaders [(setCookieHeader, sessionCookie token)] Orb.NoContent
      }

ended :: E.HTML
ended =
  bareDocument (T.pack "Session ended") sessionEndedPage

data SessionEnded = SessionEnded

sessionEnded :: R.Router r => R.Builder r SessionEnded SessionEnded
sessionEnded =
  Common.sessionEndedPath SessionEnded

instance Orb.HasHandler SessionEnded where
  type HandlerResponses SessionEnded = PageResponses
  type HandlerPermissionAction SessionEnded = Public
  type HandlerMonad SessionEnded = Lockstep

  routeHandler =
    Orb.Handler
      { Orb.handlerId = "Session.Ended"
      , Orb.requestBody = Orb.EmptyRequestBody
      , Orb.requestQuery = Orb.EmptyRequestQuery
      , Orb.requestHeaders = Orb.EmptyRequestHeaders
      , Orb.handlerResponseBodies = pageResponses
      , Orb.mkPermissionAction = mkPublic
      , Orb.handleRequest = \_ () -> Orb.return200 ended
      }

-- | Ends every session of the owner, this one included.
data SessionRevoke = SessionRevoke

sessionRevoke :: R.Router r => R.Builder r SessionRevoke SessionRevoke
sessionRevoke =
  Common.sessionRevokePath SessionRevoke

instance Orb.HasHandler SessionRevoke where
  type HandlerResponses SessionRevoke = PageResponses
  type HandlerPermissionAction SessionRevoke = OwnerSession
  type HandlerMonad SessionRevoke = Lockstep

  routeHandler =
    Orb.Handler
      { Orb.handlerId = "Session.Revoke"
      , Orb.requestBody = Orb.EmptyRequestBody
      , Orb.requestQuery = Orb.EmptyRequestQuery
      , Orb.requestHeaders = Orb.EmptyRequestHeaders
      , Orb.handlerResponseBodies = pageResponses
      , Orb.mkPermissionAction = mkOwnerSession
      , Orb.handleRequest = \_ owner -> do
          revokeSessions (DB.entityKey (ownerHuman owner))
          Orb.return303WithHeaders
            [ (HTTP.hLocation, TE.encodeUtf8 (Common.linkText Common.sessionEndedLink))
            , (setCookieHeader, expiredSessionCookie)
            ]
            Orb.NoContent
      }
