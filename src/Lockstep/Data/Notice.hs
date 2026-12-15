{-# LANGUAGE TypeFamilies #-}

{- | The Inbox's entries: the same questions, approvals and results as a
project's own pages, recorded when they happen so they are kept after they
are answered or no longer current.

A question or an approval belongs to one moment of one run: the run waiting
in Needs attention since a given time ('noticeEpisode'). It is open only
while the run still waits there since then; once a person answers it, the
answer is recorded with it (who, when, what). Reading an entry is each
person's own ('NoticeRead') and answers nothing.
-}
module Lockstep.Data.Notice
  ( NoticeKind (..)
  , noticeKindText
  , noticeKindLabel
  , noticeInformational
  , Notice (..)
  , NoticeId (..)
  , NoticeRead (..)
  , NoticeReadId (..)
  , episodeText
  , episodeFromText
  ) where

import Data.List qualified as L
import Data.Text qualified as T
import Data.Time qualified as Time
import Data.Time.Format.ISO8601 qualified as ISO
import Flipstone.Prelude

import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (HumanId, NoticeId (..), NoticeReadId (..), PlanId, ProjectId, RunId, WorkUnitId)

data NoticeKind
  = -- | a run waits for a person's answer
    NoticeQuestion
  | -- | a run waits for a person to approve a revised Contract
    NoticeApproval
  | -- | a Work Unit was technically accepted and waits for review
    NoticeReview
  | -- | the Engineer proposed an implementation plan
    NoticePlan
  | {- | a run waits on its provider account for something only a person can
    do (sign in, connect, release, set or authorize spending), or an
    invocation's end could not be confirmed: a warning no preference hides
    -}
    NoticeProvider
  | {- | routine progress: an Engineer started a Work Unit, or a project's Ready
    work all has results; in the Inbox only for a person who asked for it
    -}
    NoticeProgress
  deriving (Bounded, Enum, Eq)

noticeKindText :: NoticeKind -> T.Text
noticeKindText kind =
  T.pack $
    case kind of
      NoticeQuestion -> "question"
      NoticeApproval -> "approval"
      NoticeReview -> "review"
      NoticePlan -> "plan"
      NoticeProvider -> "provider"
      NoticeProgress -> "progress"

noticeKindLabel :: NoticeKind -> T.Text
noticeKindLabel kind =
  T.pack $
    case kind of
      NoticeQuestion -> "Question"
      NoticeApproval -> "Approval"
      NoticeReview -> "Ready for review"
      NoticePlan -> "Plan proposed"
      NoticeProvider -> "Provider warning"
      NoticeProgress -> "Progress"

-- | An entry that tells, and is never answered: it never needs a response.
noticeInformational :: NoticeKind -> Bool
noticeInformational kind =
  kind `L.elem` [NoticeProvider, NoticeProgress]

data Notice
  = Notice
  { noticeProjectId :: ProjectId
  , noticeKind :: NoticeKind
  , noticeUnit :: Maybe WorkUnitId
  , noticeRun :: Maybe RunId
  , noticeEpisode :: Maybe Time.UTCTime
  -- ^ a question or approval: since when its run waits for the answer
  , noticeRevision :: Maybe Int32
  -- ^ an approval: the Contract revision waiting for it
  , noticePlan :: Maybe PlanId
  , noticeTitle :: T.Text
  , noticeBody :: T.Text
  , noticeResolution :: T.Text
  -- ^ the answer given, as recorded
  , noticeResolvedBy :: Maybe HumanId
  , noticeResolvedAt :: Maybe Time.UTCTime
  }

type instance Entity.EntityKey Notice = NoticeId

-- | A moment as a page carries it, exactly (to the microsecond stored), to bind an answer to it.
episodeText :: Time.UTCTime -> T.Text
episodeText =
  T.pack . ISO.iso8601Show

episodeFromText :: T.Text -> Either String Time.UTCTime
episodeFromText raw =
  maybe (Left "not a moment") Right (ISO.iso8601ParseM (T.unpack (T.strip raw)))

-- | A person has read the entry.
data NoticeRead
  = NoticeRead
  { readNotice :: NoticeId
  , readHuman :: HumanId
  }

type instance Entity.EntityKey NoticeRead = NoticeReadId
