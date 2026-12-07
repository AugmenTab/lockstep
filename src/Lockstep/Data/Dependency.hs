{-# LANGUAGE TypeFamilies #-}

-- | A Work Unit's prerequisite within the same project.
module Lockstep.Data.Dependency
  ( Dependency (..)
  , DependencyId (..)
  , dependencyKindField
  , dependencyKindValidator
  , toEdge
  ) where

import Orb qualified
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Text (enumField)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (DependencyId (..), ProjectId, WorkUnitId)
import Lockstep.Kernel.Queue (DependencyKind, Edge (..), dependencyKindText)
import Lockstep.Validation qualified as V

data Dependency
  = Dependency
  { dependencyProjectId :: ProjectId
  , dependencyUnitId :: WorkUnitId
  , dependencyPrerequisiteId :: WorkUnitId
  , dependencyKind :: DependencyKind
  }

type instance Entity.EntityKey Dependency = DependencyId

dependencyKindField :: O.FieldDefinition O.NotNull DependencyKind
dependencyKindField =
  enumField dependencyKindText "kind"

dependencyKindValidator :: V.Validator Orb.FormField DependencyKind
dependencyKindValidator =
  V.boundedEnum dependencyKindText

toEdge :: Dependency -> Edge
toEdge dependency =
  Edge
    { edgeUnit = dependencyUnitId dependency
    , edgePrerequisite = dependencyPrerequisiteId dependency
    , edgeKind = dependencyKind dependency
    }
