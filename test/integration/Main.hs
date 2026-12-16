module Main
  ( main
  ) where

import Flipstone.Prelude
import Test.Tasty (defaultMain, testGroup)

import Lockstep.BrowserSmokeTest qualified as BrowserSmokeTest
import Lockstep.CloneLauncherTest qualified as CloneLauncherTest
import Lockstep.EgressTest qualified as EgressTest
import Lockstep.EngineTest qualified as EngineTest
import Lockstep.FolderTest qualified as FolderTest
import Lockstep.GitInspectionTest qualified as GitInspectionTest
import Lockstep.GitSupervisorTest qualified as GitSupervisorTest
import Lockstep.GuestExecTest qualified as GuestExecTest
import Lockstep.InvokerTest qualified as InvokerTest
import Lockstep.LauncherTest qualified as LauncherTest
import Lockstep.ProcessRunnerTest qualified as ProcessRunnerTest
import Lockstep.QueueOrderTest qualified as QueueOrderTest
import Lockstep.ServiceTest qualified as ServiceTest
import Lockstep.SnapshotBoundsTest qualified as SnapshotBoundsTest

main :: IO ()
main =
  defaultMain $
    testGroup
      "lockstep-integration"
      [ ServiceTest.tests
      , QueueOrderTest.tests
      , EngineTest.tests
      , FolderTest.tests
      , LauncherTest.tests
      , CloneLauncherTest.tests
      , GitInspectionTest.tests
      , BrowserSmokeTest.tests
      , GitSupervisorTest.tests
      , GuestExecTest.tests
      , InvokerTest.tests
      , EgressTest.tests
      , SnapshotBoundsTest.tests
      , ProcessRunnerTest.tests
      ]
