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
import Text.Show (show)

import Lockstep.Kernel.Engineering
  ( AcceptanceCase (..)
  , ContractCheck (..)
  , ContractTest (..)
  , Counters (..)
  , Effort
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
  , Ruling (..)
  , Scrutiny (..)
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
  , checkFailure
  , commandPrograms
  , contractRefusal
  , declaredOutputs
  , defaultPolicy
  , effortText
  , failsAsStated
  , inScope
  , initialCounters
  , modelText
  , noUsage
  , parseModel
  , policyValid
  , projectChecks
  , revisionOf
  , runCharge
  , scrutinyOf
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
    , testCase "report the causal error separately from build chatter" $ do
        let
          diagnostic = "Unexpected response 403 for http://mirror.invalid/package/data-fix-0.3.4.tar.gz"
        checkFailure (T.replicate 5000 "Building...\n" <> diagnostic) @?= (True, "Dependency acquisition — " <> diagnostic)
        for_ ["curl: (56) Received HTTP code 502 from proxy after CONNECT", "No space left on device", "TLS handshake timeout", "fatal: unable to access 'https://git.invalid/repo': Connection refused", "E: Failed to fetch https://packages.invalid/pkg", "Failed to download data-fix-0.3.4"] $ \line ->
          fst (checkFailure line) @?= True
        for_ ["No matching distribution found for bad-pin", "Assertion failed", "foo.hs: error: unknown variable", "res_query: timeout\nTest failed"] $ \line ->
          fst (checkFailure line) @?= False
    , testCase "Make propagates only the adjacent matching curl failure" $ do
        let
          failure = "curl: (7) Failed to connect to 127.0.0.1 port 33027 after 0 ms: Could not connect to server"
          summary = "make: *** [/tmp/GmuKuiny:2: deps] Error 7"
          wrapped = failure <> "\n" <> summary
        checkFailure wrapped @?= (True, "Network or registry — " <> failure)
        for_ [failure <> "\nmake: *** [Makefile:2: deps] Error 1", failure <> "\nretry succeeded\n" <> summary, failure <> "\nretry succeeded\nTest failed\n" <> summary, "Expected: connection refused\n" <> wrapped, "curl: (3) bad URL\nmake: *** [Makefile:2: deps] Error 3"] $ \line ->
          fst (checkFailure line) @?= False
    , testCase "incidental network text cannot excuse a failed assertion or build" $ do
        let
          diff = "Expected: connection refused"
        checkFailure ("Failed to download data\n" <> diff <> "\nActual: timeout") @?= (False, "Acceptance check — " <> diff)
        for_ ["log: connection refused", "previously failed to download a file", "curl: (7) connection refused\nretry succeeded", "foo.hs: error: connection refused", "Expected: failed to download", "Assertion failed: TLS handshake timeout"] $ \line ->
          fst (checkFailure line) @?= False
    , testCase "failures are retried with their reason while attempts remain, then a person is asked" retries
    , testCase "a Contract defect is revised while revisions remain; the other outcomes ask a person" implementerOutcomes
    , testCase "an unreadable answer asks the same role again, then a person" unreadable
    , testCase "a Contract fulfils every criterion with requirements, positive and negative cases, tests and checks that can fail, within a plain scope" contracts
    , testCase "criteria, the project's own checks, the scope, trivial commands and the behavior checks" obligationsAndScope
    , testCase "a revision is additive, a justified refinement, or a change of what was agreed that only a person may approve" supersession
    , testCase "refinements bind only when the Reviewer upheld each one with a reason" scrutiny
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
  ContractCheck name command [] Nothing []

-- | The behavior check of 'valid', showing the cases, with the failure it states before the work.
unitCheck :: T.Text -> [ObligationId] -> ContractCheck
unitCheck command covers =
  ContractCheck "unit" command covers (Just "FAIL: test_list_prints_in_order") []

-- | A Contract that binds for a unit with criteria W1 and W2: one behavior change, its two cases, a test and a check showing both.
valid :: Obligations
valid =
  Obligations
    { obligationRequirements = [Requirement (oid "R1") "list prints the tasks" True [oid "W1", oid "W2"]]
    , obligationCases =
        [ AcceptanceCase (oid "A1") (oid "R1") Positive "two tasks are printed in order"
        , AcceptanceCase (oid "A2") (oid "R1") Negative "an unknown flag is refused"
        ]
    , obligationChecks = [unitCheck "python3 -m unittest" [oid "A1", oid "A2"]]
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
  assertBool "a case no check shows" (refusedWith "no check shows: A2" valid {obligationChecks = [unitCheck "python3 -m unittest" [oid "A1"]]})
  assertBool "a check covering a case that does not exist" (refusedWith "does not exist" valid {obligationChecks = [unitCheck "python3 -m unittest" [oid "A1", oid "A2", oid "A9"]]})
  -- A behavior check states the failure that shows the behavior is missing, in words of its own.
  for_ [Nothing, Just "", Just "FAIL", Just "error", Just "  Failed ", Just "Traceback", Just "No such file or directory", Just (T.replicate 201 "x")] $ \stated ->
    assertBool
      ("a behavior check stating " <> show stated)
      (refusedWith "must say how it fails while the behavior is missing: unit" valid {obligationChecks = [(unitCheck "python3 -m unittest" [oid "A1", oid "A2"]) {checkFailsWith = stated}]})
  assertBool "a check that shows no behavior change need not state one" (not (refusedWith "must say how it fails" valid {obligationChecks = obligationChecks valid <> [check "lint" "ruff check ."]}))
  failsAsStated (unitCheck "x" []) "Ran 2 tests\nFAIL: test_list_prints_in_order (tests.test_cli)\n" @?= True
  failsAsStated (unitCheck "x" []) "ImportError: cannot import name 'list_tasks'\n" @?= False
  failsAsStated (check "lint" "ruff check .") "anything" @?= False
  -- A non-behavior requirement needs one case and no test.
  contractRefusal
    criteria
    valid
      { obligationRequirements = [Requirement (oid "R1") "the README explains list" False [oid "W1", oid "W2"]]
      , obligationCases = [AcceptanceCase (oid "A1") (oid "R1") Positive "the README has a list section"]
      , obligationChecks = [ContractCheck "docs" "grep -q '## list' README.md" [oid "A1"] Nothing []]
      , obligationTests = []
      }
    @?= Nothing
  -- Checks: present, plainly and distinctly named, never the project's own names, able to fail.
  assertBool "no check" (refusedWith "no verification command" valid {obligationChecks = []})
  assertBool "a name with a slash" (refusedWith "check name" valid {obligationChecks = [(unitCheck "python3 -m unittest" [oid "A1", oid "A2"]) {checkName = "unit/all"}]})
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
  -- What a check builds for later checks: plain relative paths, kept between checks with the artifact.
  for_ ["../out", "/tmp/x", ".git/", ""] $ \output ->
    assertBool ("a check output " <> show output) (refusedWith "check's output" valid {obligationChecks = [(unitCheck "python3 -m unittest" [oid "A1", oid "A2"]) {checkOutputs = [output]}]})
  let
    building = valid {obligationChecks = [(check "build" "make") {checkOutputs = ["build/", "app.bin"]}, unitCheck "python3 -m unittest" [oid "A1", oid "A2"]], obligationArtifact = Just "app.bin"}
  contractRefusal criteria building @?= Nothing
  declaredOutputs building @?= ["build/", "app.bin"]
  declaredOutputs valid @?= []
  -- PR7 review N3b: a behavior check runs containers only through a protected runner (the check
  -- is exactly bash PATH of a protected file), which names the protected tests and their image;
  -- protected container definitions pin their images. The text rules are a lint.
  let
    digest = T.replicate 64 "a"
    testImage body = ContractTest "tests/Dockerfile.test" body []
    pinnedImage = testImage ("FROM docker.io/library/python@sha256:" <> digest <> " AS base\nRUN pip install pytest==8.3.3\nFROM base\nCOPY --from=base /a /b\n")
    runner body = ContractTest "tests/run.sh" body []
    boundRunner = runner "set -e\ndocker build -t tests -f tests/Dockerfile.test .\ndocker run --rm -v \"$PWD:/w\" -w /w tests python3 -m pytest tests/test_cli.py\n"
    containers command extra = valid {obligationChecks = [unitCheck command [oid "A1", oid "A2"]], obligationTests = obligationTests valid <> extra}
    direct = "A behavior check runs containers itself: unit"
    unbound = "must name the protected tests it runs and the image they run in: tests/run.sh"
  contractRefusal criteria (containers "bash tests/run.sh" [pinnedImage, boundRunner]) @?= Nothing
  contractRefusal criteria (containers "./tests/run.sh" [pinnedImage, boundRunner]) @?= Nothing
  contractRefusal criteria (containers "sh tests/run.sh" [runner ("docker run --rm -v \"$PWD:/w\" -w /w python@sha256:" <> digest <> " python3 -m unittest tests/test_cli.py\n")]) @?= Nothing
  -- The case the review names: the protected image is built, but the tests run in the candidate's.
  assertBool "a check that builds the protected image but runs the tests in the candidate's own" (refusedWith direct (containers "docker build -t t -f tests/Dockerfile.test . && docker run --rm app python3 -m pytest tests/test_cli.py" [pinnedImage]))
  assertBool "even one naming the protected image and tests: containers go through a runner" (refusedWith direct (containers "docker build -t t -f tests/Dockerfile.test . && docker run --rm -v \"$PWD:/w\" -w /w t python3 -m pytest tests/test_cli.py" [pinnedImage]))
  assertBool "a runner beside a direct container run" (refusedWith direct (containers "bash tests/run.sh && docker run --rm app" [pinnedImage, boundRunner]))
  assertBool "a runner running the candidate's own image" (refusedWith unbound (containers "bash tests/run.sh" [runner "docker build -t app .\ndocker run --rm app\n"]))
  assertBool "a runner running the tests in an image pulled by name" (refusedWith unbound (containers "bash tests/run.sh" [runner "docker run --rm -v \"$PWD:/w\" python:3.12 python3 -m pytest tests/test_cli.py\n"]))
  assertBool "a runner that is not protected is not a runner" (refusedWith direct (containers "bash tests/run.sh; docker run x" []))
  assertBool "a protected Dockerfile whose image has no digest" (refusedWith "without its digest: tests/Dockerfile.test (python:3.12-slim)" (containers "bash tests/run.sh" [testImage "FROM python:3.12-slim\n", boundRunner]))
  assertBool "a protected Dockerfile copying from an image by name" (refusedWith "(alpine:3)" (containers "bash tests/run.sh" [testImage ("FROM python@sha256:" <> digest <> "\nCOPY --from=alpine:3 /bin/sh /sh\n"), boundRunner]))
  assertBool "a protected compose file whose image has no digest" (refusedWith "(python:3.12)" (containers "bash tests/run.sh" [ContractTest "tests/compose.test.yaml" "services:\n  t:\n    image: python:3.12\n" [], runner "docker compose -f tests/compose.test.yaml run t pytest tests/test_cli.py\n"]))
  -- Only a program a command starts is a container run: a word elsewhere is not.
  contractRefusal criteria (containers "grep -q docker README.md || python3 -m unittest" []) @?= Nothing
  assertBool "a check that uses no container is not concerned" (not (refusedWith "containers" valid))
  -- A check that shows no behavior change may run containers directly (building the project's own image).
  contractRefusal criteria valid {obligationChecks = obligationChecks valid <> [check "image" "docker build -t app ."]} @?= Nothing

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
  fmap modelText (parseModel "claude-opus-5-5") @?= Just "claude-opus-5-5"
  fmap modelText (parseModel "opus") @?= Just "opus"
  parseModel "" @?= Nothing
  parseModel "Opus" @?= Nothing
  parseModel "opus; rm -rf /" @?= Nothing
  parseModel "-opus" @?= Nothing
  fmap effortText [minBound .. maxBound :: Effort] @?= ["low", "medium", "high", "xhigh", "max"]
  commandPrograms "python3 -m unittest" @?= ["python3"]
  commandPrograms "make build && npm test" @?= ["make", "npm"]
  commandPrograms "FOO=1 cargo test; ./run.sh | grep ok" @?= ["cargo", "grep"]
  commandPrograms "cd app && node --test || true" @?= ["node"]
  commandPrograms "test -f feature.txt && (flutter test)" @?= ["flutter"]
  commandPrograms "" @?= []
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
    refined = valid {obligationChecks = [unitCheck "python3 -m unittest -v" [oid "A1", oid "A2"]]}
    restated = valid {obligationChecks = [(unitCheck "python3 -m unittest" [oid "A1", oid "A2"]) {checkFailsWith = Just "FAIL: test_unknown_flag"}]}
  assertBool "an unjustified change is refused" (either ("without a recorded justification: unit" `T.isInfixOf`) (const False) (revisionOf valid refined []))
  revisionOf valid refined [Supersession "unit" "verbose output"] @?= Right (Refined ["unit: its command changes"])
  revisionOf valid restated [Supersession "unit" "the first test to fail is another"] @?= Right (Refined ["unit: the failure it states changes"])
  assertBool "a blank justification is refused" (either ("no justification" `T.isInfixOf`) (const False) (revisionOf valid refined [Supersession "unit" " "]))
  assertBool "justifying what does not change is refused" (either ("does not make: A1" `T.isInfixOf`) (const False) (revisionOf valid refined [Supersession "unit" "v", Supersession "A1" "x"]))
  -- Changing what was agreed needs a person.
  let
    needsPerson new names = assertBool (T.unpack (T.unwords names)) (isNeedsPerson (revisionOf valid new [Supersession n "because" | n <- names]))
  needsPerson valid {obligationRequirements = [Requirement (oid "R1") "list prints the tasks" False [oid "W1", oid "W2"]]} ["R1"]
  needsPerson valid {obligationCases = [AcceptanceCase (oid "A1") (oid "R1") Positive "two tasks are printed in order"]} ["A2"]
  needsPerson valid {obligationCases = [AcceptanceCase (oid "A1") (oid "R1") Positive "two tasks are printed in order", AcceptanceCase (oid "A2") (oid "R1") Positive "an unknown flag is refused"]} ["A2"]
  needsPerson valid {obligationChecks = [unitCheck "python3 -m unittest" [oid "A1"]]} ["unit"]
  needsPerson valid {obligationChecks = [check "other" "make test"]} ["unit"]
  needsPerson valid {obligationTests = []} ["tests/test_cli.py"]
  needsPerson valid {obligationScope = ["todo.py", "docs/", "billing/"]} ["scope"]
  -- What a check leaves for later checks changes what they run on: a refinement, justified and named for the Reviewer.
  let
    building = valid {obligationChecks = [(unitCheck "python3 -m unittest" [oid "A1", oid "A2"]) {checkOutputs = ["build/"]}]}
  assertBool "an unjustified change of outputs is refused" (either ("without a recorded justification: unit" `T.isInfixOf`) (const False) (revisionOf valid building []))
  revisionOf valid building [Supersession "unit" "later checks use the build"] @?= Right (Refined ["unit: what it builds for later checks changes"])
 where
  isNeedsPerson result =
    case result of
      Right (NeedsPerson _) -> True
      _ -> False

scrutiny :: IO ()
scrutiny = do
  scrutinyOf 0 [] @?= ScrutinyMet
  scrutinyOf 2 [Ruling 1 True "same intent", Ruling 2 True "narrower wording only"] @?= ScrutinyMet
  -- Not ruled on, or ruled on without a reason, or by a number that was not given.
  scrutinyOf 2 [Ruling 1 True "same intent"] @?= ScrutinyUnanswered [2]
  scrutinyOf 2 [Ruling 1 True "same intent", Ruling 2 True "  "] @?= ScrutinyUnanswered [2]
  scrutinyOf 1 [Ruling 3 True "same intent"] @?= ScrutinyUnanswered [1]
  -- A rejection asks a person, whatever else was ruled.
  scrutinyOf 2 [Ruling 1 True "same intent", Ruling 2 False "it no longer checks the error case"]
    @?= ScrutinyRejected [(2, "it no longer checks the error case")]
  scrutinyOf 2 [Ruling 2 False "weaker"] @?= ScrutinyRejected [(2, "weaker")]

policyAndUsage :: IO ()
policyAndUsage = do
  policyValid defaultPolicy @?= True
  policyValid defaultPolicy {policyAttempts = 0} @?= False
  policyValid defaultPolicy {policyTokens = 3000001} @?= False
  fmap stageActive [Planning, Implementing, Verifying, Reviewing, Accepting] @?= [True, True, True, True, True]
  fmap stageActive [Accepted, Attention, Stopped, Failed] @?= [False, False, False, False]
  usageTotal (addUsage (Usage 1 2 3 4) (Usage 10 20 30 40)) @?= 110
  usageTotal noUsage @?= 0
  let
    auditor = addUsage (Usage 11211 2717 0 64258) (Usage 16894 2894 0 197716)
  usageTotal auditor @?= 295690
  runCharge auditor @?= 33716
  runCharge (Usage 1 2 3 4) @?= 6
