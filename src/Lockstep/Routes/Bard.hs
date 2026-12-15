{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeFamilies #-}

{- | The Bard, for the person signed in, of one project or of all their
projects: their catch-up page, asking for a briefing, one briefing,
cancelling it, checking in, and the briefing as a text file.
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
  , AllBardGet (..)
  , allBardGet
  , AllBriefingsPost (..)
  , allBriefingsPost
  , AllBriefingGet (..)
  , allBriefingGet
  , AllBriefingActionPost (..)
  , allBriefingActionPost
  , AllBriefingTextGet (..)
  , allBriefingTextGet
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
import Shrubbery qualified
import Text.Show (show)

import Lockstep.Bard (BardScope (..), Covered (..), acknowledgeBriefing, askBriefing, briefingCovers, briefingOf, cancelBriefing, loadAllBard, loadBard)
import Lockstep.Components.Bard (allBardPage, allBriefingPage)
import Lockstep.Components.Common (feedback)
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
    found <- briefingOf human (OneProject project) key
    case found of
      Nothing -> notFound owner
      Just briefing -> do
        bard <- loadBard human project
        covers <- briefingCovers human briefing
        bardPage status owner view (BriefingTab bard covers briefing) message

-- | The Bard of all the person's projects (their workspace's).
allScope :: Owner -> BardScope
allScope owner =
  AllProjects (DB.entityKey (ownerWorkspace owner))

allPage :: (E.HTML -> Respond) -> Owner -> Maybe (Bool, T.Text) -> [E.ChildHTML E.Division E.Division] -> Respond
allPage status owner message content =
  status
    =<< ownerPage
      owner
      ActiveHome
      (T.pack "Catch me up")
      [T.pack "Home", T.pack "Catch me up"]
      Nothing
      [E.div [] (feedback "feedback" message : content)]

allBardResponse :: (E.HTML -> Respond) -> Owner -> Maybe (Bool, T.Text) -> Respond
allBardResponse status owner message = do
  view <- loadAllBard (DB.entityKey (ownerHuman owner)) (DB.entityKey (ownerWorkspace owner))
  allPage status owner message (allBardPage view)

allBriefingResponse :: (E.HTML -> Respond) -> Owner -> BriefingId -> Maybe (Bool, T.Text) -> Respond
allBriefingResponse status owner key message = do
  let
    human = DB.entityKey (ownerHuman owner)
  found <- briefingOf human (allScope owner) key
  case found of
    Nothing -> notFound owner
    Just briefing -> do
      covers <- briefingCovers human briefing
      allPage status owner message (allBriefingPage covers briefing)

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
        asked <- askBriefing (DB.entityKey (ownerHuman owner)) (OneProject project) (Orb.reqBody req)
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
            CheckInBriefing -> acknowledgeBriefing human (OneProject project) key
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
          found <- maybe (pure Nothing) (const (briefingOf (DB.entityKey (ownerHuman owner)) (OneProject project) (textBriefing route))) view
          case (view, found) of
            (Just v, Just b) -> textFile owner (viewName v) b
            _ -> Orb.return404 =<< missing owner
      }

-- | A complete briefing as a text file: what it covered of each project, what it left out, then its text.
textFile :: Owner -> T.Text -> DB.Entity Briefing -> Lockstep (Shrubbery.TaggedUnion TextResponses)
textFile owner name entity =
  case briefingOutput (DB.entity entity) of
    Nothing -> Orb.return404 =<< missing owner
    Just text -> do
      let
        b = DB.entity entity
      covers <- briefingCovers (DB.entityKey (ownerHuman owner)) entity
      let
        heading =
          T.unlines $
            [(if T.null (briefingTopic b) then T.pack "Catch-up briefing: " else T.pack "Briefing (" <> briefingTopic b <> T.pack "): ") <> name]
              <> [T.pack "Covers " <> coveredName c <> T.pack ": events " <> number (coveredFrom c + 1) <> T.pack " to " <> number (coveredTo c) <> T.pack ", as captured when it was asked for." | c <- covers]
              <> maybe [] (\o -> T.pack "Not included:" : T.lines o) (briefingOmitted b)
              <> [T.pack ""]
      Orb.return200WithHeaders
        [(CI.mk (BS8.pack "Content-Disposition"), BS8.pack "attachment; filename=\"briefing.txt\"")]
        (LBS.fromStrict (TE.encodeUtf8 (heading <> text)))

-- The Bard of all projects --------------------------------------------------------------

data AllBardGet = AllBardGet

