{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeFamilies #-}

{- | The project's Bard, for the person signed in: their catch-up page,
asking for a briefing, one briefing, cancelling it, checking in, and the
briefing as a text file.
-}
module Lockstep.Routes.Bard
  ( BardGet (..)
  , bardGet
  , BriefingsPost (..)
  , briefingsPost
  , BriefingGet (..)
  , briefingGet
  , BriefingActionPost (..)
  , briefingActionPost
  , BriefingTextGet (..)
  , briefingTextGet
  ) where

import Beeline.Routing qualified as R
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Render.ByteString (renderLazyHTML)
import Data.ByteString.Char8 qualified as BS8
import Data.ByteString.Lazy qualified as LBS
import Data.CaseInsensitive qualified as CI
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Orb qualified
import Text.Show (show)

import Lockstep.Bard (acknowledgeBriefing, askBriefing, briefingOf, cancelBriefing, loadBard)
import Lockstep.Components.Page (Active (..))
import Lockstep.Components.Pages (ProjectTab (..), projectPage)
import Lockstep.Data.Bard (Briefing (..))
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession, mkOwnerSession)
import Lockstep.Kernel.Identity (BriefingId, ProjectId)
import Lockstep.Projects (ProjectView (..), loadProject)
import Lockstep.Routes.Common (BriefingAction (..))
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Respond (PageResponses, Respond, formHandler, notFound, ownerHandler, ownerPage, redirect, viewName, withProject)
import Lockstep.Session (Owner (..))
import Lockstep.Types (Lockstep)
import Lockstep.Validation qualified as V

bardPage :: (E.HTML -> Respond) -> Owner -> ProjectView -> ProjectTab -> Maybe (Bool, T.Text) -> Respond
bardPage status owner view tab message =
  status
    =<< ownerPage
      owner
      (ActiveProject (DB.entityKey (viewProject view)))
      (viewName view)
      [T.pack "Projects", viewName view, T.pack "Catch me up"]
      Nothing
      (projectPage view tab message)

bardResponse :: (E.HTML -> Respond) -> Owner -> ProjectId -> Maybe (Bool, T.Text) -> Respond
bardResponse status owner project message =
  withProject owner project $ \view -> do
    bard <- loadBard (DB.entityKey (ownerHuman owner)) project
    bardPage status owner view (BardTab bard) message

briefingResponse :: (E.HTML -> Respond) -> Owner -> ProjectId -> BriefingId -> Maybe (Bool, T.Text) -> Respond
briefingResponse status owner project key message =
  withProject owner project $ \view -> do
    let
      human = DB.entityKey (ownerHuman owner)
    found <- briefingOf human project key
    case found of
      Nothing -> notFound owner
      Just briefing -> do
        bard <- loadBard human project
        bardPage status owner view (BriefingTab bard briefing) message

newtype BardGet
  = BardGet {bardProject :: ProjectId}

bardGet :: R.Router r => R.Builder r BardGet BardGet
bardGet =
  Common.bardPath BardGet bardProject

instance Orb.HasHandler BardGet where
  type HandlerResponses BardGet = PageResponses
  type HandlerPermissionAction BardGet = OwnerSession
  type HandlerMonad BardGet = Lockstep

  routeHandler =
    ownerHandler "Bard.Page" $ \req owner ->
      bardResponse Orb.return200 owner (bardProject (Orb.reqRoute req)) Nothing

newtype BriefingsPost
  = BriefingsPost {briefingsProject :: ProjectId}

briefingsPost :: R.Router r => R.Builder r BriefingsPost BriefingsPost
briefingsPost =
  Common.bardPath BriefingsPost briefingsProject

instance Orb.HasHandler BriefingsPost where
  type HandlerRequestBody BriefingsPost = T.Text
  type HandlerResponses BriefingsPost = PageResponses
  type HandlerPermissionAction BriefingsPost = OwnerSession
  type HandlerMonad BriefingsPost = Lockstep

  routeHandler =
    formHandler "Bard.Ask" (V.optionalText F.topicField) $ \req owner -> do
      let
        project = briefingsProject (Orb.reqRoute req)
      withProject owner project $ \_ -> do
        asked <- askBriefing (DB.entityKey (ownerHuman owner)) project (Orb.reqBody req)
        case asked of
          Right key -> redirect (Common.briefingLink project key)
          Left reason -> bardResponse Orb.return409 owner project (Just (True, reason))

data BriefingGet
  = BriefingGet
  { briefingGetProject :: ProjectId
  , briefingGetBriefing :: BriefingId
  }

briefingGet :: R.Router r => R.Builder r BriefingGet BriefingGet
briefingGet =
  Common.briefingPath BriefingGet briefingGetProject briefingGetBriefing

