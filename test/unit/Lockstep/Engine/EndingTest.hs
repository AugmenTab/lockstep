{-# LANGUAGE OverloadedStrings #-}

-- | How the Supervisor judges a provider invocation's ending (R2-B6): only a clean, successful exit yields an answer.
module Lockstep.Engine.EndingTest
  ( tests
  ) where

import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Foldable (for_)
import Data.Maybe (isNothing)
import Data.Text qualified as T
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertEqual, testCase)

import Lockstep.Effects.Provider (Ending (..), Stream (..), endingConfirmed, endingCost, streamFrom)
import Lockstep.Engine.Machinery (RoleEnding (..), endingOf)
import Lockstep.Kernel.Engineering (Reported (..), Usage (..), reportedComplete, reportedUsage)
import Lockstep.Kernel.Provider (AuthKind (..), Provider (..), signInMatches)

tests :: TestTree
tests =
  testGroup
    "Provider endings"
    [ testCase "an answer counts only from an exit 0 with a successful result; every other ending is not an answer" endings
    , testCase "a receipt that is no proof of the end confirms nothing; only a final result reports the whole usage" proofs
    , testCase "R5 review B2: Codex usage is final only when every completed turn reported it validly; malformed reports are never counted" codexUsage
    , testCase "R5 review B2: a malformed Claude Code usage report is no report" claudeUsage
    , testCase "R5 review B2: a refusal before the CLI started cost nothing; one after it started without a cost is unknown" costs
    , testCase "R5 review B1: a sign-in counts only with the method the account is authorized for" methods
    ]

-- | The kind of report and the usage it carries.
reportOf :: Reported -> (T.Text, Maybe Usage)
reportOf reported =
  ( case reported of
      ReportedFinal _ -> "final"
      ReportedPartial _ -> "partial"
      ReportedNone -> "none"
  , reportedUsage reported
  )

-- | Codex's turn.completed event with the given usage object (none when Nothing).
turn :: Maybe Aeson.Value -> Aeson.Object
turn usage =
  KeyMap.fromList (("type", Aeson.String "turn.completed") : [("usage", u) | Just u <- [usage]])

counts :: [(Aeson.Key, Aeson.Value)] -> Maybe Aeson.Value
counts = Just . Aeson.Object . KeyMap.fromList

codexUsage :: IO ()
codexUsage = do
  let
    valid = counts [("input_tokens", Aeson.Number 100), ("output_tokens", Aeson.Number 10), ("cached_input_tokens", Aeson.Number 20)]
    usageOf' = reportOf . streamUsage . streamFrom Codex
    failed = KeyMap.fromList [("type", Aeson.String "turn.failed")]
  assertEqual "no completed turn: nothing known" ("none", Nothing) (usageOf' [])
  assertEqual "every turn valid: final, cached input apart" ("final", Just (Usage 80 10 0 20)) (usageOf' [turn valid])
  assertEqual "two valid turns add up" ("final", Just (Usage 160 20 0 40)) (usageOf' [turn valid, turn valid])
  assertEqual "a completed turn without usage: nothing known, never zero" ("none", Nothing) (usageOf' [turn Nothing])
  for_
    [ counts [("input_tokens", Aeson.Number (-1)), ("output_tokens", Aeson.Number 10)]
    , counts [("input_tokens", Aeson.Number 100), ("output_tokens", Aeson.Number 1.5)]
    , counts [("input_tokens", Aeson.Number 10), ("output_tokens", Aeson.Number 1), ("cached_input_tokens", Aeson.Number 20)]
    , counts [("input_tokens", Aeson.Number 10), ("output_tokens", Aeson.Number 1), ("cached_input_tokens", Aeson.String "3")]
    , counts [("output_tokens", Aeson.Number 10)]
    ]
    $ \bad -> do
      assertEqual "a malformed report alone is no report" ("none", Nothing) (usageOf' [turn bad])
      assertEqual "beside a valid one, the valid one is a lower bound" ("partial", Just (Usage 80 10 0 20)) (usageOf' [turn valid, turn bad])
  assertEqual "a failed turn leaves the whole unknown" ("partial", Just (Usage 80 10 0 20)) (usageOf' [turn valid, failed])

claudeUsage :: IO ()
claudeUsage = do
  let
    result usage = KeyMap.fromList [("type", Aeson.String "result"), ("subtype", Aeson.String "success"), ("usage", usage)]
    usageOf' = reportOf . streamUsage . streamFrom ClaudeCode
    object = Aeson.Object . KeyMap.fromList
  assertEqual
    "a valid result's usage is final"
    ("final", Just (Usage 100 10 5 7))
    (usageOf' [result (object [("input_tokens", Aeson.Number 100), ("output_tokens", Aeson.Number 10), ("cache_creation_input_tokens", Aeson.Number 5), ("cache_read_input_tokens", Aeson.Number 7)])])
  for_
    [ object [("input_tokens", Aeson.Number (-100)), ("output_tokens", Aeson.Number 10)]
    , object [("input_tokens", Aeson.Number 100), ("output_tokens", Aeson.Number 10), ("cache_read_input_tokens", Aeson.Number (-7))]
    , object [("input_tokens", Aeson.Number 100), ("output_tokens", Aeson.Number 10), ("cache_creation_input_tokens", Aeson.String "5")]
    ]
    $ \bad -> assertBool "a malformed report is never final" (fst (usageOf' [result bad]) /= "final")

costs :: IO ()
costs = do
  assertEqual "refused before the CLI started: known to have cost nothing" (Just 0) (endingCost (EndedRefused "sign-in") False Nothing)
  assertEqual "refused after it started, no cost said: unknown" Nothing (endingCost (EndedRefused "late") True Nothing)
  for_ [EndedExited 0, EndedExited 1, EndedCancelled, EndedTimedOut, EndedLost, EndedUnknown] $ \ending -> do
    assertEqual "any other end without a cost is unknown, never zero" Nothing (endingCost ending False Nothing)
    assertEqual "a reported cost is kept" (Just 1234) (endingCost ending True (Just 1234))

methods :: IO ()
methods = do
  assertBool "Claude subscription: a claude.ai sign-in" (signInMatches ClaudeCode Subscription "claude.ai")
  assertBool "Claude subscription: an API key is another method" (not (signInMatches ClaudeCode Subscription "api_key"))
  assertBool "Claude metered: a Console key" (signInMatches ClaudeCode Metered "api_key")
  for_ ["claude.ai", "", "none"] $ \m ->
    assertBool "Claude metered: never a subscription or no sign-in" (not (signInMatches ClaudeCode Metered m))
  assertBool "Codex subscription: ChatGPT" (signInMatches Codex Subscription "chatgpt")
  assertBool "Codex subscription: an API key is another method" (not (signInMatches Codex Subscription "api_key"))
  for_ ["chatgpt", "api_key"] $ \m ->
    assertBool "Codex metered is outside the boundary" (not (signInMatches Codex Metered m))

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
