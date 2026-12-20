{-# LANGUAGE TypeFamilies #-}

{- | A project's conversation with its Engineer: ordered messages in threads
(the project, one Work Unit, or the review of one result), each with its
actual sender and time.

A person's message that asks the Engineer something is answered by an
Engineer reply recorded at once, before anything is sent: the reply's state
says whether it waits to be sent, is being answered, was answered, or ended
otherwise (with why), and its invocation records the model call itself. The
reply keeps what it was answered against ('Basis'), so a person sees when the
project changed since, and what it proposed ('Proposal'), which only a
person's explicit action turns into requirements, a decision or work.
-}
module Lockstep.Data.Conversation
  ( Thread (..)
  , ThreadKind (..)
  , threadKind
  , threadKindText
  , Author (..)
  , Asked (..)
  , askedText
  , ReplyState (..)
  , replyStateText
  , replyStateLabel
  , replyOpen
  , Message (..)
  , MessageId (..)
  , Basis (..)
  , DraftSeen (..)
  , emptyBasis
  , basisSchema
  , Proposal (..)
  , ProposalKind (..)
  , proposalKindText
  , proposalKindLabel
  , proposalsSchema
  , EngineerAnswer (..)
  , engineerAnswerSchema
  , maxMessageLength
  , maxProposals
  , validProposals
  ) where

import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Data.Time qualified as Time
import Fleece.Core ((#+))
import Fleece.Core qualified as FC
import Flipstone.Prelude

import Lockstep.Data.Commit (commitIdSchema)
import Lockstep.Data.Identity (identitySchema)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.GitBasis (CommitId)
import Lockstep.Kernel.Identity (DecisionId (..), HumanId, MessageId (..), PlanId (..), ProjectId, RunId, WorkUnitId)

-- | What a conversation is about.
data Thread
  = ProjectThread
  | UnitThread WorkUnitId
  | -- | the review of one result: the Work Unit and the run that delivered the candidate reviewed
    ReviewThread WorkUnitId RunId
  deriving (Eq)

data ThreadKind
  = ProjectKind
  | UnitKind
  | ReviewKind
  deriving (Bounded, Enum, Eq)

threadKind :: Thread -> ThreadKind
threadKind thread =
  case thread of
    ProjectThread -> ProjectKind
    UnitThread _ -> UnitKind
    ReviewThread _ _ -> ReviewKind

threadKindText :: ThreadKind -> T.Text
threadKindText kind =
  T.pack $
    case kind of
      ProjectKind -> "project"
      UnitKind -> "unit"
      ReviewKind -> "review"

-- | Who wrote a message.
data Author
  = HumanAuthor HumanId
  | EngineerAuthor
  deriving (Eq)

-- | What a person's message asks of the Engineer, and so what its reply is.
data Asked
  = AskedDiscussion
  | -- | a proposed implementation plan, from the approved requirements
    AskedPlan
  deriving (Bounded, Enum, Eq)

askedText :: Asked -> T.Text
askedText asked =
  T.pack $
    case asked of
      AskedDiscussion -> "discussion"
      AskedPlan -> "plan"

{- | An Engineer reply's state. Waiting: recorded, not yet sent (the account
may not take it yet). Answering: its model call runs. Interrupted: Lockstep
stopped while it waited or ran, and it is never sent again by itself.
-}
data ReplyState
  = ReplyWaiting
  | ReplyAnswering
  | ReplyAnswered
  | ReplyFailed
  | ReplyCancelled
  | ReplyInterrupted
  deriving (Bounded, Enum, Eq)

replyStateText :: ReplyState -> T.Text
replyStateText state =
  T.pack $
    case state of
      ReplyWaiting -> "waiting"
      ReplyAnswering -> "answering"
      ReplyAnswered -> "answered"
      ReplyFailed -> "failed"
      ReplyCancelled -> "cancelled"
      ReplyInterrupted -> "interrupted"

replyStateLabel :: ReplyState -> T.Text
replyStateLabel state =
  T.pack $
    case state of
      ReplyWaiting -> "Waiting to be sent"
      ReplyAnswering -> "Answering…"
      ReplyAnswered -> "Answered"
      ReplyFailed -> "No answer"
      ReplyCancelled -> "Cancelled"
      ReplyInterrupted -> "Interrupted"

-- | Not ended yet.
replyOpen :: ReplyState -> Bool
replyOpen state =
  state `L.elem` [ReplyWaiting, ReplyAnswering]

{- | What a reply was answered against, for a person to see what changed
since, and for a proposed plan, what it is planned from.
-}
data Basis
  = Basis
  { basisCommit :: Maybe CommitId
  -- ^ the repository commit its read-only view held
  , basisRequirements :: Maybe Int32
  -- ^ the approved requirements revision
  , basisPlan :: Maybe Int32
  -- ^ the approved plan revision
  , basisUnitRevision :: Maybe Int32
  -- ^ in a Work Unit's thread: the unit's revision
  , basisDecisions :: [DecisionId]
  -- ^ the agreed decisions
  , basisQueueRevision :: Maybe Int32
  -- ^ queue used in a planning brief, absent for older replies
  , basisDraft :: Maybe DraftSeen
  {- ^ a plan reply: the plan draft as the person's request found it, recorded
  when they asked (before anything was sent)
  -}
  }
  deriving (Eq)

-- | The plan draft as a request found it: none, or this draft at this edit count.
data DraftSeen
  = DraftSeen
  { seenDraft :: Maybe PlanId
  , seenEdits :: Int32
  }
  deriving (Eq)

-- | Nothing recorded yet: a reply waiting to be sent.
emptyBasis :: Basis
emptyBasis =
  Basis Nothing Nothing Nothing Nothing [] Nothing Nothing

basisSchema :: FC.Fleece t => FC.Schema t Basis
basisSchema =
  FC.object $
    FC.constructor basis
      #+ FC.optional "commit" basisCommit commitIdSchema
      #+ FC.optional "requirements" basisRequirements FC.int32
      #+ FC.optional "plan" basisPlan FC.int32
      #+ FC.optional "unit_revision" basisUnitRevision FC.int32
      #+ FC.optional "decisions" (\b -> if L.null (basisDecisions b) then Nothing else Just (basisDecisions b)) (FC.list identitySchema)
      #+ FC.optional "queue_revision" basisQueueRevision FC.int32
      #+ FC.optional "draft" basisDraft draftSeenSchema
 where
  basis commit requirements plan unit decisions =
    Basis commit requirements plan unit (fromMaybe [] decisions)

draftSeenSchema :: FC.Fleece t => FC.Schema t DraftSeen
draftSeenSchema =
  FC.object $
    FC.constructor DraftSeen
      #+ FC.optional "plan" seenDraft identitySchema
      #+ FC.required "edits" seenEdits FC.int32

data ProposalKind
  = ProposeRequirement
  | ProposeDecision
  | ProposeWork
  deriving (Bounded, Enum, Eq)

proposalKindText :: ProposalKind -> T.Text
proposalKindText kind =
  T.pack $
    case kind of
      ProposeRequirement -> "requirement"
      ProposeDecision -> "decision"
      ProposeWork -> "work"

proposalKindLabel :: ProposalKind -> T.Text
proposalKindLabel kind =
  T.pack $
    case kind of
      ProposeRequirement -> "Requirement"
      ProposeDecision -> "Decision"
      ProposeWork -> "Work Unit"

-- | Something the Engineer suggests; nothing until a person acts on it.
data Proposal
  = Proposal
  { proposalKind :: ProposalKind
  , proposalTitle :: T.Text
  , proposalText :: T.Text
  , proposalAcceptance :: Maybe T.Text
  }

described :: String -> FC.Schema t a -> FC.Schema t a
described text =
  FC.describeSchema (T.pack text)

proposalSchema :: FC.Fleece t => FC.Schema t Proposal
proposalSchema =
  FC.object $
    FC.constructor Proposal
      #+ FC.required "kind" proposalKind (described "requirement: text for the product requirements; decision: a product or technical choice to agree; work: a Work Unit to add to the queue." (FC.boundedEnum proposalKindText))
      #+ FC.required "title" proposalTitle (described "A short title." FC.text)
      #+ FC.required "text" proposalText (described "The requirement text, the decision and its rationale, or what the Work Unit does." FC.text)
      #+ FC.optional "acceptance" proposalAcceptance (described "For work: how its result is verified." FC.text)

proposalsSchema :: FC.Fleece t => FC.Schema t [Proposal]
proposalsSchema =
  FC.list proposalSchema

-- | The Engineer's answer in a conversation.
data EngineerAnswer
  = EngineerAnswer
  { answerReply :: T.Text
  , answerProposals :: [Proposal]
  }

engineerAnswerSchema :: FC.Fleece t => FC.Schema t EngineerAnswer
engineerAnswerSchema =
  FC.describeSchema (T.pack "Your reply to the person, and anything you propose they record. Proposals change nothing until the person acts on them.")
    . FC.object
    $ FC.constructor EngineerAnswer
      #+ FC.required "reply" answerReply (described "Your reply, in plain prose (Markdown lists and short code spans are fine)." FC.text)
      #+ FC.required "proposals" answerProposals (described "At most 60 independent suggestions. Use a plan for dependent work. Return concrete proposals, only when the conversation calls for them; usually none." proposalsSchema)

-- | The longest message a person sends, in characters.
maxMessageLength :: Int
maxMessageLength =
  8000

maxProposals :: Int
maxProposals =
  60

-- | Validate the whole reply before assigning any proposal indexes.
validProposals :: [Proposal] -> Bool
validProposals proposals =
  L.length proposals <= maxProposals && L.all valid proposals
 where
  present limit value = not (T.null (T.strip value)) && T.length value <= limit
  valid p = present 200 (proposalTitle p) && present 8000 (proposalText p) && maybe True ((<= 8000) . T.length) (proposalAcceptance p)

-- | One message of a thread.
data Message
  = Message
  { messageProjectId :: ProjectId
  , messageThread :: Thread
  , messageAuthor :: Author
  , messageAsked :: Asked
  , messageBody :: T.Text
  , messageReplyTo :: Maybe MessageId
  -- ^ an Engineer reply: the person's message it answers
  , messageState :: Maybe ReplyState
  -- ^ an Engineer reply's state (a person's message has none)
  , messageDetail :: T.Text
  -- ^ what a person should know of the reply's state: why it waits, failed or was interrupted
  , messageBasis :: Maybe Basis
  , messageProposals :: [Proposal]
  , messageSubmission :: Maybe T.Text
  -- ^ the one-time key of the form a person sent it with: sending it again is not a second message
  , messageCancelRequested :: Bool
  , messageFinishedAt :: Maybe Time.UTCTime
  , messageOrdinal :: Maybe Int32
  , messagePlan :: Maybe PlanId
  -- ^ a plan reply: the draft plan it made
  }

type instance Entity.EntityKey Message = MessageId
