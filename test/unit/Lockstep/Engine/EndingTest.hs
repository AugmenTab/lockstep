{-# LANGUAGE OverloadedStrings #-}

-- | How the Supervisor judges a provider invocation's ending (R2-B6): only a clean, successful exit yields an answer.
module Lockstep.Engine.EndingTest
  ( tests
  ) where

import Data.Aeson qualified as Aeson
import Data.Foldable (for_)
import Data.Maybe (isNothing)
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase)

import Lockstep.Effects.Provider (Ending (..), Stream (..), endingConfirmed)
import Lockstep.Engine.Machinery (RoleEnding (..), endingOf)
import Lockstep.Kernel.Engineering (Reported (..), Usage (..), reportedComplete, reportedUsage)

tests :: TestTree
tests =
  testGroup
    "Provider endings"
    [ testCase "an answer counts only from an exit 0 with a successful result; every other ending is not an answer" endings
    , testCase "a receipt that is no proof of the end confirms nothing; only a final result reports the whole usage" proofs
    ]

-- | A stream that carries a successful, answer-shaped result.
answered :: Stream
answered =
  Stream
    { streamUsage = ReportedNone
    , streamAnswer = Just (Aeson.object [])
    , streamResult = Just "success"
    , streamResultText = ""
    , streamActivity = []
    , streamCostMicros = Nothing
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

proofs :: IO ()
proofs = do
  assertBool "an unreadable or unsettled receipt confirms nothing" (not (endingConfirmed EndedUnknown))
  for_ [EndedExited 0, EndedExited 1, EndedCancelled, EndedTimedOut, EndedLost, EndedRefused "no"] $ \ending ->
    assertBool "a settled receipt confirms the end" (endingConfirmed ending)
  let
    some = Usage 10 2 0 0
  assertBool "a final result reports the whole usage" (reportedComplete (ReportedFinal some))
  assertBool "a part reported before another end is not the whole" (not (reportedComplete (ReportedPartial some)))
  assertBool "nothing reported is not the whole" (not (reportedComplete ReportedNone))
  assertBool "the part reported is known to be used" (reportedUsage (ReportedPartial some) == Just some)
  assertBool "nothing is known of none" (isNothing (reportedUsage ReportedNone))
