{-# LANGUAGE OverloadedStrings #-}

-- | The Supervisor's rules for one run: what comes after each step, and which Contracts may bind.
module Lockstep.Kernel.EngineeringTest
  ( tests
  ) where

import Data.Maybe (isJust)
import Data.Text qualified as T
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

import Lockstep.Kernel.Engineering
  ( ContractCheck (..)
  , ContractTest (..)
  , Counters (..)
  , ImplementerOutcome (..)
  , Next (..)
  , Policy (..)
  , ReviewVerdict (..)
  , Role (..)
  , Stage (..)
  , Usage (..)
  , addUsage
  , afterCandidateRefused
  , afterChecks
  , afterImplementer
  , afterReview
  , afterUnreadable
  , contractRefusal
  , defaultPolicy
  , initialCounters
  , noUsage
  , policyValid
  , stageActive
  , supersessionRefusal
  , usageTotal
  )

tests :: TestTree
tests =
  testGroup
    "R2 Supervisor rules"
    [ testCase "a candidate is verified, checks that pass go to review, an approving review is accepted" happyPath
    , testCase "failures are retried with their reason while attempts remain, then a person is asked" retries
    , testCase "a Contract defect is revised while revisions remain; the other outcomes ask a person" implementerOutcomes
    , testCase "an unreadable answer asks the same role again, then a person" unreadable
    , testCase "a Contract needs a check; names plain and distinct; commands present; protected paths valid" contracts
    , testCase "a revision keeps every check and protected test of the one it replaces" supersession
    , testCase "the policy's bounds, the stages that hold the repository, and token totals" policyAndUsage
    ]

policy :: Policy
policy =
  defaultPolicy {policyAttempts = 2, policySupersessions = 1, policyUnreadable = 1}

used :: Int -> Counters
used attempts =
  initialCounters {countAttempts = attempts}

isRetry :: Next -> Bool
isRetry next =
  case next of
    Retry _ -> True
    _ -> False

isAsk :: Next -> Bool
isAsk next =
  case next of
    Ask _ -> True
    _ -> False

happyPath :: IO ()
happyPath = do
  fst (afterImplementer policy (used 1) MadeCandidate "") @?= Verify
  fst (afterChecks policy (used 1) Nothing) @?= Review
  fst (afterReview policy (used 1) ReviewAccept "") @?= Accept

retries :: IO ()
retries = do
  let
    (failed, _) = afterChecks policy (used 1) (Just "unit: exit 1")
  assertBool "a failed check is retried" (isRetry failed)
  assertBool "with the failure" (case failed of Retry why -> "unit: exit 1" `T.isInfixOf` why; _ -> False)
  assertBool "a refused candidate is retried" (isRetry (fst (afterCandidateRefused policy (used 1) "protected-test-changed")))
  assertBool "a review asking for changes is retried" (isRetry (fst (afterReview policy (used 1) ReviewChanges "add a test")))
  assertBool "a reported problem is retried" (isRetry (fst (afterImplementer policy (used 1) ImplementationProblem "flaky")))
  -- The last attempt is used: a person is asked, with the last result.
  let
    (exhausted, _) = afterChecks policy (used 2) (Just "unit: exit 1")
  assertBool "no attempt left asks a person" (isAsk exhausted)
  assertBool "and says why" (case exhausted of Ask why -> "every attempt" `T.isInfixOf` why && "unit: exit 1" `T.isInfixOf` why; _ -> False)
  assertBool "a review after the last attempt asks a person" (isAsk (fst (afterReview policy (used 2) ReviewChanges "")))

implementerOutcomes :: IO ()
implementerOutcomes = do
  afterImplementer policy initialCounters ContractDefect "the check names a missing file"
    @?= (Revise "the check names a missing file", initialCounters {countSupersessions = 1})
  assertBool "no revision left asks a person" (isAsk (fst (afterImplementer policy initialCounters {countSupersessions = 1} ContractDefect "again")))
  assertBool "a missing prerequisite asks a person" (isAsk (fst (afterImplementer policy initialCounters MissingPrerequisite "needs the API key")))
  assertBool "a scope issue asks a person" (isAsk (fst (afterImplementer policy initialCounters ScopeIssue "touches billing")))
  afterImplementer policy initialCounters DecisionNeeded "SQLite or files?" @?= (Ask "SQLite or files?", initialCounters)

unreadable :: IO ()
unreadable = do
  afterUnreadable policy initialCounters Planner @?= (Just Planner, initialCounters {countUnreadable = 1})
  afterUnreadable policy initialCounters {countUnreadable = 1} Reviewer @?= (Nothing, initialCounters {countUnreadable = 1})

check :: T.Text -> T.Text -> ContractCheck
check =
  ContractCheck

contracts :: IO ()
contracts = do
  contractRefusal [check "unit" "python3 -m unittest"] [ContractTest "tests/test_cli.py" "import unittest\n"] @?= Nothing
  assertBool "no check" (isJust (contractRefusal [] []))
  assertBool "a name with a slash" (isJust (contractRefusal [check "unit/all" "true"] []))
  assertBool "an empty name" (isJust (contractRefusal [check "" "true"] []))
  assertBool "two checks of one name" (isJust (contractRefusal [check "unit" "true", check "unit" "false"] []))
  assertBool "a blank command" (isJust (contractRefusal [check "unit" "  "] []))
  assertBool "a command over 4000 characters" (isJust (contractRefusal [check "unit" (T.replicate 4001 "x")] []))
  assertBool "a test outside the repository" (isJust (contractRefusal [check "unit" "true"] [ContractTest "../escape.py" ""]))
  assertBool "a test inside .git" (isJust (contractRefusal [check "unit" "true"] [ContractTest ".git/hooks/pre-commit" ""]))
  assertBool "one test path twice" (isJust (contractRefusal [check "unit" "true"] [ContractTest "t.py" "", ContractTest "t.py" ""]))

supersession :: IO ()
supersession = do
  let
    old = ([check "unit" "python3 -m unittest", check "lint" "true"], [ContractTest "tests/a.py" "a"])
  supersessionRefusal old ([check "unit" "python3 -m unittest -v", check "lint" "true", check "more" "true"], [ContractTest "tests/a.py" "a2"]) @?= Nothing
  assertBool
    "a dropped check is named"
    (maybe False ("lint" `T.isInfixOf`) (supersessionRefusal old ([check "unit" "true"], [ContractTest "tests/a.py" "a"])))
  assertBool
    "a dropped protected test is named"
    (maybe False ("tests/a.py" `T.isInfixOf`) (supersessionRefusal old (fst old, [])))

policyAndUsage :: IO ()
policyAndUsage = do
  policyValid defaultPolicy @?= True
  policyValid defaultPolicy {policyAttempts = 0} @?= False
  policyValid defaultPolicy {policyTokens = 3000001} @?= False
  fmap stageActive [Planning, Implementing, Verifying, Reviewing, Accepting] @?= [True, True, True, True, True]
  fmap stageActive [Accepted, Attention, Stopped, Failed] @?= [False, False, False, False]
  usageTotal (addUsage (Usage 1 2 3 4) (Usage 10 20 30 40)) @?= 110
  usageTotal noUsage @?= 0
