{-# LANGUAGE TypeFamilies #-}

{- | A project's requirements, decisions and implementation plans. Each
requirements revision and plan revision is a row: a draft can be edited or
discarded, and approving it gives it the next revision number, after which it
never changes. Approved revisions are all kept.

A plan is held as the document a person imports or the Engineer proposes
('PlanDocument'), so a draft with problems can still be shown and corrected;
'planEntries' reads it into the kernel's entries, or says what is wrong.
-}
module Lockstep.Data.Planning
  ( DocState (..)
  , docStateText
  , docStateField
  , Requirements (..)
  , RequirementsId (..)
  , DecisionState (..)
  , decisionStateText
  , decisionStateLabel
  , Decision (..)
  , DecisionId (..)
  , ApprovalMode (..)
  , approvalModeText
  , Plan (..)
  , PlanId (..)
  , PlanDocument (..)
  , PlanUnitDoc (..)
  , DependencyDoc (..)
  , DependencyKindDoc (..)
  , planDocumentSchema
  , PlanPart (..)
  , planPartSchema
  , planUnitsSchema
  , planEntries
  , entryDocument
  , emptyUnitDoc
  ) where

import Data.Text qualified as T
import Data.Time qualified as Time
import Fleece.Core ((#+))
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Text.Show (show)

import Lockstep.Data.Text (enumField)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (DecisionId (..), HumanId, MessageId, PlanId (..), ProjectId, RequirementsId (..))
import Lockstep.Kernel.Plan
  ( PhaseCode (..)
  , PlanDependency (..)
  , PlanEntry (..)
  , entryKeyFromText
  , entryKeyText
  , parsePhaseCode
  , subphaseText
  )
import Lockstep.Kernel.Queue (DependencyKind (..))

-- | A revision is a draft until approved; a discarded draft is kept as it was.
data DocState
  = DocDraft
  | DocApproved
  | DocDiscarded
  deriving (Bounded, Enum, Eq)

docStateText :: DocState -> T.Text
docStateText state =
  T.pack $
    case state of
      DocDraft -> "draft"
      DocApproved -> "approved"
      DocDiscarded -> "discarded"

docStateField :: O.FieldDefinition O.NotNull DocState
docStateField =
  enumField docStateText "state"

{- | One revision of the product requirements. A draft has no number; the
approved ones are numbered 1, 2, … in the order approved.
-}
data Requirements
  = Requirements
  { requirementsProjectId :: ProjectId
  , requirementsNumber :: Maybe Int32
  , requirementsState :: DocState
  , requirementsBody :: T.Text
  -- ^ Markdown or plain text, exactly as written or imported
  , requirementsSource :: T.Text
  -- ^ where its text came from: the project description, a file (its name), an edit, a conversation
  , requirementsMessage :: Maybe MessageId
  -- ^ the conversation message it captured last, if any
  , requirementsBasedOn :: Maybe Int32
  -- ^ the approved revision this one revises (none: the first)
  , requirementsAuthor :: HumanId
  , requirementsApprovedBy :: Maybe HumanId
  , requirementsApprovedAt :: Maybe Time.UTCTime
  , requirementsEdits :: Int32
  -- ^ incremented by every saved change, so a change from an outdated page is refused
  }

type instance Entity.EntityKey Requirements = RequirementsId

{- | An agreed decision is in force until a person withdraws it or records
one that supersedes it; either way it is kept.
-}
data DecisionState
  = DecisionAccepted
  | DecisionWithdrawn
  | DecisionSuperseded
  deriving (Bounded, Enum, Eq)

decisionStateText :: DecisionState -> T.Text
decisionStateText state =
  T.pack $
    case state of
      DecisionAccepted -> "accepted"
      DecisionWithdrawn -> "withdrawn"
      DecisionSuperseded -> "superseded"

decisionStateLabel :: DecisionState -> T.Text
decisionStateLabel state =
  T.pack $
    case state of
      DecisionAccepted -> "Agreed"
      DecisionWithdrawn -> "Withdrawn"
      DecisionSuperseded -> "Superseded"

{- | A product or technical choice, recorded by the person who agreed to it
(from the conversation, an Engineer's proposal they accepted, or their own).
-}
data Decision
  = Decision
  { decisionProjectId :: ProjectId
  , decisionTitle :: T.Text
  , decisionBody :: T.Text
  , decisionState :: DecisionState
  , decisionMessage :: Maybe MessageId
  -- ^ the conversation message it came from
  , decisionRecordedBy :: HumanId
  , decisionDecidedBy :: Maybe HumanId
  -- ^ who withdrew or superseded it
  , decisionDecidedAt :: Maybe Time.UTCTime
  , decisionSupersedes :: Maybe DecisionId
  }

type instance Entity.EntityKey Decision = DecisionId

-- | How a plan revision was approved: its new Work Units into Backlog, or into Ready with the Engineer started.
data ApprovalMode
  = ApproveQueue
  | ApproveStart
  deriving (Bounded, Enum, Eq)

approvalModeText :: ApprovalMode -> T.Text
approvalModeText mode =
  T.pack $
    case mode of
      ApproveQueue -> "queue"
      ApproveStart -> "start"

-- | One revision of the implementation plan.
data Plan
  = Plan
  { planProjectId :: ProjectId
  , planNumber :: Maybe Int32
  , planState :: DocState
  , planDocument :: PlanDocument
  , planRequirements :: Maybe Int32
  {- ^ the approved requirements revision it was planned from (none: a plan
  imported or written for a project without requirements)
  -}
  , planExtends :: Maybe Int32
  -- ^ the approved plan revision it revises (none: the first)
  , planDecisions :: Maybe [DecisionId]
  {- ^ the agreed decisions it was planned against, as its requirements
  revision is (none: recorded before decisions were, R4 review)
  -}
  , planSource :: T.Text
  , planMessage :: Maybe MessageId
  -- ^ the Engineer's reply that proposed it, if it did
  , planAuthor :: HumanId
  , planApprovedBy :: Maybe HumanId
  , planApprovedAt :: Maybe Time.UTCTime
  , planEdits :: Int32
  , planMode :: Maybe ApprovalMode
  }

type instance Entity.EntityKey Plan = PlanId

-- | A plan as JSON: imported, proposed by the Engineer, and stored.
data PlanDocument
  = PlanDocument
  { documentSummary :: Maybe T.Text
  , documentUnits :: [PlanUnitDoc]
  }

data PlanUnitDoc
  = PlanUnitDoc
  { unitDocId :: T.Text
  , unitDocPhase :: T.Text
  , unitDocSubphase :: T.Text
  , unitDocTitle :: T.Text
  , unitDocDescription :: T.Text
  , unitDocAcceptance :: T.Text
  , unitDocDependencies :: [DependencyDoc]
  }

data DependencyDoc
  = DependencyDoc
  { dependencyDocId :: T.Text
  , dependencyDocKind :: DependencyKindDoc
  }

data DependencyKindDoc
  = TechnicalDoc
  | HumanDoc
  deriving (Bounded, Enum, Eq)

dependencyKindDocText :: DependencyKindDoc -> T.Text
dependencyKindDocText kind =
  T.pack $
    case kind of
      TechnicalDoc -> "technical"
      HumanDoc -> "human"

described :: String -> FC.Schema t a -> FC.Schema t a
described text =
  FC.describeSchema (T.pack text)

planDocumentSchema :: FC.Fleece t => FC.Schema t PlanDocument
planDocumentSchema =
  FC.describeSchema (T.pack "A phase-ordered implementation plan: the Work Units that build what the approved requirements describe, each independently verifiable, with explicit prerequisites.")
    . FC.object
    $ FC.constructor PlanDocument
      #+ FC.optional "summary" documentSummary (described "Two or three sentences: how the plan builds the product." FC.text)
      #+ FC.required "units" documentUnits (described "The Work Units, in phase order." planUnitsSchema)

-- Numbering belongs to the exchange only. Drafts always hold complete documents.
data PlanPart = PlanPart
  { partNumber :: Maybe Int32
  , partCount :: Maybe Int32
  , partSummary :: Maybe T.Text
  , partUnits :: [PlanUnitDoc]
  }

planPartSchema :: FC.Fleece t => FC.Schema t PlanPart
planPartSchema =
  FC.object $
    FC.constructor PlanPart
      #+ FC.optional "part" partNumber FC.int32
      #+ FC.optional "parts" partCount FC.int32
      #+ FC.optional "summary" partSummary FC.text
      #+ FC.required "units" partUnits planUnitsSchema

planUnitsSchema :: FC.Fleece t => FC.Schema t [PlanUnitDoc]
planUnitsSchema =
  FC.list unitDocSchema

unitDocSchema :: FC.Fleece t => FC.Schema t PlanUnitDoc
unitDocSchema =
  FC.object $
    FC.constructor PlanUnitDoc
      #+ FC.required "id" unitDocId (described "A stable identifier: lowercase letters, digits, '.', '_' or '-', such as setup or parse-input." FC.text)
      #+ FC.required "phase" unitDocPhase (described "The phase, a whole number from 1, as text: \"1\". Phases order the work; they are not approval gates." FC.text)
      #+ FC.required "subphase" unitDocSubphase (described "Its place in the phase, as text: \"1\", \"2\", \"2.1\"." FC.text)
      #+ FC.required "title" unitDocTitle (described "A short title." FC.text)
      #+ FC.required "description" unitDocDescription (described "What the Work Unit builds or changes, precisely enough to plan and review it." FC.text)
      #+ FC.required "acceptance" unitDocAcceptance (described "How its result is verified: the observable behavior and the project's commands that must pass." FC.text)
      #+ FC.required "dependencies" unitDocDependencies (described "Units that must be accepted first. technical: its result is technically accepted; human: a person accepted it." (FC.list dependencyDocSchema))

dependencyDocSchema :: FC.Fleece t => FC.Schema t DependencyDoc
dependencyDocSchema =
  FC.object $
    FC.constructor DependencyDoc
      #+ FC.required "id" dependencyDocId (described "The identifier of a unit in this plan, in the same or an earlier phase." FC.text)
      #+ FC.required "kind" dependencyDocKind (FC.boundedEnum dependencyKindDocText)

{- | The document's units as plan entries, or every unit's problem with its
identifier or its phase (each other rule is 'Lockstep.Kernel.Plan.planProblems'').
-}
planEntries :: PlanDocument -> Either [T.Text] [PlanEntry]
planEntries document =
  let
    converted = fmap entryOf (documentUnits document)
  in
    case lefts converted of
      [] -> Right (rights converted)
      problems -> Left problems
 where
  entryOf doc = do
    key <- entryKeyFromText (unitDocId doc)
    phase <- either (Left . ((titled doc <> T.pack ": ") <>)) Right (parsePhaseCode (unitDocPhase doc) (unitDocSubphase doc))
    dependencies <- traverse dependencyOf (unitDocDependencies doc)
    pure
      PlanEntry
        { entryKey = key
        , entryPhase = phase
        , entryTitle = T.strip (unitDocTitle doc)
        , entryDescription = T.strip (unitDocDescription doc)
        , entryAcceptance = T.strip (unitDocAcceptance doc)
        , entryDependencies = dependencies
        }
  dependencyOf dep = do
    key <- entryKeyFromText (dependencyDocId dep)
    pure
      PlanDependency
        { dependsOn = key
        , dependsKind =
            case dependencyDocKind dep of
              TechnicalDoc -> Technical
              HumanDoc -> HumanApproval
        }
  titled doc =
    if T.null (T.strip (unitDocTitle doc)) then unitDocId doc else T.take 80 (unitDocTitle doc)

-- | An entry as its document unit.
entryDocument :: PlanEntry -> PlanUnitDoc
entryDocument entry =
  PlanUnitDoc
    { unitDocId = entryKeyText (entryKey entry)
    , unitDocPhase = T.pack (show (phaseNumber (entryPhase entry)))
    , unitDocSubphase = subphaseText (entryPhase entry)
    , unitDocTitle = entryTitle entry
    , unitDocDescription = entryDescription entry
    , unitDocAcceptance = entryAcceptance entry
    , unitDocDependencies =
        [ DependencyDoc
            (entryKeyText (dependsOn d))
            ( case dependsKind d of
                Technical -> TechnicalDoc
                HumanApproval -> HumanDoc
            )
        | d <- entryDependencies entry
        ]
    }

-- | A new unit as a person starts writing it.
emptyUnitDoc :: T.Text -> T.Text -> PlanUnitDoc
emptyUnitDoc key subphase =
  PlanUnitDoc key (T.pack "1") subphase T.empty T.empty T.empty []
