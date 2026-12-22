{-# LANGUAGE TypeFamilies #-}

{- | A project's Engineer: responsible for exactly one repository. Its intent
(what its person authorized it to do), its place in the installation's
priority order, and its own configuration (a development VM size and model
choices per activity; each inherited when not set).
-}
module Lockstep.Data.Engineer
  ( Engineer (..)
  , EngineerId (..)
  , newEngineer
  ) where

import Data.Text qualified as T
import Data.Time (UTCTime)
import Flipstone.Prelude

import Lockstep.Data.Schedule (RoleOverride)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (EngineerId (..), HumanId, ProjectId)
import Lockstep.Kernel.Schedule (Allocation, Intent (..))

data Engineer
  = Engineer
  { engineerProjectId :: ProjectId
  , engineerIntent :: Intent
  , engineerIntentBy :: Maybe HumanId
  -- ^ who last started, paused or stopped it
  , engineerPriority :: Int32
  -- ^ lower first; ties go to the Engineer made first
  , engineerAllocation :: Maybe Allocation
  , engineerDefaults :: Maybe [RoleOverride]
  , engineerOverrides :: Maybe [RoleOverride]
  , engineerRefusal :: T.Text
  -- ^ why its last claim was refused
  , engineerRefusedUntil :: Maybe UTCTime
  -- ^ no claim is tried before then
  , engineerIntentRevision :: Int32
  {- ^ one more each time its person starts, pauses or stops it: a claim
  proposed under an earlier one is refused
  -}
  , engineerHeld :: Maybe Allocation
  {- ^ its development VM as it was asked for (starting, running or
  stopping): reserved until the launcher confirms it stopped
  -}
  }

type instance Entity.EntityKey Engineer = EngineerId

-- | A new project's Engineer: not authorized to engineer, last in priority.
newEngineer :: ProjectId -> Int32 -> Engineer
newEngineer project priority =
  Engineer
    { engineerProjectId = project
    , engineerIntent = Idle
    , engineerIntentBy = Nothing
    , engineerPriority = priority
    , engineerAllocation = Nothing
    , engineerDefaults = Nothing
    , engineerOverrides = Nothing
    , engineerRefusal = T.empty
    , engineerRefusedUntil = Nothing
    , engineerIntentRevision = 0
    , engineerHeld = Nothing
    }
