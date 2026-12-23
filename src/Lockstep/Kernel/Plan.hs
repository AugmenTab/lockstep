{- | An implementation plan's rules, pure. A plan is phase-ordered Work Units
with explicit prerequisites; approving it puts each new entry into the
project's one queue as an ordinary Work Unit, linked to its entry by the
entry's stable key ('EntryKey'). Phases order and group the work: they are not
gates, and nothing here dispatches anything.

'planProblems' says why a plan cannot be approved as it is (shape, bounds and
graph); 'reconcile' says what approving a revision does to the queue: which
entries are new, which are kept as they are, which change a unit that has not
started, and why a change that would rewrite work already taken up, or drop
queued work, is refused.
-}
module Lockstep.Kernel.Plan
  ( EntryKey
  , entryKeyFromText
  , entryKeyText
  , entryKeyFor
  , existingUnit
  , PhaseCode (..)
  , parsePhaseCode
  , phaseCodeText
  , subphaseText
  , PlanDependency (..)
  , PlanEntry (..)
  , maxEntries
  , planProblems
  , findCycle
  , sortedEntries
  , phasesOf
  , UnitFacts (..)
  , Reconciled (..)
  , Change (..)
  , changeEntry
  , reconcile
  , reconcileWith
  , editable
  ) where

import Control.Applicative ((<|>))
import Data.Char qualified as Char
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (isNothing, mapMaybe)
import Data.Set qualified as Set
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Read (readMaybe)
import Text.Show (Show, show)

import Lockstep.Kernel.Identity (WorkUnitId (..), parseIdentity)
import Lockstep.Kernel.Queue (Column (..), DependencyKind (..), columnLabel)

{- | An entry's stable identity within its project's plans: lowercase letters,
digits, @.@, @_@ and @-@, starting with a letter or digit, at most 64.
-}
newtype EntryKey
  = EntryKey T.Text
  deriving (Eq, Ord, Show)

entryKeyFromText :: T.Text -> Either T.Text EntryKey
entryKeyFromText raw =
  let
    key = T.strip raw
    allowed c = Char.isAsciiLower c || Char.isDigit c || c `L.elem` ['.', '_', '-']
  in
    case T.uncons key of
      Nothing -> Left (T.pack "A Work Unit's identifier cannot be empty.")
      Just (first, _)
        | T.length key > 64 -> Left (T.pack "A Work Unit's identifier must be no longer than 64 characters: " <> T.take 64 key <> T.pack "…")
        | not (Char.isAsciiLower first || Char.isDigit first) || not (T.all allowed key) ->
            Left (T.pack "A Work Unit's identifier uses lowercase letters, digits, '.', '_' and '-', starting with a letter or digit: " <> T.take 64 key)
        | otherwise -> Right (EntryKey key)

existingUnit :: EntryKey -> Maybe WorkUnitId
existingUnit key = T.stripPrefix (T.pack "existing-") (entryKeyText key) >>= parseIdentity

entryKeyText :: EntryKey -> T.Text
entryKeyText (EntryKey key) =
  key

-- | The identifier a new entry is given: @unit-n@.
entryKeyFor :: Int -> EntryKey
entryKeyFor n =
  EntryKey (T.pack ("unit-" <> show (max 0 n)))

{- | Where an entry sits: its phase (1, 2, …) and subphase (1, 1.2, …),
ordered as numbers, so phase 10 comes after phase 9.
-}
data PhaseCode
  = PhaseCode
  { phaseNumber :: Int
  , phaseSub :: [Int]
  }
  deriving (Eq, Ord, Show)

-- | A phase (digits) and a subphase (digits, separated by '.').
parsePhaseCode :: T.Text -> T.Text -> Either T.Text PhaseCode
parsePhaseCode phase subphase =
  case (number (T.strip phase), traverse number (T.splitOn (T.pack ".") (T.strip subphase))) of
    (Just p, Just s) | p >= 1 && p <= 999 && L.all (<= 999) s -> Right (PhaseCode p s)
    (Nothing, _) -> Left (T.pack "A phase is a whole number from 1 to 999: " <> T.take 20 phase)
    _ -> Left (T.pack "A subphase is whole numbers separated by '.', such as 1 or 2.1: " <> T.take 20 subphase)
 where
  number t
    | T.null t || T.length t > 3 || not (T.all Char.isDigit t) = Nothing
    | otherwise = readMaybe (T.unpack t)

phaseCodeText :: PhaseCode -> T.Text
phaseCodeText code =
  T.pack (show (phaseNumber code)) <> T.pack "." <> subphaseText code

subphaseText :: PhaseCode -> T.Text
subphaseText =
  T.intercalate (T.pack ".") . fmap (T.pack . show) . phaseSub

data PlanDependency
  = PlanDependency
  { dependsOn :: EntryKey
  , dependsKind :: DependencyKind
  }
  deriving (Eq, Show)

-- | One planned Work Unit.
data PlanEntry
  = PlanEntry
  { entryKey :: EntryKey
  , entryPhase :: PhaseCode
  , entryTitle :: T.Text
  , entryDescription :: T.Text
  , entryAcceptance :: T.Text
  , entryDependencies :: [PlanDependency]
  }
  deriving (Eq, Show)

