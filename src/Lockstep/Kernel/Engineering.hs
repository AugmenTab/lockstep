{- | The Supervisor's rules for one engineering run, pure.

A run takes one Ready Work Unit from an authorized basis to a technically
accepted result: the Planner makes a binding Contract, the Implementer makes
a candidate, the Supervisor checks it independently in the clean verifier,
the Reviewer reviews it, and the Supervisor accepts it into the development
branch. Each step's result decides the next ('afterImplementer',
'afterChecks', 'afterReview'); every retry is counted against a finite
'Policy', and anything the Supervisor may not decide becomes a question for a
person (Needs attention).
-}
module Lockstep.Kernel.Engineering
  ( Stage (..)
  , stageText
  , stageLabel
  , stageActive
  , Role (..)
  , roleText
  , roleLabel
  , roleTools
  , Policy (..)
  , defaultPolicy
  , policyValid
  , Counters (..)
  , initialCounters
  , ImplementerOutcome (..)
  , implementerOutcomeText
  , ReviewVerdict (..)
  , reviewVerdictText
  , Next (..)
  , afterImplementer
  , afterCandidateRefused
  , afterChecks
  , afterReview
  , afterUnreadable
  , ContractCheck (..)
  , ContractTest (..)
  , supersessionRefusal
  , contractRefusal
  , Usage (..)
  , noUsage
  , usageTotal
  , addUsage
  ) where

import Data.Char qualified as Char
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (Show, show)

import Lockstep.Kernel.GitBasis (protectedPathValid)

-- | Where a run is. The first five are active; the rest are where a run ends.
data Stage
  = Planning
  | Implementing
  | Verifying
  | Reviewing
  | Accepting
  | Accepted
  | Attention
  | Stopped
  | Failed
  deriving (Bounded, Enum, Eq, Ord, Show)

stageText :: Stage -> T.Text
stageText stage =
  T.pack $
    case stage of
      Planning -> "planning"
      Implementing -> "implementing"
      Verifying -> "verifying"
      Reviewing -> "reviewing"
      Accepting -> "accepting"
      Accepted -> "accepted"
      Attention -> "attention"
      Stopped -> "stopped"
      Failed -> "failed"

stageLabel :: Stage -> T.Text
stageLabel stage =
  T.pack $
    case stage of
      Planning -> "Planning"
      Implementing -> "Implementing"
      Verifying -> "Verification"
      Reviewing -> "Review"
      Accepting -> "Accepting"
      Accepted -> "Technically accepted"
      Attention -> "Needs attention"
      Stopped -> "Stopped"
      Failed -> "Failed"

-- | A run in an active stage holds the project's repository: no other run may start.
stageActive :: Stage -> Bool
stageActive stage =
  stage `L.elem` [Planning, Implementing, Verifying, Reviewing, Accepting]

data Role
  = Planner
  | Implementer
  | Reviewer
  deriving (Bounded, Enum, Eq, Show)

roleText :: Role -> T.Text
roleText role =
  T.pack $
    case role of
      Planner -> "planner"
      Implementer -> "implementer"
      Reviewer -> "reviewer"

roleLabel :: Role -> T.Text
roleLabel role =
  T.pack $
    case role of
      Planner -> "Planner"
      Implementer -> "Implementer"
      Reviewer -> "Reviewer"

{- | The tools a role's invocation is given. The Planner and the Reviewer can
look and run read-only commands; only the Implementer writes. Every tool runs
in the project's development VM, never where the provider runs.
-}
roleTools :: Role -> [T.Text]
roleTools role =
  fmap T.pack $
    case role of
      Implementer -> ["read", "list", "search", "write", "edit", "exec"]
      _ -> ["read", "list", "search", "exec"]

-- | The owner's limits for one run.
data Policy
  = Policy
  { policyAttempts :: Int
  -- ^ Implementer attempts (a first try and its retries)
  , policySupersessions :: Int
  -- ^ Contract revisions after the first
  , policyUnreadable :: Int
  -- ^ unreadable answers tolerated per run before a person is asked
  , policyTokens :: Int
  -- ^ provider tokens (every kind) one run may use
  }
  deriving (Eq, Show)