allBardGet :: R.Router r => R.Builder r AllBardGet AllBardGet
allBardGet =
  Common.allBardPath AllBardGet

instance Orb.HasHandler AllBardGet where
  type HandlerResponses AllBardGet = PageResponses
  type HandlerPermissionAction AllBardGet = OwnerSession
  type HandlerMonad AllBardGet = Lockstep

  routeHandler =
    ownerHandler "Bard.AllPage" $ \_ owner ->
      allBardResponse Orb.return200 owner Nothing

data AllBriefingsPost = AllBriefingsPost

allBriefingsPost :: R.Router r => R.Builder r AllBriefingsPost AllBriefingsPost
allBriefingsPost =
  Common.allBardPath AllBriefingsPost

instance Orb.HasHandler AllBriefingsPost where
  type HandlerRequestBody AllBriefingsPost = T.Text
  type HandlerResponses AllBriefingsPost = PageResponses
  type HandlerPermissionAction AllBriefingsPost = OwnerSession
  type HandlerMonad AllBriefingsPost = Lockstep

  routeHandler =
    formHandler "Bard.AskAll" (V.optionalText F.topicField) $ \req owner -> do
      asked <- askBriefing (DB.entityKey (ownerHuman owner)) (allScope owner) (Orb.reqBody req)
      case asked of
        Right key -> redirect (Common.allBriefingLink key)
        Left reason -> allBardResponse Orb.return409 owner (Just (True, reason))

newtype AllBriefingGet
  = AllBriefingGet {allBriefingGetBriefing :: BriefingId}

allBriefingGet :: R.Router r => R.Builder r AllBriefingGet AllBriefingGet
allBriefingGet =
  Common.allBriefingPath AllBriefingGet allBriefingGetBriefing

instance Orb.HasHandler AllBriefingGet where
  type HandlerResponses AllBriefingGet = PageResponses
  type HandlerPermissionAction AllBriefingGet = OwnerSession
  type HandlerMonad AllBriefingGet = Lockstep

  routeHandler =
    ownerHandler "Bard.AllBriefing" $ \req owner ->
      allBriefingResponse Orb.return200 owner (allBriefingGetBriefing (Orb.reqRoute req)) Nothing

data AllBriefingActionPost
  = AllBriefingActionPost
  { allActionBriefing :: BriefingId
  , allActionChoice :: BriefingAction
  }

allBriefingActionPost :: R.Router r => R.Builder r AllBriefingActionPost AllBriefingActionPost
allBriefingActionPost =
  Common.allBriefingActionPath AllBriefingActionPost allActionBriefing allActionChoice

instance Orb.HasHandler AllBriefingActionPost where
  type HandlerRequestBody AllBriefingActionPost = ()
  type HandlerResponses AllBriefingActionPost = PageResponses
  type HandlerPermissionAction AllBriefingActionPost = OwnerSession
  type HandlerMonad AllBriefingActionPost = Lockstep

  routeHandler =
    formHandler "Bard.AllAction" (V.valid ()) $ \req owner -> do
      let
        route = Orb.reqRoute req
        key = allActionBriefing route
        human = DB.entityKey (ownerHuman owner)
      done <-
        case allActionChoice route of
          CancelBriefing -> cancelBriefing human key
          CheckInBriefing -> acknowledgeBriefing human (allScope owner) key
      case done of
        Right () -> redirect (Common.allBriefingLink key)
        Left reason -> allBriefingResponse Orb.return409 owner key (Just (True, reason))

newtype AllBriefingTextGet
  = AllBriefingTextGet {allTextBriefing :: BriefingId}

allBriefingTextGet :: R.Router r => R.Builder r AllBriefingTextGet AllBriefingTextGet
allBriefingTextGet =
  Common.allBriefingTextPath AllBriefingTextGet allTextBriefing

-- | A complete briefing of all projects of the person's, as a plain text file with what it covered.
instance Orb.HasHandler AllBriefingTextGet where
  type HandlerResponses AllBriefingTextGet = TextResponses
  type HandlerPermissionAction AllBriefingTextGet = OwnerSession
  type HandlerMonad AllBriefingTextGet = Lockstep

  routeHandler =
    Orb.Handler
      { Orb.handlerId = "Bard.AllText"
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
          found <- briefingOf (DB.entityKey (ownerHuman owner)) (allScope owner) (allTextBriefing (Orb.reqRoute req))
          maybe (Orb.return404 =<< missing owner) (textFile owner (T.pack "all your projects")) found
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
