{-# LANGUAGE TypeFamilies #-}

-- | A project's Engineer: responsible for exactly one repository.
module Lockstep.Data.Engineer
  ( Engineer (..)
  , EngineerId (..)
  ) where

import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (EngineerId (..), ProjectId)

newtype Engineer
  = Engineer
  { engineerProjectId :: ProjectId
  }

type instance Entity.EntityKey Engineer = EngineerId
