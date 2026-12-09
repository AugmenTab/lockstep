{-# LANGUAGE OverloadedStrings #-}

-- | The Supervisor's rules for one run: what comes after each step, and which Contracts may bind.
module Lockstep.Kernel.EngineeringTest
  ( tests
  ) where

import Data.Foldable (for_)
import Data.Text qualified as T
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

import Lockstep.Kernel.Engineering
  ( AcceptanceCase (..)
  , ContractCheck (..)
  , ContractTest (..)
  , Counters (..)
  , ImplementerOutcome (..)
  , Next (..)
  , ObligationId (..)
  , Obligations (..)
  , Polarity (..)
  , Policy (..)
  , Requirement (..)
  , ReviewVerdict (..)
  , Revision (..)
  , Role (..)
  , Stage (..)
  , Supersession (..)
  , Usage (..)
  , addUsage
  , afterCandidateRefused
  , afterChecks
  , afterImplementer
  , afterReview
  , afterUnreadable
  , behaviorChecks
  , contractRefusal
  , defaultPolicy
  , inScope
  , initialCounters
  , noUsage
  , policyValid
  , projectChecks
  , revisionOf
  , stageActive
  , trivialCommand
  , unitObligations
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
    , testCase "a Contract fulfils every criterion with requirements, positive and negative cases, tests and checks that can fail, within a plain scope" contracts
    , testCase "criteria, the project's own checks, the scope, trivial commands and the behavior checks" obligationsAndScope
    , testCase "a revision is additive, a justified refinement, or a change of what was agreed that only a person may approve" supersession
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

oid :: T.Text -> ObligationId
oid =
  ObligationId

check :: T.Text -> T.Text -> ContractCheck
check name command =
  ContractCheck name command []

-- | A Contract that binds for a unit with criteria W1 and W2: one behavior change, its two cases, a test and a check showing both.
valid :: Obligations
valid =
  Obligations
    { obligationRequirements = [Requirement (oid "R1") "list prints the tasks" True [oid "W1", oid "W2"]]
    , obligationCases =
        [ AcceptanceCase (oid "A1") (oid "R1") Positive "two tasks are printed in order"
        , AcceptanceCase (oid "A2") (oid "R1") Negative "an unknown flag is refused"
        ]
    , obligationChecks = [ContractCheck "unit" "python3 -m unittest" [oid "A1", oid "A2"]]
    , obligationTests = [ContractTest "tests/test_cli.py" "import unittest\n" [oid "A1", oid "A2"]]
    , obligationScope = ["todo.py", "docs/"]
    , obligationArtifact = Nothing
    }

criteria :: [ObligationId]
criteria =
  [oid "W1", oid "W2"]

refusedWith :: T.Text -> Obligations -> Bool
refusedWith text obligations =
  maybe False (text `T.isInfixOf`) (contractRefusal criteria obligations)

contracts :: IO ()
contracts = do
  contractRefusal criteria valid @?= Nothing
  -- What the work must do: every criterion fulfilled, each requirement shown.
  assertBool "no requirement" (refusedWith "no requirement" valid {obligationRequirements = []})
  assertBool "a criterion no requirement fulfils" (refusedWith "W2" valid {obligationRequirements = [Requirement (oid "R1") "x" True [oid "W1"]]})
  assertBool "a criterion that does not exist" (refusedWith "does not exist" valid {obligationRequirements = [Requirement (oid "R1") "x" True [oid "W1", oid "W2", oid "W9"]]})
  assertBool "an id that is not plain" (refusedWith "id must be" valid {obligationCases = [AcceptanceCase (oid "A 1") (oid "R1") Positive "x", AcceptanceCase (oid "A2") (oid "R1") Negative "y"]})
  assertBool "two obligations of one id" (refusedWith "same id" valid {obligationCases = [AcceptanceCase (oid "R1") (oid "R1") Positive "x", AcceptanceCase (oid "A2") (oid "R1") Negative "y"]})
  assertBool "a behavior change without a negative case" (refusedWith "positive and a negative" valid {obligationCases = [AcceptanceCase (oid "A1") (oid "R1") Positive "x"]})
  assertBool "a behavior change without a protected test" (refusedWith "protected test written now" valid {obligationTests = []})
  assertBool "a case no check shows" (refusedWith "no check shows: A2" valid {obligationChecks = [ContractCheck "unit" "python3 -m unittest" [oid "A1"]]})
  assertBool "a check covering a case that does not exist" (refusedWith "does not exist" valid {obligationChecks = [ContractCheck "unit" "python3 -m unittest" [oid "A1", oid "A2", oid "A9"]]})
  -- A non-behavior requirement needs one case and no test.
  contractRefusal
    criteria
    valid
      { obligationRequirements = [Requirement (oid "R1") "the README explains list" False [oid "W1", oid "W2"]]
      , obligationCases = [AcceptanceCase (oid "A1") (oid "R1") Positive "the README has a list section"]
      , obligationChecks = [ContractCheck "docs" "grep -q '## list' README.md" [oid "A1"]]
      , obligationTests = []
      }
    @?= Nothing
  -- Checks: present, plainly and distinctly named, never the project's own names, able to fail.
  assertBool "no check" (refusedWith "no verification command" valid {obligationChecks = []})
  assertBool "a name with a slash" (refusedWith "check name" valid {obligationChecks = [ContractCheck "unit/all" "python3 -m unittest" [oid "A1", oid "A2"]]})
  assertBool "two checks of one name" (refusedWith "same name" valid {obligationChecks = obligationChecks valid <> [check "unit" "make test"]})
  assertBool "the project's own check name" (refusedWith "project's own checks" valid {obligationChecks = obligationChecks valid <> [check "project test" "make test"]})
  assertBool "a command over 4000 characters" (refusedWith "longer than 4000" valid {obligationChecks = obligationChecks valid <> [check "long" (T.replicate 4001 "x")]})
  for_ ["true", "  ", ":", "exit 0", "make test || true", "make test; exit 0", "pytest ||true"] $ \command ->
    assertBool ("a check that cannot fail: " <> T.unpack command) (refusedWith "every check must be able to fail" valid {obligationChecks = obligationChecks valid <> [check "weak" command]})
  -- Paths: protected tests and the scope are plain relative paths.
  assertBool "a test outside the repository" (refusedWith "plain relative path" valid {obligationTests = [ContractTest "../escape.py" "" [oid "A1"]]})
  assertBool "a test inside .git" (refusedWith "plain relative path" valid {obligationTests = [ContractTest ".git/hooks/pre-commit" "" [oid "A1"]]})
  assertBool "one test path twice" (refusedWith "same path" valid {obligationTests = obligationTests valid <> obligationTests valid})
  assertBool "no scope" (refusedWith "no scope" valid {obligationScope = []})
  assertBool "a scope outside the repository" (refusedWith "scope entry" valid {obligationScope = ["../etc/"]})
  assertBool "an artifact outside the repository" (refusedWith "artifact" valid {obligationArtifact = Just "/etc/passwd"})

obligationsAndScope :: IO ()
obligationsAndScope = do
  unitObligations "List tasks" "- prints tasks\n\n2. refuses unknown flags\n" @?= [(oid "W1", "prints tasks"), (oid "W2", "refuses unknown flags")]
  unitObligations "List tasks" "  " @?= [(oid "W1", "Do what the Work Unit asks: List tasks")]
  fmap checkName (projectChecks "make" " ") @?= ["project build"]
  fmap checkName (projectChecks "make" "make test") @?= ["project build", "project test"]
  inScope ["todo.py", "docs/"] "todo.py" @?= True
  inScope ["todo.py", "docs/"] "docs/a/b.md" @?= True
  inScope ["todo.py", "docs/"] "todo.pyc" @?= False
  inScope ["todo.py", "docs/"] "docsx/a.md" @?= False
  trivialCommand "python3 -m unittest" @?= False
  trivialCommand "true;" @?= True
  fmap checkName (behaviorChecks valid {obligationChecks = obligationChecks valid <> [check "lint" "ruff check ."]}) @?= ["unit"]

supersession :: IO ()
supersession = do
  let
    added = valid {obligationChecks = obligationChecks valid <> [check "lint" "ruff check ."]}
  revisionOf valid added [] @?= Right Additive
  -- A refinement binds when justified, and is named for the Reviewer's scrutiny.
  let
    refined = valid {obligationChecks = [ContractCheck "unit" "python3 -m unittest -v" [oid "A1", oid "A2"]]}
  assertBool "an unjustified change is refused" (either ("without a recorded justification: unit" `T.isInfixOf`) (const False) (revisionOf valid refined []))
  revisionOf valid refined [Supersession "unit" "verbose output"] @?= Right (Refined ["unit: its command changes"])
  assertBool "a blank justification is refused" (either ("no justification" `T.isInfixOf`) (const False) (revisionOf valid refined [Supersession "unit" " "]))
  assertBool "justifying what does not change is refused" (either ("does not make: A1" `T.isInfixOf`) (const False) (revisionOf valid refined [Supersession "unit" "v", Supersession "A1" "x"]))
  -- Changing what was agreed needs a person.
  let
    needsPerson new names = assertBool (T.unpack (T.unwords names)) (isNeedsPerson (revisionOf valid new [Supersession n "because" | n <- names]))
  needsPerson valid {obligationRequirements = [Requirement (oid "R1") "list prints the tasks" False [oid "W1", oid "W2"]]} ["R1"]
  needsPerson valid {obligationCases = [AcceptanceCase (oid "A1") (oid "R1") Positive "two tasks are printed in order"]} ["A2"]
  needsPerson valid {obligationCases = [AcceptanceCase (oid "A1") (oid "R1") Positive "two tasks are printed in order", AcceptanceCase (oid "A2") (oid "R1") Positive "an unknown flag is refused"]} ["A2"]
  needsPerson valid {obligationChecks = [ContractCheck "unit" "python3 -m unittest" [oid "A1"]]} ["unit"]
  needsPerson valid {obligationChecks = [check "other" "make test"]} ["unit"]
  needsPerson valid {obligationTests = []} ["tests/test_cli.py"]
  needsPerson valid {obligationScope = ["todo.py", "docs/", "billing/"]} ["scope"]
 where
  isNeedsPerson result =
    case result of
      Right (NeedsPerson _) -> True
      _ -> False

policyAndUsage :: IO ()
policyAndUsage = do
  policyValid defaultPolicy @?= True
  policyValid defaultPolicy {policyAttempts = 0} @?= False
  policyValid defaultPolicy {policyTokens = 3000001} @?= False
  fmap stageActive [Planning, Implementing, Verifying, Reviewing, Accepting] @?= [True, True, True, True, True]
  fmap stageActive [Accepted, Attention, Stopped, Failed] @?= [False, False, False, False]
  usageTotal (addUsage (Usage 1 2 3 4) (Usage 10 20 30 40)) @?= 110
  usageTotal noUsage @?= 0
