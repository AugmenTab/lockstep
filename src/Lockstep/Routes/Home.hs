{-# LANGUAGE TypeFamilies #-}

-- | Home, Inbox and Engineers.
module Lockstep.Routes.Home
  ( Home (..)
  , home
  , Inbox (..)
  , inbox
  , Engineers (..)
  , engineers
  ) where

import Beeline.Routing qualified as R
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified

import Lockstep.Bard (BardView (..), loadBard)
import Lockstep.Components.Page (Active (..))
import Lockstep.Components.Pages (engineersPage, homePage)
import Lockstep.Database qualified as DB
import Lockstep.Engine (effectiveSetting)
import Lockstep.Handler (OwnerSession)
import Lockstep.Projects (ProjectSummary (..), listProjectQueues)
import Lockstep.Routes.Common (InboxFilter (..), InboxScope (..))
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Inbox (inboxResponse)
import Lockstep.Routes.Respond (PageResponses, installation, ownerHandler, ownerPage)
import Lockstep.Session (Owner (..))
import Lockstep.Types (Lockstep)

data Home = Home

home :: R.Router r => R.Builder r Home Home
home =
  Common.homePath Home

instance Orb.HasHandler Home where
  type HandlerResponses Home = PageResponses
  type HandlerPermissionAction Home = OwnerSession
  type HandlerMonad Home = Lockstep

  routeHandler =
    ownerHandler "Home" $ \_ owner -> do
      projects <- listProjectQueues (DB.entityKey (ownerWorkspace owner))
      found <- installation
      -- What each project recorded since this person's check-in there (read only: no briefing is asked for).
      changes <-
        traverse
          (\(summary, _) -> (,) (DB.entityKey (summaryProject summary)) . L.length . bardSince <$> loadBard (DB.entityKey (ownerHuman owner)) (DB.entityKey (summaryProject summary)))
          projects
      Orb.return200 =<< ownerPage owner ActiveHome (T.pack "Home") [T.pack "Home"] Nothing (homePage found projects changes)

data Inbox = Inbox

inbox :: R.Router r => R.Builder r Inbox Inbox
inbox =
  Common.inboxPath Inbox

instance Orb.HasHandler Inbox where
  type HandlerResponses Inbox = PageResponses
  type HandlerPermissionAction Inbox = OwnerSession
  type HandlerMonad Inbox = Lockstep

  routeHandler =
    ownerHandler "Inbox" $ \_ owner ->
      inboxResponse Orb.return200 owner NeedsResponseFilter AllProjects Nothing

data Engineers = Engineers

engineers :: R.Router r => R.Builder r Engineers Engineers
engineers =
  Common.engineersPath Engineers

instance Orb.HasHandler Engineers where
  type HandlerResponses Engineers = PageResponses
  type HandlerPermissionAction Engineers = OwnerSession
  type HandlerMonad Engineers = Lockstep

  routeHandler =
    ownerHandler "Engineers" $ \_ owner -> do
      setting <- effectiveSetting (DB.entityKey (ownerWorkspace owner))
      found <- installation
      Orb.return200 =<< ownerPage owner ActiveEngineers (T.pack "Engineers") [T.pack "Engineers"] Nothing (engineersPage setting found)