-- | Three attempts, two Contract revisions, two unreadable answers, 600 000 tokens.
defaultPolicy :: Policy
defaultPolicy =
  Policy {policyAttempts = 3, policySupersessions = 2, policyUnreadable = 2, policyTokens = 600000}

policyValid :: Policy -> Bool
policyValid policy =
  policyAttempts policy >= 1
    && policyAttempts policy <= 10
    && policySupersessions policy >= 0
    && policySupersessions policy <= 5
    && policyUnreadable policy >= 0
    && policyUnreadable policy <= 5
    && policyTokens policy >= 10000
    && policyTokens policy <= 3000000

-- | What a run has used of its policy.
data Counters
  = Counters
  { countAttempts :: Int
  , countSupersessions :: Int
  , countUnreadable :: Int
  }
  deriving (Eq, Show)

initialCounters :: Counters
initialCounters =
  Counters 0 0 0

-- | How the Implementer says its attempt ended.
data ImplementerOutcome
  = MadeCandidate
  | ImplementationProblem
  | ContractDefect
  | MissingPrerequisite
  | ScopeIssue
  | DecisionNeeded
  deriving (Bounded, Enum, Eq, Show)

implementerOutcomeText :: ImplementerOutcome -> T.Text
implementerOutcomeText outcome =
  T.pack $
    case outcome of
      MadeCandidate -> "candidate"
      ImplementationProblem -> "implementation-problem"
      ContractDefect -> "contract-defect"
      MissingPrerequisite -> "missing-prerequisite"
      ScopeIssue -> "scope-issue"
      DecisionNeeded -> "decision-needed"

data ReviewVerdict
  = ReviewAccept
  | ReviewChanges
  deriving (Bounded, Enum, Eq, Show)

reviewVerdictText :: ReviewVerdict -> T.Text
reviewVerdictText verdict =
  T.pack $
    case verdict of
      ReviewAccept -> "accept"
      ReviewChanges -> "changes"

-- | What the Supervisor does next, with the counters it does it with.
data Next
  = -- | the Planner revises the Contract, for this reason
    Revise T.Text
  | -- | the Implementer tries again, with this feedback
    Retry T.Text
  | Verify
  | Review
  | Accept
  | -- | a person is asked this
    Ask T.Text
  deriving (Eq, Show)

afterImplementer :: Policy -> Counters -> ImplementerOutcome -> T.Text -> (Next, Counters)
afterImplementer policy counters outcome detail =
  case outcome of
    MadeCandidate -> (Verify, counters)
    ImplementationProblem -> retry policy counters (T.pack "The previous attempt reported a problem: " <> detail)
    ContractDefect
      | countSupersessions counters < policySupersessions policy ->
          (Revise detail, counters {countSupersessions = countSupersessions counters + 1})
      | otherwise ->
          (Ask (T.pack "The Implementer reports that the Contract is defective, and the Contract has already been revised the most times allowed: " <> detail), counters)
    MissingPrerequisite -> (Ask (T.pack "The Implementer reports a missing prerequisite: " <> detail), counters)
    ScopeIssue -> (Ask (T.pack "The Implementer reports that the work goes beyond its authorized scope: " <> detail), counters)
    DecisionNeeded -> (Ask detail, counters)

-- | The Supervisor refused the candidate it collected (a changed protected test, a special file, too large).
afterCandidateRefused :: Policy -> Counters -> T.Text -> (Next, Counters)
afterCandidateRefused policy counters reason =
  retry policy counters (T.pack "The Supervisor refused the candidate: " <> reason)

-- | The independent checks: all passed, or the failures' summary.
afterChecks :: Policy -> Counters -> Maybe T.Text -> (Next, Counters)
afterChecks policy counters failure =
  case failure of
    Nothing -> (Review, counters)
    Just summary -> retry policy counters (T.pack "Independent verification failed:\n" <> summary)

afterReview :: Policy -> Counters -> ReviewVerdict -> T.Text -> (Next, Counters)
afterReview policy counters verdict findings =
  case verdict of
    ReviewAccept -> (Accept, counters)
    ReviewChanges -> retry policy counters (T.pack "The independent review asked for changes:\n" <> findings)

