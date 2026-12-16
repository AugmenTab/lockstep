{-# LANGUAGE TypeFamilies #-}

{- | The canonical Work Unit: one identity, one place in its project's ordered
queue, one lifecycle column, and where it came from. A revision number guards
against saving over someone else's newer edit.
-}
module Lockstep.Data.WorkUnit
  ( WorkUnit (..)
  , WorkUnitId (..)
  , WorkUnitTitle
  , workUnitTitleFromText
  , workUnitTitleToText
  , workUnitTitleField
  , workUnitTitleValidator
  , Position (..)
  , positionField
  , Revision (..)
  , revisionField
  , initialRevision
  , nextRevision
  , revisionValidator
  , WorkSource (..)
  , workSourceLabel
  , workSourceLabels
  , workSourceDetail
  , workSourceHuman
  , governingPlan
  , columnField
  , columnValidator
  , editableColumn
  ) where

import Data.Maybe (fromMaybe)
import Data.NonEmptyText qualified as NET
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Text (boundedName, enumField)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (HumanId, MessageId, PlanId, ProjectId, WorkUnitId (..))
import Lockstep.Kernel.Plan (EntryKey, entryKeyText)
import Lockstep.Kernel.Queue (Column (..), columnText)
import Lockstep.Validation qualified as V

data WorkUnit
  = WorkUnit
  { workUnitProjectId :: ProjectId
  , workUnitTitle :: WorkUnitTitle
  , workUnitDescription :: T.Text
  , workUnitAcceptance :: T.Text
  , workUnitColumn :: Column
  , workUnitPosition :: Position
  , workUnitRevision :: Revision
  , workUnitSource :: WorkSource
  , workUnitAmendedBy :: Maybe PlanId
  {- ^ a plan's unit: the later approved plan revision that last took it as
  its own (amended it, or kept it before it was ever started), and so governs
  it; none: the revision that made it ('workUnitSource') still does
  -}
  }

type instance Entity.EntityKey WorkUnit = WorkUnitId

newtype WorkUnitTitle
  = WorkUnitTitle NET.NonEmptyText

workUnitTitleFromText :: T.Text -> Either String WorkUnitTitle
workUnitTitleFromText =
  fmap WorkUnitTitle . boundedName "Title" 200

workUnitTitleToText :: WorkUnitTitle -> T.Text
workUnitTitleToText (WorkUnitTitle net) =
  NET.toText net

workUnitTitleField :: O.FieldDefinition O.NotNull WorkUnitTitle
workUnitTitleField =
  O.convertField
    (O.tryConvertSqlType workUnitTitleToText workUnitTitleFromText)
    (O.boundedTextField "title" 200)

workUnitTitleValidator :: V.Validator Orb.FormField WorkUnitTitle
workUnitTitleValidator =
  V.text `V.chain` V.eitherValidator workUnitTitleFromText

-- | The unit's place within its column; lower comes first.
newtype Position
  = Position Int32
  deriving (Eq, Ord)

positionField :: O.FieldDefinition O.NotNull Position
positionField =
  O.coerceField (O.integerField "position")

-- | Incremented by every change a person saves.
newtype Revision
  = Revision Int32
  deriving (Eq, Ord)

revisionField :: O.FieldDefinition O.NotNull Revision
revisionField =
  O.coerceField (O.integerField "revision")

initialRevision :: Revision
initialRevision =
  Revision 1

nextRevision :: Revision -> Revision
nextRevision (Revision n) =
  Revision (n + 1)

revisionValidator :: V.Validator Orb.FormField Revision
revisionValidator =
  Revision <$> V.integral

{- | Where the unit came from, with who put it in the queue: a person's direct
request; an approved plan revision's entry (its stable key); or the project's
conversation (the message it was proposed in or captured from).
-}
data WorkSource
  = DirectRequest HumanId
  | PlanSource HumanId PlanId EntryKey
  | ConversationSource HumanId MessageId (Maybe Int32)
  deriving (Eq)

workSourceLabel :: WorkSource -> T.Text
workSourceLabel source =
  case source of
    DirectRequest _ -> T.pack "Direct request"
    PlanSource {} -> T.pack "Plan"
    ConversationSource {} -> T.pack "Conversation"

-- | Every source's label, in the order the queue's filter offers them.
workSourceLabels :: [T.Text]
workSourceLabels =
  fmap T.pack ["Direct request", "Plan", "Conversation"]

workSourceDetail :: WorkSource -> T.Text
workSourceDetail source =
  case source of
    DirectRequest _ -> T.pack "Entered in Lockstep as a request from a person."
    PlanSource _ _ key -> T.pack "Added from an approved implementation plan (entry " <> entryKeyText key <> T.pack ")."
    ConversationSource {} -> T.pack "Proposed in the project's conversation with its Engineer and added by a person."

-- | Who put the unit in the queue.
workSourceHuman :: WorkSource -> HumanId
workSourceHuman source =
  case source of
    DirectRequest h -> h
    PlanSource h _ _ -> h
    ConversationSource h _ _ -> h

{- | The approved plan revision that governs a plan's unit now: the one that
last took it as its own, else the one that made it. None for other work.
-}
governingPlan :: WorkUnit -> Maybe PlanId
governingPlan unit =
  case workUnitSource unit of
    PlanSource _ made _ -> Just (fromMaybe made (workUnitAmendedBy unit))
    _ -> Nothing

columnField :: O.FieldDefinition O.NotNull Column
columnField =
  enumField columnText "queue_column"

-- | The columns a person may choose directly.
columnValidator :: V.Validator Orb.FormField Column
columnValidator =
  V.boundedEnum columnText

editableColumn :: Column -> Bool
editableColumn column =
  column == Backlog || column == Ready
