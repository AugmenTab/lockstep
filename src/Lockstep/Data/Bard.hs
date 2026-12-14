{-# LANGUAGE TypeFamilies #-}

{- | What the Bard is made from and what it makes.

A project's events (a question, an approval, a result ready for review, a
plan proposed, a person's decision) are numbered as they are committed: each
takes the next number of the one counter row in its own transaction, so a
number is visible only once every smaller one is ('Lockstep.Bard.recordEvent').
A briefing captures the events after the person's checkpoint up to the
counter as it was then, exactly, with the project's state at that moment; the
Bard writes about that capture only. A person's check-in moves their
checkpoint to a complete briefing's boundary, never backwards, and never past
what the briefing covered.
-}
module Lockstep.Data.Bard
  ( ProjectEvent (..)
  , ProjectEventId (..)
  , EventKind (..)
  , eventKindText
  , eventKindLabel
  , EventCounter (..)
  , EventCounterId (..)
  , Briefing (..)
  , BriefingId (..)
  , BriefingState (..)
  , briefingStateText
  , briefingStateLabel
  , briefingOpen
  , Checkpoint (..)
  , CheckpointId (..)
  , BardAnswer (..)
  , BardSection (..)
  , bardAnswerSchema
  , bardText
  ) where

import Data.List qualified as L
import Data.Text qualified as T
import Data.Time qualified as Time
import Fleece.Core ((#+))
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Text.Show (Show)

import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (BriefingId (..), CheckpointId (..), EventCounterId (..), HumanId, InvocationId, ProjectEventId (..), ProjectId, RunId, WorkUnitId)

data EventKind
  = QuestionAsked
  | ApprovalAsked
  | ResultReady
  | PlanProposed
  | PersonDecided
  | -- | a run waits on its provider account for something only a person can do
    ProviderWaiting
  | -- | an Engineer started a run on a Work Unit
    WorkStarted
  | -- | a project's Ready work all has results
    WorkFinished
  deriving (Bounded, Enum, Eq, Show)

eventKindText :: EventKind -> T.Text
eventKindText kind =
  T.pack $
    case kind of
      QuestionAsked -> "question"
      ApprovalAsked -> "approval"
      ResultReady -> "result"
      PlanProposed -> "plan"
      PersonDecided -> "decision"
      ProviderWaiting -> "provider"
      WorkStarted -> "started"
      WorkFinished -> "finished"

eventKindLabel :: EventKind -> T.Text
eventKindLabel kind =
  T.pack $
    case kind of
      QuestionAsked -> "Question asked"
      ApprovalAsked -> "Approval asked"
      ResultReady -> "Result ready for review"
      PlanProposed -> "Plan proposed"
      PersonDecided -> "Decided by a person"
      ProviderWaiting -> "Waiting on a provider account"
      WorkStarted -> "Work started"
      WorkFinished -> "Ready work finished"

data ProjectEvent
  = ProjectEvent
  { eventSequence :: Int64
  , eventProject :: ProjectId
  , eventKind :: EventKind
  , eventUnit :: Maybe WorkUnitId
  , eventRun :: Maybe RunId
  , eventText :: T.Text
  }

type instance Entity.EntityKey ProjectEvent = ProjectEventId

-- | The one row whose value is the last event's number.
newtype EventCounter
  = EventCounter {counterLast :: Int64}

type instance Entity.EntityKey EventCounter = EventCounterId

data BriefingState
  = -- | asked for, waiting for the one Bard
    BriefingQueued
  | -- | being written
    BriefingWriting
  | BriefingComplete
  | -- | ended without a complete briefing (why: its detail)
    BriefingFailed
  | -- | the person cancelled it
    BriefingCancelled
  deriving (Bounded, Enum, Eq, Show)

briefingStateText :: BriefingState -> T.Text
briefingStateText state =
  T.pack $
    case state of
      BriefingQueued -> "queued"
      BriefingWriting -> "writing"
      BriefingComplete -> "complete"
      BriefingFailed -> "failed"
      BriefingCancelled -> "cancelled"

briefingStateLabel :: BriefingState -> T.Text
briefingStateLabel state =
  T.pack $
    case state of
      BriefingQueued -> "Waiting for the Bard"
      BriefingWriting -> "Being written"
      BriefingComplete -> "Complete"
      BriefingFailed -> "Not completed"
      BriefingCancelled -> "Cancelled"

briefingOpen :: BriefingState -> Bool
briefingOpen state =
  state == BriefingQueued || state == BriefingWriting

data Briefing
  = Briefing
  { briefingHuman :: HumanId
  , briefingProject :: ProjectId
  , briefingFrom :: Int64
  -- ^ the person's checkpoint when it was asked for: it covers what came after
  , briefingTo :: Int64
  -- ^ the last event it covers, exactly
  , briefingTopic :: T.Text
  -- ^ a focused question the person asked (empty: a catch-up)
  , briefingSources :: T.Text
  -- ^ what was captured, as the Bard was given it
  , briefingState :: BriefingState
  , briefingDetail :: T.Text
  -- ^ why it waits or did not complete
  , briefingOutput :: Maybe T.Text
  -- ^ the briefing as written (plain text, shown as text)
  , briefingInvocation :: Maybe InvocationId
  , briefingFinishedAt :: Maybe Time.UTCTime
  }

type instance Entity.EntityKey Briefing = BriefingId

-- | What the Bard answers: a briefing in plain prose, in sections.
data BardAnswer
  = BardAnswer
  { answerSummary :: T.Text
  , answerSections :: [BardSection]
  }

data BardSection
  = BardSection
  { sectionTitle :: T.Text
  , sectionBody :: T.Text
  }

bardAnswerSchema :: FC.Fleece t => FC.Schema t BardAnswer
bardAnswerSchema =
  FC.describeSchema (T.pack "A briefing for one person, grounded only in what you were given.")
    . FC.object
    $ FC.constructor BardAnswer
      #+ FC.required "summary" answerSummary (FC.describeSchema (T.pack "Two to four sentences: what changed and what needs the person now.") FC.text)
      #+ FC.required "sections" answerSections (FC.describeSchema (T.pack "At most 6 sections, such as What changed, Why it matters, What to try or review, What still needs a decision.") (FC.list bardSectionSchema))

bardSectionSchema :: FC.Fleece t => FC.Schema t BardSection
bardSectionSchema =
  FC.object $
    FC.constructor BardSection
      #+ FC.required "title" sectionTitle FC.text
      #+ FC.required "body" sectionBody (FC.describeSchema (T.pack "Plain prose; short lists are fine. Name Work Units and result revisions as given.") FC.text)

-- | The briefing as it is kept and shown: plain text, bounded.
bardText :: BardAnswer -> T.Text
bardText answer =
  T.take 20000 . T.intercalate (T.pack "\n\n") $
    T.strip (answerSummary answer)
      : [T.pack "## " <> T.strip (sectionTitle s) <> T.pack "\n" <> T.strip (sectionBody s) | s <- L.take 6 (answerSections answer)]

-- | The last event one person has acknowledged of one project.
data Checkpoint
  = Checkpoint
  { checkpointHuman :: HumanId
  , checkpointProject :: ProjectId
  , checkpointSequence :: Int64
  , checkpointBriefing :: Maybe BriefingId
  -- ^ the briefing whose boundary it acknowledged
  }

type instance Entity.EntityKey Checkpoint = CheckpointId
