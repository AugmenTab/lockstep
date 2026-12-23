{- | The canonical Work Queue's rules, pure. A project's Work Units sit in six
columns, each an ordered list. Ready is the queue an Engineer will take work
from: the first Ready unit, in the project's full order, whose prerequisites
are satisfied. Filters in the interface never reach these functions.

In this release only Backlog and Ready are managed by people. In progress,
In review and Done are entered only by real execution, verification and
acceptance, which do not exist yet, so every move into them is refused with
the reason; nothing here pretends otherwise.
-}
module Lockstep.Kernel.Queue
  ( Column (..)
  , columnText
  , columnLabel
  , allColumns
  , DependencyKind (..)
  , dependencyKindText
  , dependencyKindLabel
  , Card (..)
  , Edge (..)
  , prerequisiteSatisfied
  , Verdict (..)
  , prerequisiteVerdicts
  , unsatisfiedPrerequisites
  , firstEligible
  , skippedAhead
  , DependencyRefusal (..)
  , dependencyRefusal
  , renderDependencyRefusal
  , reaches
  , reachable
  , MoveRefusal (..)
  , moveRefusal
  , renderMoveRefusal
  , placeAt
  ) where

import Data.List qualified as L
import Data.Maybe (isNothing)
import Data.Set qualified as Set
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (Show)

import Lockstep.Kernel.Identity (WorkUnitId)

data Column
  = Backlog
  | Ready
  | InProgress
  | NeedsAttention
  | InReview
  | Done
  deriving (Bounded, Enum, Eq, Ord, Show)

columnText :: Column -> T.Text
columnText column =
  T.pack $
    case column of
      Backlog -> "backlog"
      Ready -> "ready"
      InProgress -> "in-progress"
      NeedsAttention -> "needs-attention"
      InReview -> "in-review"
      Done -> "done"

columnLabel :: Column -> T.Text
columnLabel column =
  T.pack $
    case column of
      Backlog -> "Backlog"
      Ready -> "Ready"
      InProgress -> "In progress"
      NeedsAttention -> "Needs attention"
      InReview -> "In review"
      Done -> "Done"

allColumns :: [Column]
allColumns =
  [minBound .. maxBound]

{- | A technical prerequisite is satisfied by technically accepted work (In
review or Done); a human-approval prerequisite needs the person's acceptance
(Done).
-}
data DependencyKind
  = Technical
  | HumanApproval
  deriving (Bounded, Enum, Eq, Ord, Show)

dependencyKindText :: DependencyKind -> T.Text
dependencyKindText kind =
  T.pack $
    case kind of
      Technical -> "technical"
      HumanApproval -> "human-approval"

dependencyKindLabel :: DependencyKind -> T.Text
dependencyKindLabel kind =
  T.pack $
    case kind of
      Technical -> "Technical acceptance"
      HumanApproval -> "Human approval"

-- | A Work Unit as the rules see it.
data Card
  = Card
  { cardId :: WorkUnitId
  , cardColumn :: Column
  }
  deriving (Eq, Show)

-- | The unit depends on the prerequisite.
data Edge
  = Edge
  { edgeUnit :: WorkUnitId
  , edgePrerequisite :: WorkUnitId
  , edgeKind :: DependencyKind
  }
  deriving (Eq, Show)

prerequisiteSatisfied :: DependencyKind -> Column -> Bool
prerequisiteSatisfied kind column =
  case kind of
    Technical -> column == InReview || column == Done
    HumanApproval -> column == Done

-- | One evaluation shared by eligibility, the board and claim evidence.
data Verdict = Verdict
  { verdictEdge :: Edge
  , verdictColumn :: Maybe Column
  , verdictSatisfied :: Bool
  }
  deriving (Eq, Show)

prerequisiteVerdicts :: [Card] -> [Edge] -> WorkUnitId -> [Verdict]
prerequisiteVerdicts cards edges unit =
  [ Verdict edge column (maybe False (prerequisiteSatisfied (edgeKind edge)) column)
  | edge <- edges
  , edgeUnit edge == unit
  , let
      column = cardColumn <$> L.find ((== edgePrerequisite edge) . cardId) cards
  ]

unsatisfiedPrerequisites :: [Card] -> [Edge] -> WorkUnitId -> [Edge]
unsatisfiedPrerequisites cards edges unit =
  [verdictEdge v | v <- prerequisiteVerdicts cards edges unit, not (verdictSatisfied v)]

{- | The first Ready card, in the given (full) order, with every prerequisite
satisfied. Blocked cards ahead of it are skipped, not removed.
-}
firstEligible :: [Card] -> [Edge] -> Maybe WorkUnitId
firstEligible cards edges =
  cardId
    <$> L.find
      (\card -> cardColumn card == Ready && L.null (unsatisfiedPrerequisites cards edges (cardId card)))
      cards