-- | The most entries one plan holds (an increment is several units, not hundreds).
maxEntries :: Int
maxEntries =
  60

{- | Why the plan cannot be approved as it is, each reason once, or none:
no entries or too many; a duplicate identifier; an empty or overlong title,
description or acceptance requirement; a prerequisite that is not in the
plan, is the entry itself, is named twice, or sits in a later phase; a cycle.
That the plan is well formed says nothing of whether it is right or buildable.
-}
planProblems :: [PlanEntry] -> [T.Text]
planProblems entries =
  L.nub $
    [T.pack "The plan has no Work Units. Add at least one." | L.null entries]
      <> [T.pack ("A plan holds at most " <> show maxEntries <> " Work Units.") | L.length entries > maxEntries]
      <> [T.pack "Two Work Units share the identifier " <> entryKeyText k <> T.pack "; identifiers must be unique." | k <- duplicates (fmap entryKey entries)]
      <> [T.pack "Use existing- only for references to queued units." | e <- entries, T.isPrefixOf (T.pack "existing-") (entryKeyText (entryKey e))]
      <> L.concatMap textProblems entries
      <> L.concatMap dependencyProblems entries
      <> [T.pack "The plan's prerequisites form a cycle: " <> T.intercalate (T.pack " → ") (fmap titleOf c) <> T.pack "." | Just c <- [cycleIn entries]]
 where
  byKey = Map.fromList [(entryKey e, e) | e <- entries]
  titleOf k = maybe (entryKeyText k) entryTitle (Map.lookup k byKey)
  named e = T.pack "“" <> (if T.null (T.strip (entryTitle e)) then entryKeyText (entryKey e) else T.take 80 (entryTitle e)) <> T.pack "”"
  textProblems e =
    [ problem
    | (bad, problem) <-
        [ (T.null (T.strip (entryTitle e)), T.pack "The Work Unit " <> entryKeyText (entryKey e) <> T.pack " has no title.")
        , (T.length (entryTitle e) > 200, named e <> T.pack ": the title must be no longer than 200 characters.")
        , (T.null (T.strip (entryDescription e)), named e <> T.pack " has no description.")
        , (T.length (entryDescription e) > 8000, named e <> T.pack ": the description must be no longer than 8000 characters.")
        , (T.null (T.strip (entryAcceptance e)), named e <> T.pack " has no acceptance requirements: say how its result is verified.")
        , (T.length (entryAcceptance e) > 8000, named e <> T.pack ": the acceptance requirements must be no longer than 8000 characters.")
        , (L.length (entryDependencies e) > 20, named e <> T.pack " has more than 20 prerequisites.")
        ]
    , bad
    ]
  dependencyProblems e =
    [ named e <> T.pack " names the prerequisite " <> entryKeyText k <> T.pack " twice."
    | k <- duplicates (fmap dependsOn (entryDependencies e))
    ]
      <> mapMaybe (dependencyProblem e) (entryDependencies e)
  dependencyProblem e d
    | dependsOn d == entryKey e = Just (named e <> T.pack " cannot depend on itself.")
    | otherwise =
        case Map.lookup (dependsOn d) byKey of
          Nothing | Just _ <- existingUnit (dependsOn d) -> Nothing
          Nothing -> Just (named e <> T.pack " depends on " <> entryKeyText (dependsOn d) <> T.pack ", which is not in this plan.")
          Just p
            | phaseNumber (entryPhase p) > phaseNumber (entryPhase e) ->
                Just (named e <> T.pack " (phase " <> phaseCodeText (entryPhase e) <> T.pack ") depends on " <> named p <> T.pack " in a later phase (" <> phaseCodeText (entryPhase p) <> T.pack ").")
            | otherwise -> Nothing

duplicates :: Ord a => [a] -> [a]
duplicates items =
  Map.keys (Map.filter (> (1 :: Int)) (Map.fromListWith (+) [(i, 1) | i <- items]))

-- | A cycle among the entries' prerequisites (the keys along it), if there is one.
cycleIn :: [PlanEntry] -> Maybe [EntryKey]
cycleIn entries =
  findCycle (Map.fromList [(entryKey e, fmap dependsOn (entryDependencies e)) | e <- entries])

