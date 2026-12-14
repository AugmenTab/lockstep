{-# LANGUAGE TypeFamilies #-}

{- | The Inbox's pages (R4): its entries by filter and project, one entry
opened (which marks it read for this person), and marking entries read or
unread. Answers are sent to the engineering routes, as from a project's page.
-}
module Lockstep.Routes.Inbox
  ( InboxView (..)
  , inboxView
  , InboxEntryGet (..)
  , inboxEntryGet
  , InboxActionPost (..)
  , inboxActionPost
  , inboxResponse
  ) where

import Beeline.Routing qualified as R
import Brigid.HTML.Elements qualified as E
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O

import Lockstep.Components.Inbox qualified as Inbox
import Lockstep.Components.Page (Active (..))
import Lockstep.Data.Identity (identityValidator)
import Lockstep.Data.Project qualified as Project
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession)
import Lockstep.Kernel.Enum (parseEnumText)
import Lockstep.Kernel.Identity (NoticeId (..), parseIdentity)
import Lockstep.Notices (InboxEntry (..), loadInbox, markRead, markUnread)
import Lockstep.Routes.Common (InboxAction (..), InboxFilter (..), InboxScope (..), inboxFilterText)
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Respond (PageResponses, Respond, formHandler, ownerHandler, ownerPage, redirect)
import Lockstep.Session (Owner (..))
import Lockstep.Types (Lockstep)
import Lockstep.Validation qualified as V

-- | The Inbox page: its entries by filter and project, with one opened (and read).
inboxResponse :: (E.HTML -> Respond) -> Owner -> InboxFilter -> InboxScope -> Maybe NoticeId -> Respond
inboxResponse status owner filter' scope selected = do
  let
    workspace = DB.entityKey (ownerWorkspace owner)
    human = DB.entityKey (ownerHuman owner)
  before <- loadInbox workspace human
  let
    keys = fmap (DB.entityKey . entryNotice) before
    -- Only an entry of this workspace, and only once.
    opened = [key | Just key <- [selected], key `L.elem` keys, L.any (\e -> DB.entityKey (entryNotice e) == key && not (entryRead e)) before]
  entries <-
    if L.null opened
      then pure before
      else markRead human opened >> loadInbox workspace human
  projects <-
    O.findEntitiesBy DB.projectTable $
      O.where_ (O.fieldEquals DB.workspaceIdField workspace)
        <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)
  status
    =<< ownerPage
      owner
      ActiveInbox
      (T.pack "Inbox")
      [T.pack "Inbox"]
      Nothing
      ( Inbox.inboxPage
          Inbox.InboxView
            { Inbox.inboxEntries = entries
            , Inbox.inboxFilter = filter'
            , Inbox.inboxScope = scope
            , Inbox.inboxSelected = selected
            , Inbox.inboxProjects = [(DB.entityKey p, Project.projectNameToText (Project.projectName (DB.entity p))) | p <- projects]
            , Inbox.inboxMessage = Nothing
            }
      )

data InboxView
  = InboxView
  { viewFilter :: InboxFilter
  , viewScope :: InboxScope
  }

inboxView :: R.Router r => R.Builder r InboxView InboxView
inboxView =
  Common.inboxViewPath InboxView viewFilter viewScope

instance Orb.HasHandler InboxView where
  type HandlerResponses InboxView = PageResponses
  type HandlerPermissionAction InboxView = OwnerSession
  type HandlerMonad InboxView = Lockstep

  routeHandler =
    ownerHandler "Inbox.View" $ \req owner ->
      let
        route = Orb.reqRoute req
      in
        inboxResponse Orb.return200 owner (viewFilter route) (viewScope route) Nothing

data InboxEntryGet
  = InboxEntryGet
  { entryFilter :: InboxFilter
  , entryScope :: InboxScope
  , entryKey :: NoticeId
  }

inboxEntryGet :: R.Router r => R.Builder r InboxEntryGet InboxEntryGet
inboxEntryGet =
  Common.inboxEntryPath InboxEntryGet entryFilter entryScope entryKey

instance Orb.HasHandler InboxEntryGet where
  type HandlerResponses InboxEntryGet = PageResponses
  type HandlerPermissionAction InboxEntryGet = OwnerSession
  type HandlerMonad InboxEntryGet = Lockstep

  routeHandler =
    ownerHandler "Inbox.Entry" $ \req owner ->
      let
        route = Orb.reqRoute req
      in
        inboxResponse Orb.return200 owner (entryFilter route) (entryScope route) (Just (entryKey route))

newtype InboxActionPost
  = InboxActionPost {inboxAction :: InboxAction}

inboxActionPost :: R.Router r => R.Builder r InboxActionPost InboxActionPost
inboxActionPost =
  Common.inboxActionPath InboxActionPost inboxAction

data InboxForm
  = InboxForm
  { formFilter :: T.Text
  , formScope :: T.Text
  , formNotices :: [NoticeId]
  }

instance Orb.HasHandler InboxActionPost where
  type HandlerRequestBody InboxActionPost = InboxForm
  type HandlerResponses InboxActionPost = PageResponses
  type HandlerPermissionAction InboxActionPost = OwnerSession
  type HandlerMonad InboxActionPost = Lockstep

  routeHandler =
    formHandler
      "Inbox.Action"
      ( InboxForm
          <$> V.optionalText F.filterField
          <*> V.optionalText F.scopeField
          <*> V.withDefault [] (V.optional F.noticeField (V.list identityValidator))
      )
      $ \req owner -> do
        let
          form = Orb.reqBody req
          human = DB.entityKey (ownerHuman owner)
          filter' = fromMaybe NeedsResponseFilter (parseEnumText inboxFilterText (formFilter form))
          scope = if formScope form == T.pack "all" then AllProjects else maybe AllProjects OneProject (parseIdentity (formScope form))
        entries <- loadInbox (DB.entityKey (ownerWorkspace owner)) human
        let
          -- Only entries of this workspace.
          owned = [k | k <- formNotices form, k `L.elem` fmap (DB.entityKey . entryNotice) entries]
        case inboxAction (Orb.reqRoute req) of
          ShowAction -> pure ()
          MarkReadAction -> markRead human owned
          MarkUnreadAction -> traverse_ (markUnread human) owned
        -- Not to the entry itself: opening it would read it again.
        redirect (Common.inboxViewLink filter' scope)