{- | The Ready cards ahead of the first eligible one (all of Ready when none
is eligible) that are skipped because a prerequisite is not satisfied, each
with what it waits for, so the skip is shown rather than hidden.
-}
skippedAhead :: [Card] -> [Edge] -> [(WorkUnitId, [Edge])]
skippedAhead cards edges =
  let
    eligible = firstEligible cards edges
    ahead = L.takeWhile ((/= eligible) . Just . cardId) (L.filter ((== Ready) . cardColumn) cards)
  in
    [ (cardId c, waits)
    | c <- ahead
    , let
        waits = unsatisfiedPrerequisites cards edges (cardId c)
    , not (L.null waits)
    ]

data DependencyRefusal
  = SelfDependency
  | PrerequisiteNotInProject
  | AlreadyDependent
  | WouldCreateCycle
  deriving (Eq, Show)

-- | Whether the unit may depend on the prerequisite, given the project's cards and edges.
dependencyRefusal :: [Card] -> [Edge] -> WorkUnitId -> WorkUnitId -> Maybe DependencyRefusal
dependencyRefusal cards edges unit prerequisite
  | unit == prerequisite = Just SelfDependency
  | isNothing (L.find ((== prerequisite) . cardId) cards) = Just PrerequisiteNotInProject
  | isNothing (L.find ((== unit) . cardId) cards) = Just PrerequisiteNotInProject
  | L.any (\e -> edgeUnit e == unit && edgePrerequisite e == prerequisite) edges = Just AlreadyDependent
  | reaches edges prerequisite unit = Just WouldCreateCycle
  | otherwise = Nothing

renderDependencyRefusal :: DependencyRefusal -> T.Text
renderDependencyRefusal refusal =
  T.pack $
    case refusal of
      SelfDependency -> "A Work Unit cannot depend on itself."
      PrerequisiteNotInProject -> "Prerequisites must be Work Units of the same project."
      AlreadyDependent -> "That prerequisite is already recorded."
      WouldCreateCycle -> "That prerequisite already depends on this Work Unit, so the dependency would form a cycle."

-- | Whether @from@ depends, directly or transitively, on @to@.
reaches :: [Edge] -> WorkUnitId -> WorkUnitId -> Bool
reaches edges from to = Set.member to (reachable prerequisites [from])
 where
  prerequisites unit = fmap edgePrerequisite (L.filter ((== unit) . edgeUnit) edges)

-- Shared by recorded dependencies and mixed plan-key / queue-ID graphs.
reachable :: Ord a => (a -> [a]) -> [a] -> Set.Set a
reachable adjacent = go Set.empty
 where
  go seen [] = seen
  go seen (next : rest)
    | Set.member next seen = go seen rest
    | otherwise = go (Set.insert next seen) (adjacent next <> rest)

data MoveRefusal
  = ActiveWorkUsesControls
  | EngineerSelectsWork
  | RequiresVerifiedReview
  | RequiresTechnicalAcceptance
  | AttentionNeedsQuestion
  | LeavesThroughEditor
  deriving (Eq, Show)

{- | Whether a person may move a unit between these columns. Moving within a
column is reordering and always allowed.
-}
moveRefusal :: Column -> Column -> Maybe MoveRefusal
moveRefusal from to
  | from == to = Nothing
  | from == InProgress = Just ActiveWorkUsesControls
  | to == InProgress = Just EngineerSelectsWork
  | to == InReview = Just RequiresVerifiedReview
  | to == Done = Just RequiresTechnicalAcceptance
  | to == NeedsAttention = Just AttentionNeedsQuestion
  | from `L.elem` [NeedsAttention, InReview, Done] = Just LeavesThroughEditor
  | otherwise = Nothing

renderMoveRefusal :: MoveRefusal -> T.Text
renderMoveRefusal refusal =
  T.pack $
    case refusal of
      ActiveWorkUsesControls -> "Active work is interrupted with the Engineer's Pause or Stop controls."
      EngineerSelectsWork -> "The Engineer takes the first eligible Work Unit from Ready; work cannot be dragged into In progress."
      RequiresVerifiedReview -> "Only successful verification and independent review move work into In review. No engineering has run."
      RequiresTechnicalAcceptance -> "Only technically accepted work can be marked Done. No work has been accepted."
      AttentionNeedsQuestion -> "Questions for people arrive with the Engineer conversation, which is not available yet."
      LeavesThroughEditor -> "Use the Work Unit editor to record why this work should change."

{- | The list with the item inserted at the index (clamped to the list), after
removing any equal item first.
-}
placeAt :: Eq a => Int -> a -> [a] -> [a]
placeAt index item items =
  let
    rest = L.filter (/= item) items
    (before, after) = L.splitAt (max 0 index) rest
  in
    before <> [item] <> after
