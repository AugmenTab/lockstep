{-# LANGUAGE TypeFamilies #-}

module Lockstep.Data.Project
  ( Project (..)
  , ProjectId (..)
  , ProjectName
  , projectNameFromText
  , projectNameToText
  , projectNameField
  , projectNameValidator
  , projectInitial
  , projectDescriptionField
  , QueueRevision (..)
  , initialQueueRevision
  , nextQueueRevision
  , queueRevisionField
  , queueRevisionValidator
  ) where

import Data.NonEmptyText qualified as NET
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O

import Lockstep.Data.ProjectConfiguration (ProjectConfiguration)
import Lockstep.Data.Text (boundedName)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (ProjectId (..), WorkspaceId)
import Lockstep.Validation qualified as V

data Project
  = Project
  { projectWorkspaceId :: WorkspaceId
  , projectName :: ProjectName
  , projectDescription :: T.Text
  , projectConfiguration :: ProjectConfiguration
  , projectQueueRevision :: QueueRevision
  }

type instance Entity.EntityKey Project = ProjectId

newtype ProjectName
  = ProjectName NET.NonEmptyText

projectNameFromText :: T.Text -> Either String ProjectName
projectNameFromText =
  fmap ProjectName . boundedName "Project name" projectNameLength

projectNameToText :: ProjectName -> T.Text
projectNameToText (ProjectName net) =
  NET.toText net

-- | The letter shown in the project's symbol.
projectInitial :: ProjectName -> T.Text
projectInitial (ProjectName net) =
  T.toUpper (T.singleton (NET.head net))

projectNameField :: O.FieldDefinition O.NotNull ProjectName
projectNameField =
  O.convertField
    (O.tryConvertSqlType projectNameToText projectNameFromText)
    (O.boundedTextField "name" projectNameLength)

projectNameValidator :: V.Validator Orb.FormField ProjectName
projectNameValidator =
  V.text `V.chain` V.eitherValidator projectNameFromText

projectNameLength :: Int32
projectNameLength =
  80

projectDescriptionField :: O.FieldDefinition O.NotNull T.Text
projectDescriptionField =
  O.unboundedTextField "description"

{- | Counts the changes to the order of the project's queue. A move names a
place by its index on the board it was made from, so a move made from an older
board is refused rather than applied to an order that has changed since.
-}
newtype QueueRevision
  = QueueRevision Int32
  deriving (Eq)

initialQueueRevision :: QueueRevision
initialQueueRevision =
  QueueRevision 0

nextQueueRevision :: QueueRevision -> QueueRevision
nextQueueRevision (QueueRevision n) =
  QueueRevision (n + 1)

-- | Added to existing projects with the initial revision.
queueRevisionField :: O.FieldDefinition O.NotNull QueueRevision
queueRevisionField =
  O.coerceField (O.setDefaultValue (O.integerDefault 0) (O.integerField "queue_revision"))

queueRevisionValidator :: V.Validator Orb.FormField QueueRevision
queueRevisionValidator =
  QueueRevision <$> V.integral
