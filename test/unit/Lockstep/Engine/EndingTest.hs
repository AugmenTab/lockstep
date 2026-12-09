{-# LANGUAGE OverloadedStrings #-}

-- | How the Supervisor judges a provider invocation's ending (R2-B6): only a clean, successful exit yields an answer.
module Lockstep.Engine.EndingTest
  ( tests
  ) where

import Data.Aeson qualified as Aeson
import Data.Foldable (for_)
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase)

import Lockstep.Effects.Provider (Ending (..), Stream (..))
import Lockstep.Engine.Machinery (RoleEnding (..), endingOf)

tests :: TestTree
tests =
  testGroup
    "Provider endings"
    [ testCase "an answer counts only from an exit 0 with a successful result; every other ending is not an answer" endings
    ]

-- | A stream that carries a successful, answer-shaped result.
answered :: Stream
answered =
  Stream
    { streamUsage = Nothing
    , streamAnswer = Just (Aeson.object [])
    , streamResult = Just "success"
    , streamResultText = ""
    , streamActivity = []
    }

isAnswer :: RoleEnding -> Bool
isAnswer ending =
  case ending of
    RoleAnswered _ -> True
    _ -> False

endings :: IO ()
endings = do
  assertBool "exit 0 with a successful result is an answer" (isAnswer (endingOf (EndedExited 0) answered))
  for_ [EndedExited 1, EndedExited 137, EndedCancelled, EndedTimedOut, EndedLost, EndedUnknown, EndedRefused "no"] $ \ending ->
    assertBool "an answer-shaped result of any other ending is not used" (not (isAnswer (endingOf ending answered)))
  assertBool "a non-success result is not an answer" (not (isAnswer (endingOf (EndedExited 0) answered {streamResult = Just "error_max_turns"})))
  assertBool "no result is not an answer" (not (isAnswer (endingOf (EndedExited 0) answered {streamResult = Nothing})))
