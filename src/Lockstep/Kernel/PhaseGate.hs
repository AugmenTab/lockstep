{- | Update 2, DG-08 local Phase signoff (owner decision: option C, with B as
the default). An approved plan designates a human gate where a unit of one
phase depends, by a human-acceptance edge, on a unit of another phase.
Update 4 (A-U3-1, DG-08 ratified with its invariants): the gate governs its
whole gated phase, not only the dependent its edge names. Every unit of that
phase starts only after the person's acceptance (Done) of the gate's
prerequisite: an entry unit with no predecessor, one reached by another path,
and one a later revision adds are all held ('gateHolds'). Every other phase
boundary advances provisionally inside the approved plan's authority. The gate
is part of the approved, digest-bound document, so it is expressed by the plan
and never inferred from scheduling being enabled. Pure.
-}
module Lockstep.Kernel.PhaseGate
  ( PhaseGate (..)
  , humanGates
  , governedBy
  , gateHolds
  , gateCycle
  , gatesRemoved

    -- * Revision-bound signoff (Update 5, DG08-U4-1)
  , GateRequirement (..)
  , gateRequirements
  , requirementsOf
  , unsignedHolds
  ) where

import Data.Graph qualified as G
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (Show)

import Lockstep.Kernel.Plan (EdgeKind (HumanAcceptance), PlanDocument (..), PlanEdge (..), PlanUnit (..), UnitKey, unitDigestText)
import Lockstep.Kernel.Profile (Hasher)

-- | A human gate: the units of a later phase start only after the person's acceptance of the prerequisite.
data PhaseGate
  = PhaseGate
  { gateDependent :: UnitKey
  , gatePrerequisite :: UnitKey
  , gateFromPhase :: T.Text
  , gateToPhase :: T.Text
  }
  deriving (Eq, Show)

-- | The plan's human gates, by dependent then prerequisite.
humanGates :: PlanDocument -> [PhaseGate]
humanGates document =
  L.sortOn
    (\g -> (gateDependent g, gatePrerequisite g))
    [ PhaseGate (edgeDependent e) (edgePrerequisite e) (unitPhase prerequisite) (unitPhase dependent)
    | e <- planEdges document
    , edgeKind e == HumanAcceptance
    , Just dependent <- [unitOf (edgeDependent e)]
    , Just prerequisite <- [unitOf (edgePrerequisite e)]
    , unitPhase dependent /= unitPhase prerequisite
    ]
 where
  unitOf key =
    L.find ((== key) . unitKey) (planUnits document)

-- | The units a gate governs: every unit of its gated phase, whatever edges reach it.
governedBy :: PlanDocument -> PhaseGate -> [UnitKey]
governedBy document gate =
  [unitKey u | u <- planUnits document, unitPhase u == gateToPhase gate]

{- | Each unit some gate governs, with the prerequisites whose acceptance (the
person's Done) releases it: those of every gate into its phase. A unit no
gate governs is not listed. These hold the unit's start only; they are not
its dependencies, so they never give it a Git basis.
-}
gateHolds :: PlanDocument -> [(UnitKey, [UnitKey])]
gateHolds document =
  [ (unitKey u, held)
  | u <- planUnits document
  , let
      held = L.nub [gatePrerequisite g | g <- gates, gateToPhase g == unitPhase u, gatePrerequisite g /= unitKey u]
  , not (L.null held)
  ]
 where
  gates = humanGates document

{- | Whether the plan's gates could never open: some unit waits, through its
edges and the gates that hold it, for itself (for example two phases each
gated on a unit of the other, or a gate whose prerequisite needs a unit of its
gated phase). Such a plan is refused (@gate-cycle@).
-}
gateCycle :: PlanDocument -> Bool
gateCycle document =
  L.any cyclic (G.stronglyConnComp [(u, u, Map.findWithDefault [] u waits) | u <- fmap unitKey (planUnits document)])
 where
  -- R-U4-3: one adjacency map and Tarjan's components (linear), not a list scan per step.
  waits =
    Map.fromListWith
      (<>)
      ( [(edgeDependent e, [edgePrerequisite e]) | e <- planEdges document]
          <> [(u, ps) | (u, ps) <- gateHolds document]
      )
  cyclic component =
    case component of
      G.CyclicSCC _ -> True
      G.AcyclicSCC _ -> False

{- | The gates of the old plan the new one does not keep: its edge dropped or
made technical, one of its units withdrawn, or its units no longer in
different phases. Update 4 (A-U3-1): also a gate that no longer holds a unit
it governed and the new plan still has (the unit moved out of the gated
phase, so it would pass the gate).
-}
gatesRemoved :: PlanDocument -> PlanDocument -> [PhaseGate]
gatesRemoved old new =
  [g | g <- humanGates old, not (L.any (same g) (humanGates new)) || L.any (released g) (governedBy old g)]
 where
  same a b =
    gateDependent a == gateDependent b && gatePrerequisite a == gatePrerequisite b
  newKeys = fmap unitKey (planUnits new)
  held = gateHolds new
  released g u =
    u `L.elem` newKeys && gatePrerequisite g `L.notElem` fromMaybe [] (L.lookup u held)

{- | Update 5 (owner decision DG08-U4-1): what one signoff authorizes. Entry
into the gated phase on the gate's prerequisite exactly as the approved plan
states it: the prerequisite unit's content digest ('unitDigestText': its
fields, the edges into it and the sources it cites). A signoff recorded for one
digest does not satisfy another: a revision that changes the prerequisite
needs a new signoff, and the old one stays as history. No change is treated as
administrative; equality of the digest is the only equivalence.
-}
data GateRequirement
  = GateRequirement
  { requirementPrerequisite :: UnitKey
  , requirementPhase :: T.Text
  , requirementDigest :: T.Text
  }
  deriving (Eq, Show)

-- | Every requirement the plan's gates set, once each, by prerequisite then phase.
gateRequirements :: Hasher -> PlanDocument -> [GateRequirement]
gateRequirements hasher document =
  L.nub
    [ r
    | g <- L.sortOn (\g -> (gatePrerequisite g, gateToPhase g)) (humanGates document)
    , r <- requirementsOf hasher document (gatePrerequisite g) [gateToPhase g]
    ]

-- | The requirements on this prerequisite for entering these phases (none for a unit the plan does not have).
requirementsOf :: Hasher -> PlanDocument -> UnitKey -> [T.Text] -> [GateRequirement]
requirementsOf hasher document prerequisite phases =
  [GateRequirement prerequisite phase d | Just d <- [unitDigestText hasher document prerequisite], phase <- phases]

{- | Each unit some gate governs, with the gate prerequisites whose current
requirement has no recorded signoff (only units with at least one). A
prerequisite listed here holds the unit even when it is Done: its Done, or its
signoff, was of other requirements, or of no gate into this phase at all.
-}
unsignedHolds :: Hasher -> PlanDocument -> [GateRequirement] -> [(UnitKey, [UnitKey])]
unsignedHolds hasher document signed =
  [ (u, missing)
  | (u, prerequisites) <- gateHolds document
  , Just phase <- [unitPhase <$> L.find ((== u) . unitKey) (planUnits document)]
  , let
      missing = [p | p <- prerequisites, not (L.any (`L.elem` signed) (requirementsOf hasher document p [phase]))]
  , not (L.null missing)
  ]