{- | A cycle in a graph given as each node's successors (the nodes along it,
the first repeated at the end), if there is one.
-}
findCycle :: Ord a => Map.Map a [a] -> Maybe [a]
findCycle edges =
  snd (L.foldl' start (Set.empty, Nothing) (Map.keys edges))
 where
  start (done, found) key =
    case found of
      Just _ -> (done, found)
      Nothing -> visit [] (done, Nothing) key
  -- Depth first; a key finished once is never walked again.
  visit path (done, found) key
    | key `L.elem` path = (done, Just (key : L.reverse (L.takeWhile (/= key) path) <> [key]))
    | Set.member key done = (done, found)
    | otherwise =
        let
          (after, inner) =
            L.foldl'
              ( \(d, f) next -> case f of
                  Just _ -> (d, f)
                  Nothing -> visit (key : path) (d, Nothing) next
              )
              (done, Nothing)
              (Map.findWithDefault [] key edges)
        in
          (Set.insert key after, inner)

-- | In phase and subphase order (as numbers), keeping the given order between equals.
sortedEntries :: [PlanEntry] -> [PlanEntry]
sortedEntries =
  L.sortOn entryPhase

-- | The phases, in order, each with its entries in order.
phasesOf :: [PlanEntry] -> [(Int, [PlanEntry])]
phasesOf entries =
  [ (p, L.filter ((== p) . phaseNumber . entryPhase) sorted)
  | p <- L.nub (fmap (phaseNumber . entryPhase) sorted)
  ]
 where
  sorted = sortedEntries entries

-- | A queued Work Unit an approved entry made, as it is now.
data UnitFacts
  = UnitFacts
  { factUnit :: WorkUnitId
  , factColumn :: Column
  , factStarted :: Bool
  -- ^ a run of it was ever made
  , factTitle :: T.Text
  , factDescription :: T.Text
  , factAcceptance :: T.Text
  , factPrerequisites :: [(WorkUnitId, DependencyKind)]
  }
  deriving (Eq, Show)

-- | A unit that has never been started and waits in Backlog or Ready.
editable :: UnitFacts -> Bool
editable facts =
  not (factStarted facts) && factColumn facts `L.elem` [Backlog, Ready]

-- | What approving the revision does with one entry.
data Change
  = -- | a new Work Unit
    Added PlanEntry
  | -- | its unit, as it is
    Retained PlanEntry UnitFacts
  | -- | its unit, not yet started, changed to the entry
    Amended PlanEntry UnitFacts
  deriving (Eq, Show)

changeEntry :: Change -> PlanEntry
changeEntry change =
  case change of
    Added e -> e
    Retained e _ -> e
    Amended e _ -> e

data Reconciled
  = Reconciled
  { reconciledChanges :: [Change]
  -- ^ every entry of the revision, in plan order
  , reconciledRefusals :: [T.Text]
  -- ^ why approving it would rewrite or drop work already queued; empty when it may be approved
  }
  deriving (Eq, Show)

{- | The revision against the queue: every entry whose key already has a unit
(an earlier approved entry made it) is kept or, when its text or its
prerequisites among the plan's units differ from the unit as it is now,
amended; that is refused unless the unit has never been started and waits in
Backlog or Ready. Every other entry is new. A unit an earlier revision made
that the revision leaves out is refused too: a revision never drops queued
work. Prerequisites on units outside the plan (added by a person) are not the
plan's and are kept as they are.
-}
reconcile :: Map.Map EntryKey UnitFacts -> [PlanEntry] -> Reconciled
reconcile = reconcileWith []

reconcileWith :: [PlanEntry] -> Map.Map EntryKey UnitFacts -> [PlanEntry] -> Reconciled
reconcileWith previous linked draft =
  Reconciled
    { reconciledChanges = fmap change (sortedEntries draft)
    , reconciledRefusals = L.concatMap refusal (sortedEntries draft) <> dropped
    }
 where
  unitOf key = existingUnit key <|> (factUnit <$> Map.lookup key linked)
  wanted e = L.sort [(u, dependsKind d) | d <- entryDependencies e, Just u <- [unitOf (dependsOn d)]]
  wantsNew e = L.any (isNothing . unitOf . dependsOn) (entryDependencies e)
  current e facts =
    let
      governed = fmap fst (wanted e <> L.concatMap wanted (L.filter ((== entryKey e) . entryKey) previous))
    in
      L.sort [edge | edge@(unit, _) <- factPrerequisites facts, unit `L.elem` governed]
  differs e facts =
    T.strip (entryTitle e) /= T.strip (factTitle facts)
      || T.strip (entryDescription e) /= T.strip (factDescription facts)
      || T.strip (entryAcceptance e) /= T.strip (factAcceptance facts)
      || wanted e /= current e facts
      || wantsNew e
  change e =
    case Map.lookup (entryKey e) linked of
      Nothing -> Added e
      Just facts
        | differs e facts -> Amended e facts
        | otherwise -> Retained e facts
  refusal e =
    case change e of
      Amended _ facts
        | not (editable facts) ->
            [ T.pack "“"
                <> T.take 80 (factTitle facts)
                <> T.pack "” is "
                <> (if factStarted facts then T.pack "already being worked on or was worked on" else T.pack "in " <> columnLabel (factColumn facts))
                <> T.pack " (now in "
                <> columnLabel (factColumn facts)
                <> T.pack "), so this revision cannot change it. Keep the entry as it is, and correct, cancel or add a Work Unit from the queue instead."
            ]
      _ -> []
  draftKeys = Set.fromList (fmap entryKey draft)
  dropped =
    [ T.pack "“" <> T.take 80 (factTitle facts) <> T.pack "” is in the queue already (" <> entryKeyText key <> T.pack "); a plan revision does not remove queued work. Keep its entry, and cancel the Work Unit itself if it is no longer wanted."
    | (key, facts) <- Map.toList linked
    , not (Set.member key draftKeys)
    ]
