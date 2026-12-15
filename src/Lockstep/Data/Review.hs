{-# LANGUAGE TypeFamilies #-}

{- | What people record while reviewing results: feedback, anchored to one
line of one side of one file of one exact result or general to the result;
marks that a file of a result was reviewed; and local deliveries of a
human-accepted result. None of it engineers, accepts or grants anything: a
correction is still the person's explicit decision ("Lockstep.Engine").
-}
module Lockstep.Data.Review
  ( ReviewComment (..)
  , ReviewCommentId (..)
  , commentLimit
  , ReviewMark (..)
  , ReviewMarkId (..)
  , Delivery (..)
  , DeliveryId (..)
  , DeliveryKind (..)
  , deliveryKindText
  , deliveryKindLabel
  ) where

import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Text.Show (Show)

import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.GitBasis (CommitId)
import Lockstep.Kernel.Identity (DeliveryId (..), HumanId, ProjectId, ReviewCommentId (..), ReviewMarkId (..), RunId, WorkUnitId)
import Lockstep.Kernel.Review (Side)

data ReviewComment
  = ReviewComment
  { commentProject :: ProjectId
  , commentUnit :: WorkUnitId
  , commentRun :: RunId
  , commentResult :: CommitId
  -- ^ the exact result it is about
  , commentBasis :: CommitId
  -- ^ what that result was compared with
  , commentPath :: Maybe T.Text
  -- ^ the file (none: general feedback on the result)
  , commentSide :: Maybe Side
  , commentLine :: Maybe Int32
  , commentLineText :: Maybe T.Text
  -- ^ the line as it was, exactly
  , commentContext :: Maybe T.Text
  -- ^ the SHA-256 of the line and up to two lines either side ('Lockstep.Kernel.Review.contextAround')
  , commentBody :: T.Text
  , commentAuthor :: HumanId
  , commentResolvedBy :: Maybe HumanId
  , commentResolvedAt :: Maybe Time.UTCTime
  }

type instance Entity.EntityKey ReviewComment = ReviewCommentId

-- | The longest feedback one comment holds.
commentLimit :: Int
commentLimit =
  4000

data ReviewMark
  = ReviewMark
  { markHuman :: HumanId
  , markProject :: ProjectId
  , markUnit :: WorkUnitId
  , markRun :: RunId
  , markResult :: CommitId
  , markPath :: T.Text
  , markOldBlob :: T.Text
  -- ^ the file before (all zeros: it did not exist)
  , markNewBlob :: T.Text
  -- ^ the file after (all zeros: it was deleted)
  , markIdentity :: Maybe T.Text
  {- ^ the change's whole identity ('Lockstep.Kernel.Review.fileIdentity');
  none on a mark recorded before it was kept, which is never carried
  -}
  }

type instance Entity.EntityKey ReviewMark = ReviewMarkId

-- | What a local delivery gives the person.
data DeliveryKind
  = -- | the exact source of the accepted result, as a gzipped tar of its commit
    SourceArchive
  | -- | the artifact its verification built and kept, by its digest
    VerifiedArtifact
  deriving (Bounded, Enum, Eq, Show)

deliveryKindText :: DeliveryKind -> T.Text
deliveryKindText kind =
  T.pack $
    case kind of
      SourceArchive -> "source"
      VerifiedArtifact -> "artifact"

deliveryKindLabel :: DeliveryKind -> T.Text
deliveryKindLabel kind =
  T.pack $
    case kind of
      SourceArchive -> "Source archive"
      VerifiedArtifact -> "Verified artifact"

{- | One local delivery: prepared by a person for one exact human-accepted
result, then offered to their browser (its digest and size), as often as they
download it while that result is still the one accepted; or refused (why).
Lockstep records only what it knows: that the response was offered, never that
it arrived in full. That the person received it is recorded only when they say
so. A delivery never offered is not delivered.
-}
data Delivery
  = Delivery
  { deliveryProject :: ProjectId
  , deliveryUnit :: WorkUnitId
  , deliveryRun :: RunId
  , deliveryResult :: CommitId
  , deliveryKind :: DeliveryKind
  , deliveryHuman :: HumanId
  , deliveryName :: T.Text
  -- ^ the file name it is given
  , deliverySha256 :: Maybe T.Text
  -- ^ the bytes offered (every offer is of these bytes)
  , deliveryBytes :: Maybe Int64
  , deliveryOfferedAt :: Maybe Time.UTCTime
  -- ^ when the response was last offered (before R5's review fixes, "sent")
  , deliveryFailure :: Maybe T.Text
  -- ^ why the last attempt was refused or failed (cleared by a later offer)
  , deliveryOffers :: Maybe Int32
  -- ^ how many times the response was offered (none recorded before R5's review fixes)
  , deliveryReceivedAt :: Maybe Time.UTCTime
  -- ^ when the person said they received it in full
  }

type instance Entity.EntityKey Delivery = DeliveryId