instance Orb.HasHandler BriefingGet where
  type HandlerResponses BriefingGet = PageResponses
  type HandlerPermissionAction BriefingGet = OwnerSession
  type HandlerMonad BriefingGet = Lockstep

  routeHandler =
    ownerHandler "Bard.Briefing" $ \req owner -> do
      let
        route = Orb.reqRoute req
      briefingResponse Orb.return200 owner (briefingGetProject route) (briefingGetBriefing route) Nothing

data BriefingActionPost
  = BriefingActionPost
  { actionProject :: ProjectId
  , actionBriefing :: BriefingId
  , actionChoice :: BriefingAction
  }

briefingActionPost :: R.Router r => R.Builder r BriefingActionPost BriefingActionPost
briefingActionPost =
  Common.briefingActionPath BriefingActionPost actionProject actionBriefing actionChoice

instance Orb.HasHandler BriefingActionPost where
  type HandlerRequestBody BriefingActionPost = ()
  type HandlerResponses BriefingActionPost = PageResponses
  type HandlerPermissionAction BriefingActionPost = OwnerSession
  type HandlerMonad BriefingActionPost = Lockstep

  routeHandler =
    formHandler "Bard.Action" (V.valid ()) $ \req owner -> do
      let
        route = Orb.reqRoute req
        project = actionProject route
        key = actionBriefing route
        human = DB.entityKey (ownerHuman owner)
      withProject owner project $ \_ -> do
        done <-
          case actionChoice route of
            CancelBriefing -> cancelBriefing human key
            CheckInBriefing -> acknowledgeBriefing human project key
        case done of
          Right () -> redirect (Common.briefingLink project key)
          Left reason -> briefingResponse Orb.return409 owner project key (Just (True, reason))

data BriefingTextGet
  = BriefingTextGet
  { textProject :: ProjectId
  , textBriefing :: BriefingId
  }

briefingTextGet :: R.Router r => R.Builder r BriefingTextGet BriefingTextGet
briefingTextGet =
  Common.briefingTextPath BriefingTextGet textProject textBriefing

type TextResponses =
  '[ Orb.Response200 LBS.ByteString
   , Orb.Response303 Orb.NoContent
   , Orb.Response404 E.HTML
   , Orb.Response500 Orb.InternalServerError
   ]

-- | A complete briefing of the person's, as a plain text file with what it covered.
instance Orb.HasHandler BriefingTextGet where
  type HandlerResponses BriefingTextGet = TextResponses
  type HandlerPermissionAction BriefingTextGet = OwnerSession
  type HandlerMonad BriefingTextGet = Lockstep

  routeHandler =
    Orb.Handler
      { Orb.handlerId = "Bard.Text"
      , Orb.requestBody = Orb.EmptyRequestBody
      , Orb.requestQuery = Orb.EmptyRequestQuery
      , Orb.requestHeaders = Orb.EmptyRequestHeaders
      , Orb.handlerResponseBodies =
          Orb.responseBodies
            . Orb.addResponseBody200 (BS8.pack "text/plain; charset=utf-8") id
            . Orb.addResponseBody303 Orb.textPlain (const mempty)
            . Orb.addResponseBody404 Orb.textHtml renderLazyHTML
            . Orb.addResponseSchema500 Orb.internalServerErrorSchema
            $ Orb.noResponseBodies
      , Orb.mkPermissionAction = mkOwnerSession
      , Orb.handleRequest = \req owner -> do
          let
            route = Orb.reqRoute req
            project = textProject route
          view <- loadProject (DB.entityKey (ownerWorkspace owner)) project
          found <- maybe (pure Nothing) (const (briefingOf (DB.entityKey (ownerHuman owner)) project (textBriefing route))) view
          case (view, fmap DB.entity found) of
            (Just v, Just b) | Just text <- briefingOutput b -> do
              let
                heading =
                  T.unlines
                    [ (if T.null (briefingTopic b) then T.pack "Catch-up briefing: " else T.pack "Briefing (" <> briefingTopic b <> T.pack "): ") <> viewName v
                    , T.pack "Covers events " <> number (briefingFrom b + 1) <> T.pack " to " <> number (briefingTo b) <> T.pack ", as captured when it was asked for."
                    , T.pack ""
                    ]
              Orb.return200WithHeaders
                [(CI.mk (BS8.pack "Content-Disposition"), BS8.pack "attachment; filename=\"briefing.txt\"")]
                (LBS.fromStrict (TE.encodeUtf8 (heading <> text)))
            _ -> Orb.return404 =<< missing owner
      }

number :: Integral a => a -> T.Text
number n =
  T.pack (show (toInteger n))

missing :: Owner -> Lockstep E.HTML
missing owner =
  ownerPage
    owner
    ActiveNone
    (T.pack "Not found")
    [T.pack "Not found"]
    Nothing
    [E.div [] [E.h1 [] [E.text (T.pack "Not found")], E.p [] [E.text (T.pack "There is no such complete briefing of yours.")]]]
