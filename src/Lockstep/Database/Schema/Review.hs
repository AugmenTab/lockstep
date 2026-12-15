-- | The tables of R5's review feedback, review marks and local deliveries.
module Lockstep.Database.Schema.Review
  ( reviewCommentTable
  , commentUnitField
  , commentRunField
  , reviewMarkTable
  , markHumanField
  , markUnitField
  , markRunField
  , markPathField
  , markResultField
  , deliveryTable
  , deliveryRunField
  , deliveryProjectField
  ) where

import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Commit (commitIdField)
import Lockstep.Data.Identity (identityField)
import Lockstep.Data.Review qualified as Review
import Lockstep.Data.Text (enumField)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Database.Schema.Engineering (runIdField)
import Lockstep.Database.Schema.Human (humanIdField)
import Lockstep.Database.Schema.Project (projectIdField)
import Lockstep.Kernel.GitBasis (CommitId)
import Lockstep.Kernel.Identity (HumanId, ProjectId, RunId, WorkUnitId (..))
import Lockstep.Kernel.Review (sideText)

reviewCommentTable :: Entity.Table Review.ReviewComment
reviewCommentTable =
  O.addTableIndexes [O.nonUniqueIndex (O.fieldName commentUnitField :| [])]
    . Entity.mkEntityTable "review_comment" (O.coerceField Entity.entityIdField)
    $ Review.ReviewComment
      <$> O.marshallField Review.commentProject projectIdField
      <*> O.marshallField Review.commentUnit commentUnitField
      <*> O.marshallField Review.commentRun commentRunField
      <*> O.marshallField Review.commentResult (commitIdField "result")
      <*> O.marshallField Review.commentBasis (commitIdField "basis")
      <*> O.marshallField Review.commentPath (O.nullableField (O.unboundedTextField "path"))
      <*> O.marshallField Review.commentSide (O.nullableField (enumField sideText "side"))
      <*> O.marshallField Review.commentLine (O.nullableField (O.integerField "line"))
      <*> O.marshallField Review.commentLineText (O.nullableField (O.unboundedTextField "line_text"))
      <*> O.marshallField Review.commentContext (O.nullableField (O.boundedTextField "context_sha256" 64))
      <*> O.marshallField Review.commentBody (O.unboundedTextField "body")
      <*> O.marshallField Review.commentAuthor (O.prefixField "author" humanIdField)
      <*> O.marshallField Review.commentResolvedBy (O.nullableField (O.prefixField "resolved_by" humanIdField))
      <*> O.marshallField Review.commentResolvedAt (O.nullableField (O.utcTimestampField "resolved_at"))

commentUnitField :: O.FieldDefinition O.NotNull WorkUnitId
commentUnitField =
  identityField "work_unit_id"

commentRunField :: O.FieldDefinition O.NotNull RunId
commentRunField =
  runIdField

{- | At most one mark per person, result and file: a run's candidates are
different results, each marked apart.
-}
reviewMarkTable :: Entity.Table Review.ReviewMark
reviewMarkTable =
  O.addTableConstraints [O.uniqueConstraint (O.fieldName markHumanField :| [O.fieldName markRunField, O.fieldName markResultField, O.fieldName markPathField])]
    . O.addTableIndexes [O.nonUniqueIndex (O.fieldName markUnitField :| [])]
    . Entity.mkEntityTable "review_mark" (O.coerceField Entity.entityIdField)
    $ Review.ReviewMark
      <$> O.marshallField Review.markHuman markHumanField
      <*> O.marshallField Review.markProject projectIdField
      <*> O.marshallField Review.markUnit markUnitField
      <*> O.marshallField Review.markRun markRunField
      <*> O.marshallField Review.markResult markResultField
      <*> O.marshallField Review.markPath markPathField
      <*> O.marshallField Review.markOldBlob (O.boundedTextField "old_blob" 40)
      <*> O.marshallField Review.markNewBlob (O.boundedTextField "new_blob" 40)
      <*> O.marshallField Review.markIdentity (O.nullableField (O.unboundedTextField "identity"))

markHumanField :: O.FieldDefinition O.NotNull HumanId
markHumanField =
  humanIdField

markUnitField :: O.FieldDefinition O.NotNull WorkUnitId
markUnitField =
  identityField "work_unit_id"

markRunField :: O.FieldDefinition O.NotNull RunId
markRunField =
  runIdField

markPathField :: O.FieldDefinition O.NotNull T.Text
markPathField =
  O.unboundedTextField "path"

markResultField :: O.FieldDefinition O.NotNull CommitId
markResultField =
  commitIdField "result"

deliveryTable :: Entity.Table Review.Delivery
deliveryTable =
  O.addTableIndexes [O.nonUniqueIndex (O.fieldName deliveryProjectField :| [])]
    . Entity.mkEntityTable "delivery" (O.coerceField Entity.entityIdField)
    $ Review.Delivery
      <$> O.marshallField Review.deliveryProject deliveryProjectField
      <*> O.marshallField Review.deliveryUnit (identityField "work_unit_id")
      <*> O.marshallField Review.deliveryRun deliveryRunField
      <*> O.marshallField Review.deliveryResult (commitIdField "result")
      <*> O.marshallField Review.deliveryKind (enumField Review.deliveryKindText "kind")
      <*> O.marshallField Review.deliveryHuman humanIdField
      <*> O.marshallField Review.deliveryName (O.boundedTextField "name" 255)
      <*> O.marshallField Review.deliverySha256 (O.nullableField (O.boundedTextField "sha256" 64))
      <*> O.marshallField Review.deliveryBytes (O.nullableField (O.bigIntegerField "bytes"))
      <*> O.marshallField Review.deliveryOfferedAt (O.nullableField (O.utcTimestampField "sent_at"))
      <*> O.marshallField Review.deliveryFailure (O.nullableField (O.unboundedTextField "failure"))
      <*> O.marshallField Review.deliveryOffers (O.nullableField (O.integerField "offers"))
      <*> O.marshallField Review.deliveryReceivedAt (O.nullableField (O.utcTimestampField "received_at"))

deliveryRunField :: O.FieldDefinition O.NotNull RunId
deliveryRunField =
  runIdField

deliveryProjectField :: O.FieldDefinition O.NotNull ProjectId
deliveryProjectField =
  projectIdField
