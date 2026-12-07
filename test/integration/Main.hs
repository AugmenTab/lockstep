module Main
  ( main
  ) where

import Flipstone.Prelude
import Test.Tasty (defaultMain, testGroup)

import Lockstep.BrowserSmokeTest qualified as BrowserSmokeTest
import Lockstep.GitSupervisorTest qualified as GitSupervisorTest
import Lockstep.ProcessRunnerTest qualified as ProcessRunnerTest
import Lockstep.ServiceTest qualified as ServiceTest
import Lockstep.SnapshotBoundsTest qualified as SnapshotBoundsTest

main :: IO ()
main =
  defaultMain $
    testGroup
      "lockstep-integration"
      [ ServiceTest.tests
      , BrowserSmokeTest.tests
      , GitSupervisorTest.tests
      , SnapshotBoundsTest.tests
      , ProcessRunnerTest.tests
      ]
