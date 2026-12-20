{- | The tables of R4: conversation messages, requirements and plan
revisions, decisions, and the Inbox's entries and who has read them.
-}
module Lockstep.Database.Schema.Conversation
  ( messageTable
  , messageIdField
  , messageProjectField
  , messageThreadKindField
  , messageUnitField
  , messageThreadRunField
  , messageStateField
  , messageReplyToField
  , messageSubmissionField
  , invocationMessageField
  , requirementsTable
  , requirementsProjectField
  , requirementsStateField
  , requirementsNumberField
  , decisionTable
  , decisionProjectField
  , decisionStateField
  , planTable
  , planProjectField
  , planStateField
  , planNumberField
  , noticeTable
  , noticeProjectField
  , noticeRunField
  , noticeKindField
  , noticeEpisodeField
  , noticePlanField
  , noticeResolvedAtField
  , noticeReadTable
  , noticeReadNoticeField
  , noticeReadHumanField
  ) where

import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Text qualified as T
import Data.Time qualified as Time
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Conversation qualified as C
import Lockstep.Data.Fleece (fleeceField)
import Lockstep.Data.Identity (identityField, identitySchema)
import Lockstep.Data.Notice qualified as N
import Lockstep.Data.Planning qualified as P
import Lockstep.Data.Text (enumField)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Database.Schema.Human (humanIdField)
import Lockstep.Database.Schema.Project (projectIdField)
import Lockstep.Kernel.Identity (DecisionId (..), HumanId, MessageId (..), NoticeId, PlanId (..), ProjectId, RunId (..), WorkUnitId (..))

-- Messages ---------------------------------------------------------------------------

messageTable :: Entity.Table C.Message
messageTable =
  O.addTableIndexes [O.nonUniqueIndex (O.fieldName messageProjectField :| [O.fieldName messageThreadKindField, O.fieldName messageUnitField])]
    . Entity.mkEntityTable "message" (O.coerceField Entity.entityIdField)
    $ C.Message
      <$> O.marshallField C.messageProjectId messageProjectField
      <*> O.marshallNested C.messageThread threadMarshaller
      <*> O.marshallNested C.messageAuthor authorMarshaller
      <*> O.marshallField C.messageAsked (enumField C.askedText "asked")
      <*> O.marshallField C.messageBody (O.unboundedTextField "body")
      <*> O.marshallField C.messageReplyTo messageReplyToField
      <*> O.marshallField C.messageState messageStateField
      <*> O.marshallField C.messageDetail (O.unboundedTextField "detail")
      <*> O.marshallField C.messageBasis (O.nullableField (fleeceField C.basisSchema "basis"))
      <*> O.marshallField C.messageProposals (fleeceField C.proposalsSchema "proposals")
      <*> O.marshallField C.messageSubmission messageSubmissionField
      <*> O.marshallField C.messageCancelRequested (O.booleanField "cancel_requested")
      <*> O.marshallField C.messageFinishedAt (O.nullableField (O.utcTimestampField "finished_at"))
      <*> O.marshallField C.messageOrdinal (O.nullableField (O.integerField "thread_ordinal"))
      <*> O.marshallField C.messagePlan (O.nullableField (identityField "plan_id"))

messageIdField :: O.FieldDefinition O.NotNull MessageId
messageIdField =
  Entity.addForeignKeyConstraintTo messageTable

messageProjectField :: O.FieldDefinition O.NotNull ProjectId
messageProjectField =
  projectIdField

messageThreadKindField :: O.FieldDefinition O.NotNull C.ThreadKind
messageThreadKindField =
  enumField C.threadKindText "thread_kind"

messageUnitField :: O.FieldDefinition O.Nullable (Maybe WorkUnitId)
messageUnitField =
  O.nullableField (identityField "unit_id")

messageThreadRunField :: O.FieldDefinition O.Nullable (Maybe RunId)
messageThreadRunField =
  O.nullableField (identityField "thread_run_id")

messageStateField :: O.FieldDefinition O.Nullable (Maybe C.ReplyState)
messageStateField =
  O.nullableField (enumField C.replyStateText "state")

messageReplyToField :: O.FieldDefinition O.Nullable (Maybe MessageId)
messageReplyToField =
  O.nullableField (identityField "reply_to_id")

-- | Unique: a form sent twice makes one message.
messageSubmissionField :: O.FieldDefinition O.Nullable (Maybe T.Text)
messageSubmissionField =
  O.addUniqueConstraint (O.nullableField (O.boundedTextField "submission" 64))

threadMarshaller :: O.SqlMarshaller C.Thread C.Thread
threadMarshaller =
  O.marshallPartial $
    toThread
      <$> O.marshallField C.threadKind messageThreadKindField
      <*> O.marshallField unitOf messageUnitField
      <*> O.marshallField runOf messageThreadRunField
 where
  unitOf thread =
    case thread of
      C.ProjectThread -> Nothing
      C.UnitThread unit -> Just unit
      C.ReviewThread unit _ -> Just unit
  runOf thread =
    case thread of
      C.ReviewThread _ run -> Just run
      _ -> Nothing
  toThread kind unit run =
    case (kind, unit, run) of
      (C.ProjectKind, Nothing, Nothing) -> Right C.ProjectThread
      (C.UnitKind, Just u, Nothing) -> Right (C.UnitThread u)
      (C.ReviewKind, Just u, Just r) -> Right (C.ReviewThread u r)
      _ -> Left "a message's thread does not match its kind"

