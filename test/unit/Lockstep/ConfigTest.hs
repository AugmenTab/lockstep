{-# LANGUAGE OverloadedStrings #-}

-- | The service's configuration: the VMs' measured allocation, configurable within bounds (R2-B7).
module Lockstep.ConfigTest
  ( tests
  ) where

import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (for_)
import Data.Maybe (isNothing)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

import Lockstep.Config (ServerConfig (..), SystemConfig (..), decodeSystemConfig)
import Lockstep.Effects.Vm (VmAllocation (..), defaultAllocation)

tests :: TestTree
tests =
  testGroup
    "Configuration"
    [ testCase "without server.vm the measured default is used; with it, the given allocation within its bounds" allocation
    ]

-- | A configuration whose server section ends with the text given.
configWith :: T.Text -> LBS.ByteString
configWith serverExtra =
  LBS.fromStrict . TE.encodeUtf8 $
    "{\"database\":{\"host\":\"db\",\"port\":5432,\"name\":\"lockstep\",\"username\":\"lockstep\",\"password\":\"pw\"},"
      <> "\"server\":{\"listen_port\":8080,\"public_port\":4380,\"state_directory\":\"/state\""
      <> serverExtra
      <> "}}"

allocationOf :: LBS.ByteString -> Maybe VmAllocation
allocationOf =
  either (const Nothing) (Just . vmAllocation . serverConfig) . decodeSystemConfig

allocation :: IO ()
allocation = do
  allocationOf (configWith "") @?= Just defaultAllocation
  allocationOf (configWith ",\"vm\":{\"cpus\":4,\"memory_mib\":4096,\"disk_gib\":32}") @?= Just (VmAllocation 4 4096 32)
  for_
    [ ",\"vm\":{\"cpus\":0,\"memory_mib\":4096,\"disk_gib\":32}"
    , ",\"vm\":{\"cpus\":9,\"memory_mib\":4096,\"disk_gib\":32}"
    , ",\"vm\":{\"cpus\":2,\"memory_mib\":512,\"disk_gib\":32}"
    , ",\"vm\":{\"cpus\":2,\"memory_mib\":2048,\"disk_gib\":1024}"
    , ",\"vm\":{\"cpus\":2,\"memory_mib\":2048,\"disk_gib\":16,\"gpu\":true}"
    , ",\"vm\":{\"cpus\":2,\"memory_mib\":2048}"
    ]
    $ \extra -> assertBool ("refused: " <> T.unpack extra) (isNothing (allocationOf (configWith extra)))