{- | A role's answer could not be read (missing, not the schema's shape): the
same role is asked again while the policy allows, then a person is asked.
-}
afterUnreadable :: Policy -> Counters -> Role -> (Maybe Role, Counters)
afterUnreadable policy counters role
  | countUnreadable counters < policyUnreadable policy = (Just role, counters {countUnreadable = countUnreadable counters + 1})
  | otherwise = (Nothing, counters)

retry :: Policy -> Counters -> T.Text -> (Next, Counters)
retry policy counters feedback
  | countAttempts counters < policyAttempts policy = (Retry feedback, counters)
  | otherwise =
      ( Ask (T.pack "The Implementer used every attempt allowed (" <> T.pack (show (policyAttempts policy)) <> T.pack ") without an accepted candidate. The last result: " <> feedback)
      , counters
      )

-- | A verification command of the Contract.
data ContractCheck
  = ContractCheck
  { checkName :: T.Text
  , checkCommand :: T.Text
  }
  deriving (Eq, Show)

-- | A test file the Contract fixes before implementation.
data ContractTest
  = ContractTest
  { testPath :: T.Text
  , testContent :: T.Text
  }
  deriving (Eq, Show)

{- | Whether a Contract may bind: at least one check; check names short, plain
and distinct; commands non-empty; test paths valid protected paths, distinct.
-}
contractRefusal :: [ContractCheck] -> [ContractTest] -> Maybe T.Text
contractRefusal checks tests
  | L.null checks = Just (T.pack "The Contract has no verification command.")
  | not (L.all (nameValid . checkName) checks) = Just (T.pack "A check name must be 1–64 letters, digits, spaces, dots, dashes or underscores.")
  | L.nub names /= names = Just (T.pack "Two checks have the same name.")
  | L.any (T.null . T.strip . checkCommand) checks = Just (T.pack "A check has no command.")
  | L.any ((> 4000) . T.length . checkCommand) checks = Just (T.pack "A check command is longer than 4000 characters.")
  | not (L.all (protectedPathValid . testPath) tests) = Just (T.pack "A protected test has a path that is not a plain relative path.")
  | L.nub paths /= paths = Just (T.pack "Two protected tests have the same path.")
  | otherwise = Nothing
 where
  names = fmap checkName checks
  paths = fmap testPath tests
  nameValid name =
    not (T.null name) && T.length name <= 64 && T.all (\c -> Char.isAlphaNum c || c `L.elem` (" .-_" :: String)) name

{- | A revised Contract keeps every obligation of the one it replaces: each of
its checks (by name) and each protected test (by path) is still there. A
revision may change how an obligation is checked (the reason is recorded) and
add new ones, never drop one.
-}
supersessionRefusal :: ([ContractCheck], [ContractTest]) -> ([ContractCheck], [ContractTest]) -> Maybe T.Text
supersessionRefusal (oldChecks, oldTests) (newChecks, newTests) =
  case (droppedChecks, droppedTests) of
    ([], []) -> Nothing
    _ ->
      Just
        ( T.pack "The revised Contract drops obligations of the one it replaces: "
            <> T.intercalate (T.pack ", ") (droppedChecks <> droppedTests)
        )
 where
  droppedChecks = [checkName c | c <- oldChecks, checkName c `L.notElem` fmap checkName newChecks]
  droppedTests = [testPath t | t <- oldTests, testPath t `L.notElem` fmap testPath newTests]

-- | Provider tokens, by kind.
data Usage
  = Usage
  { usageInput :: Int
  , usageOutput :: Int
  , usageCacheWrite :: Int
  , usageCacheRead :: Int
  }
  deriving (Eq, Show)

noUsage :: Usage
noUsage =
  Usage 0 0 0 0

-- | Every kind counts against the allowance.
usageTotal :: Usage -> Int
usageTotal usage =
  usageInput usage + usageOutput usage + usageCacheWrite usage + usageCacheRead usage

addUsage :: Usage -> Usage -> Usage
addUsage a b =
  Usage
    (usageInput a + usageInput b)
    (usageOutput a + usageOutput b)
    (usageCacheWrite a + usageCacheWrite b)
    (usageCacheRead a + usageCacheRead b)