data AuthorKind
  = HumanKind
  | EngineerKind
  deriving (Bounded, Enum, Eq)

authorKindText :: AuthorKind -> T.Text
authorKindText kind =
  T.pack $
    case kind of
      HumanKind -> "human"
      EngineerKind -> "engineer"

authorMarshaller :: O.SqlMarshaller C.Author C.Author
authorMarshaller =
  O.marshallPartial $
    toAuthor
      <$> O.marshallField kindOf (enumField authorKindText "author_kind")
      <*> O.marshallField humanOf (O.nullableField (O.prefixField "author" humanIdField))
 where
  kindOf author =
    case author of
      C.HumanAuthor _ -> HumanKind
      C.EngineerAuthor -> EngineerKind
  humanOf author =
    case author of
      C.HumanAuthor h -> Just h
      C.EngineerAuthor -> Nothing
  toAuthor kind human =
    case (kind, human) of
      (HumanKind, Just h) -> Right (C.HumanAuthor h)
      (EngineerKind, Nothing) -> Right C.EngineerAuthor
      _ -> Left "a message's author does not match its kind"

-- | The message a model call answers (none: a run's invocation).
invocationMessageField :: O.FieldDefinition O.Nullable (Maybe MessageId)
invocationMessageField =
  O.nullableField messageIdField

-- Requirements and decisions ---------------------------------------------------------

-- | Approved revisions are numbered once each per project; drafts have no number.
requirementsTable :: Entity.Table P.Requirements
requirementsTable =
  O.addTableConstraints [O.uniqueConstraint (O.fieldName requirementsProjectField :| [O.fieldName requirementsNumberField])]
    . Entity.mkEntityTable "requirements_revision" (O.coerceField Entity.entityIdField)
    $ P.Requirements
      <$> O.marshallField P.requirementsProjectId requirementsProjectField
      <*> O.marshallField P.requirementsNumber requirementsNumberField
      <*> O.marshallField P.requirementsState requirementsStateField
      <*> O.marshallField P.requirementsBody (O.unboundedTextField "body")
      <*> O.marshallField P.requirementsSource (O.unboundedTextField "source")
      <*> O.marshallField P.requirementsMessage (O.nullableField (identityField "message_id"))
      <*> O.marshallField P.requirementsBasedOn (O.nullableField (O.integerField "based_on"))
      <*> O.marshallField P.requirementsAuthor (O.prefixField "author" humanIdField)
      <*> O.marshallField P.requirementsApprovedBy approvedBy
      <*> O.marshallField P.requirementsApprovedAt approvedAt
      <*> O.marshallField P.requirementsEdits (O.integerField "edits")

requirementsProjectField :: O.FieldDefinition O.NotNull ProjectId
requirementsProjectField =
  projectIdField

requirementsStateField :: O.FieldDefinition O.NotNull P.DocState
requirementsStateField =
  P.docStateField

requirementsNumberField :: O.FieldDefinition O.Nullable (Maybe Int32)
requirementsNumberField =
  O.nullableField (O.integerField "number")

approvedBy :: O.FieldDefinition O.Nullable (Maybe HumanId)
approvedBy =
  O.nullableField (O.prefixField "approved_by" humanIdField)

approvedAt :: O.FieldDefinition O.Nullable (Maybe Time.UTCTime)
approvedAt =
  O.nullableField (O.utcTimestampField "approved_at")

decisionTable :: Entity.Table P.Decision
decisionTable =
  Entity.mkEntityTable "decision" (O.coerceField Entity.entityIdField) $
    P.Decision
      <$> O.marshallField P.decisionProjectId decisionProjectField
      <*> O.marshallField P.decisionTitle (O.boundedTextField "title" 200)
      <*> O.marshallField P.decisionBody (O.unboundedTextField "body")
      <*> O.marshallField P.decisionState decisionStateField
      <*> O.marshallField P.decisionMessage (O.nullableField (identityField "message_id"))
      <*> O.marshallField P.decisionRecordedBy (O.prefixField "recorded_by" humanIdField)
      <*> O.marshallField P.decisionDecidedBy (O.nullableField (O.prefixField "decided_by" humanIdField))
      <*> O.marshallField P.decisionDecidedAt (O.nullableField (O.utcTimestampField "decided_at"))
      <*> O.marshallField P.decisionSupersedes (O.nullableField (identityField "supersedes_id"))

decisionProjectField :: O.FieldDefinition O.NotNull ProjectId
decisionProjectField =
  projectIdField

decisionStateField :: O.FieldDefinition O.NotNull P.DecisionState
decisionStateField =
  enumField P.decisionStateText "state"

-- Plans ------------------------------------------------------------------------------

planTable :: Entity.Table P.Plan
planTable =
  O.addTableConstraints [O.uniqueConstraint (O.fieldName planProjectField :| [O.fieldName planNumberField])]
    . Entity.mkEntityTable "plan_revision" (O.coerceField Entity.entityIdField)
    $ P.Plan
      <$> O.marshallField P.planProjectId planProjectField
      <*> O.marshallField P.planNumber planNumberField
      <*> O.marshallField P.planState planStateField
      <*> O.marshallField P.planDocument (fleeceField P.planDocumentSchema "document")
      <*> O.marshallField P.planRequirements (O.nullableField (O.integerField "requirements"))
      <*> O.marshallField P.planExtends (O.nullableField (O.integerField "extends"))
      <*> O.marshallField P.planDecisions (O.nullableField (fleeceField (FC.list identitySchema) "decisions"))
      <*> O.marshallField P.planSource (O.unboundedTextField "source")
      <*> O.marshallField P.planMessage (O.nullableField (identityField "message_id"))
      <*> O.marshallField P.planAuthor (O.prefixField "author" humanIdField)
      <*> O.marshallField P.planApprovedBy approvedBy
      <*> O.marshallField P.planApprovedAt approvedAt
      <*> O.marshallField P.planEdits (O.integerField "edits")
      <*> O.marshallField P.planMode (O.nullableField (enumField P.approvalModeText "mode"))

planProjectField :: O.FieldDefinition O.NotNull ProjectId
planProjectField =
  projectIdField

planStateField :: O.FieldDefinition O.NotNull P.DocState
planStateField =
  P.docStateField

planNumberField :: O.FieldDefinition O.Nullable (Maybe Int32)
planNumberField =
  O.nullableField (O.integerField "number")

-- Inbox ------------------------------------------------------------------------------

-- | One entry per kind, run and moment it waits since: recording one twice is a no-op.
noticeTable :: Entity.Table N.Notice
noticeTable =
  O.addTableConstraints [O.uniqueConstraint (O.fieldName noticeKindField :| [O.fieldName noticeRunField, O.fieldName noticeEpisodeField])]
    . O.addTableIndexes [O.nonUniqueIndex (O.fieldName noticeProjectField :| [])]
    . Entity.mkEntityTable "notice" (O.coerceField Entity.entityIdField)
    $ N.Notice
      <$> O.marshallField N.noticeProjectId noticeProjectField
      <*> O.marshallField N.noticeKind noticeKindField
      <*> O.marshallField N.noticeUnit (O.nullableField (identityField "unit_id"))
      <*> O.marshallField N.noticeRun noticeRunField
      <*> O.marshallField N.noticeEpisode noticeEpisodeField
      <*> O.marshallField N.noticeRevision (O.nullableField (O.integerField "contract_revision"))
      <*> O.marshallField N.noticePlan noticePlanField
      <*> O.marshallField N.noticeTitle (O.unboundedTextField "title")
      <*> O.marshallField N.noticeBody (O.unboundedTextField "body")
      <*> O.marshallField N.noticeResolution (O.unboundedTextField "resolution")
      <*> O.marshallField N.noticeResolvedBy (O.nullableField (O.prefixField "resolved_by" humanIdField))
      <*> O.marshallField N.noticeResolvedAt noticeResolvedAtField

noticeResolvedAtField :: O.FieldDefinition O.Nullable (Maybe Time.UTCTime)
noticeResolvedAtField =
  O.nullableField (O.utcTimestampField "resolved_at")

noticeProjectField :: O.FieldDefinition O.NotNull ProjectId
noticeProjectField =
  projectIdField

noticeKindField :: O.FieldDefinition O.NotNull N.NoticeKind
noticeKindField =
  enumField N.noticeKindText "kind"

noticeRunField :: O.FieldDefinition O.Nullable (Maybe RunId)
noticeRunField =
  O.nullableField (identityField "run_id")

noticePlanField :: O.FieldDefinition O.Nullable (Maybe PlanId)
noticePlanField =
  O.nullableField (identityField "plan_id")

noticeEpisodeField :: O.FieldDefinition O.Nullable (Maybe Time.UTCTime)
noticeEpisodeField =
  O.nullableField (O.utcTimestampField "episode")

noticeReadTable :: Entity.Table N.NoticeRead
noticeReadTable =
  O.addTableConstraints [O.uniqueConstraint (O.fieldName noticeReadNoticeField :| [O.fieldName noticeReadHumanField])]
    . Entity.mkEntityTable "notice_read" (O.coerceField Entity.entityIdField)
    $ N.NoticeRead
      <$> O.marshallField N.readNotice noticeReadNoticeField
      <*> O.marshallField N.readHuman noticeReadHumanField

noticeReadNoticeField :: O.FieldDefinition O.NotNull NoticeId
noticeReadNoticeField =
  Entity.addForeignKeyConstraintTo noticeTable

noticeReadHumanField :: O.FieldDefinition O.NotNull HumanId
noticeReadHumanField =
  humanIdField
