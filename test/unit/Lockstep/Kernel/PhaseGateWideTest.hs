{-# LANGUAGE OverloadedStrings #-}

{- | Update 4 (A-U3-1): a human gate governs every unit of its gated phase.
'gateHolds' lists each held unit with the prerequisites that release it;
'gatesRemoved' reports a gate a revision would let a governed unit pass;
'gateCycle' finds gates that could never open.
-}
module Lockstep.Kernel.PhaseGateWideTest
  ( tests
  ) where

import Data.Text qualified as T
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (testCase, (@?=))

import Lockstep.Kernel.PhaseGate (PhaseGate (..), gateCycle, gateHolds, gatesRemoved, governedBy)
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

-- | P1: a, d. P2 gated on a: b by the edge, c with no edge, e by a technical edge on d. P3: f, ungated.
gated :: PlanDocument
gated =
  plan
    [unit "a" "P1", unit "d" "P1", unit "b" "P2", unit "c" "P2", unit "e" "P2", unit "f" "P3"]
    [edge "b" "a" HumanAcceptance, edge "e" "d" Technical]

gate :: PhaseGate
gate =
  PhaseGate {gateDependent = k "b", gatePrerequisite = k "a", gateFromPhase = "P1", gateToPhase = "P2"}

tests :: TestTree
tests =
  testGroup
    "DG-08 a human gate governs its whole phase (A-U3-1)"
    [ testCase "every unit of the gated phase is governed and held, whatever edges reach it; no other unit is" $ do
        governedBy gated gate @?= [k "b", k "c", k "e"]
        gateHolds gated @?= [(k "b", [k "a"]), (k "c", [k "a"]), (k "e", [k "a"])]
    , testCase "a phase gated twice is held by both prerequisites" $
        gateHolds (plan [unit "a" "P1", unit "d" "P1", unit "b" "P2", unit "c" "P2"] [edge "b" "a" HumanAcceptance, edge "c" "d" HumanAcceptance])
          @?= [(k "b", [k "a", k "d"]), (k "c", [k "a", k "d"])]
    , testCase "a revision moving a governed unit out of the gated phase removes the gate; adding one to it does not" $ do
        gatesRemoved gated gated {planUnits = [unit "a" "P1", unit "d" "P1", unit "b" "P2", unit "c" "P1", unit "e" "P2", unit "f" "P3"]} @?= [gate]
        gatesRemoved gated gated {planUnits = [unit "a" "P1", unit "d" "P1", unit "b" "P2", unit "c" "P3", unit "e" "P2", unit "f" "P3"]} @?= [gate]
        gatesRemoved gated gated {planUnits = planUnits gated <> [unit "g" "P2"]} @?= []
        gatesRemoved gated gated {planUnits = [unit "a" "P1", unit "d" "P1", unit "b" "P2", unit "e" "P2", unit "f" "P3"]} @?= []
    , testCase "gates that could never open are a cycle; ordinary gates and edges are not" $ do
        gateCycle gated @?= False
        gateCycle (plan [unit "a" "P1", unit "c" "P1", unit "b" "P2", unit "d" "P2"] [edge "b" "a" HumanAcceptance, edge "c" "d" HumanAcceptance]) @?= True
        gateCycle (plan [unit "a" "P1", unit "b" "P2", unit "c" "P2"] [edge "b" "a" HumanAcceptance, edge "a" "c" Technical]) @?= True
        gateCycle (plan [unit "a" "P1", unit "b" "P2", unit "c" "P3"] [edge "b" "a" HumanAcceptance, edge "c" "b" HumanAcceptance]) @?= False
    ]
