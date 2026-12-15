module Main
  ( main
  ) where

import Flipstone.Prelude
import Test.Tasty (defaultMain, testGroup)

import Lockstep.ConfigTest qualified as ConfigTest
import Lockstep.Data.CloneSourceTest qualified as CloneSourceTest
import Lockstep.Data.SkillTest qualified as SkillTest
import Lockstep.Engine.EndingTest qualified as EndingTest
import Lockstep.Kernel.CandidateTest qualified as CandidateTest
import Lockstep.Kernel.EngineeringTest qualified as EngineeringTest
import Lockstep.Kernel.GitBasisTest qualified as GitBasisTest
import Lockstep.Kernel.InventoryTest qualified as InventoryTest
import Lockstep.Kernel.PlanTest qualified as PlanTest
import Lockstep.Kernel.QueueTest qualified as QueueTest
import Lockstep.Kernel.RemoteTest qualified as RemoteTest
import Lockstep.Kernel.RepositoryTest qualified as RepositoryTest
import Lockstep.Kernel.ReviewTest qualified as ReviewTest
import Lockstep.Kernel.RunnerTest qualified as RunnerTest
import Lockstep.Kernel.ScheduleTest qualified as ScheduleTest
import Lockstep.ProviderPanelTest qualified as ProviderPanelTest
import Lockstep.RoutingTest qualified as RoutingTest
import Lockstep.SetupTest qualified as SetupTest

main :: IO ()
main =
  defaultMain $
    testGroup
      "lockstep-unit"
      [ QueueTest.tests
      , PlanTest.tests
      , ScheduleTest.tests
      , SetupTest.tests
      , RepositoryTest.tests
      , RemoteTest.tests
      , CloneSourceTest.tests
      , GitBasisTest.tests
      , InventoryTest.tests
      , RunnerTest.tests
      , EngineeringTest.tests
      , CandidateTest.tests
      , ConfigTest.tests
      , EndingTest.tests
      , ProviderPanelTest.tests
      , SkillTest.tests
      , ReviewTest.tests
      , RoutingTest.tests
      ]
