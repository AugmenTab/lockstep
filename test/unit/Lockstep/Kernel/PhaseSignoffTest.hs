{-# LANGUAGE OverloadedStrings #-}

{- | Update 5 (DG08-U4-1): a phase signoff is of the gate prerequisite as one
approved revision states it ('gateRequirements': its content digest). The
units of a gated phase stay held ('unsignedHolds') until the requirement as
the plan states it now is signed off: a signoff of a changed prerequisite, or
of no gate, satisfies nothing; one of an unchanged prerequisite still does.
-}
module Lockstep.Kernel.PhaseSignoffTest
  ( tests
  ) where

import Data.Text qualified as T
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (testCase, (@?=))

import Lockstep.Application.Profiles (sha256Hasher)
import Lockstep.Kernel.PhaseGate (GateRequirement (..), gateRequirements, unsignedHolds)
import Lockstep.Kernel.Plan
  ( EdgeKind (..)
  , EffectClass (..)
  , Envelope (..)
  , PlanCriterion (..)
  , PlanDocument (..)
  , PlanEdge (..)
  , PlanMode (..)
  , PlanSource (..)
  , PlanUnit (..)
  , RiskClass (..)
  , UnitKey
  , mkUnitKey
  )
import Lockstep.Kernel.Task (Priority (..))

k :: T.Text -> UnitKey
k text =
  case mkUnitKey text of
    Just u -> u
    Nothing -> k "invalid-key-in-test"

unit :: T.Text -> T.Text -> PlanUnit
unit key phase =
  PlanUnit
    { unitKey = k key
    , unitTitle = "Build " <> key
    , unitPhase = phase
    , unitSubphase = phase <> ".1"
    , unitWorkKind = "feature"
    , unitProfile = "lockstep-engineering"
    , unitPriority = Normal
    , unitEffect = LocalOnly
    , unitRisk = RiskLow
    , unitProvisional = True
    , unitOutputs = [key <> ".py"]
    , unitAcceptance = [PlanCriterion ("It builds " <> key <> ".") ["prd"]]
    , unitNegative = []
    , unitChecks = []
    , unitPrerequisites = []
    , unitResources = []
    }

plan :: [PlanUnit] -> [PlanEdge] -> PlanDocument
plan units edges =
  PlanDocument
    { planTitle = "Gated"
    , planMode = Brownfield
    , planSources = [PlanSource "prd" "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"]
    , planEnvelope = Envelope False 10 Nothing
    , planUnits = units
    , planEdges = edges
    , planUncertainties = []
    }

edge :: T.Text -> T.Text -> EdgeKind -> PlanEdge
edge a b =
  PlanEdge (k a) (k b)

-- | P1: a, d. P2 gated on a: b, c. P3: f, ungated.
gated :: PlanDocument
gated =
  plan [unit "a" "P1", unit "d" "P1", unit "b" "P2", unit "c" "P2", unit "f" "P3"] [edge "b" "a" HumanAcceptance]

-- | a as a later revision restates it (its risk), and the same plan otherwise.
changed :: PlanDocument
changed =
  gated {planTitle = "Gated, a changed", planUnits = [(unit "a" "P1") {unitRisk = RiskNormal}, unit "d" "P1", unit "b" "P2", unit "c" "P2", unit "f" "P3"]}

tests :: TestTree
tests =
  testGroup
    "DG08-U4-1 a phase signoff is of the prerequisite as one revision states it"
    [ testCase "one requirement per gate prerequisite and phase, bound to the prerequisite's digest" $ do
        fmap (\r -> (requirementPrerequisite r, requirementPhase r)) (gateRequirements sha256Hasher gated) @?= [(k "a", "P2")]
        fmap (T.length . requirementDigest) (gateRequirements sha256Hasher gated) @?= [64]
    , testCase "unsigned: every unit of the gated phase is held; no other" $
        unsignedHolds sha256Hasher gated [] @?= [(k "b", [k "a"]), (k "c", [k "a"])]
    , testCase "signed off as the plan states it: nothing is held" $
        unsignedHolds sha256Hasher gated (gateRequirements sha256Hasher gated) @?= []
    , testCase "a revision changing the prerequisite: the earlier signoff satisfies nothing" $ do
        (gateRequirements sha256Hasher changed == gateRequirements sha256Hasher gated) @?= False
        unsignedHolds sha256Hasher changed (gateRequirements sha256Hasher gated) @?= [(k "b", [k "a"]), (k "c", [k "a"])]
        unsignedHolds sha256Hasher changed (gateRequirements sha256Hasher changed) @?= []
    , testCase "a revision leaving the prerequisite as it was (a unit added to the gated phase): the signoff still holds" $ do
        let
          added = gated {planTitle = "Gated, e added", planUnits = planUnits gated <> [unit "e" "P2"]}
        gateRequirements sha256Hasher added @?= gateRequirements sha256Hasher gated
        unsignedHolds sha256Hasher added (gateRequirements sha256Hasher gated) @?= []
    , testCase "a signoff into one phase is not one into another; a new gate on the same prerequisite needs its own" $ do
        let
          twoPhases = gated {planUnits = planUnits gated <> [unit "g" "P4"], planEdges = planEdges gated <> [edge "g" "a" HumanAcceptance]}
          intoP2 = [r | r <- gateRequirements sha256Hasher twoPhases, requirementPhase r == "P2"]
        unsignedHolds sha256Hasher twoPhases intoP2 @?= [(k "g", [k "a"])]
    , testCase "a phase gated on two prerequisites stays held until both are signed off" $ do
        let
          both = gated {planEdges = planEdges gated <> [edge "c" "d" HumanAcceptance]}
          onlyA = [r | r <- gateRequirements sha256Hasher both, requirementPrerequisite r == k "a"]
        unsignedHolds sha256Hasher both onlyA @?= [(k "b", [k "d"]), (k "c", [k "d"])]
    ]
