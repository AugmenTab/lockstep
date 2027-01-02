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
  , activityLabel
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
  , Ruling (..)
  , Scrutiny (..)
  , scrutinyOf
  , Next (..)
  , afterImplementer
  , afterCandidateRefused
  , checkFailure
  , afterChecks
  , afterReview
  , afterUnreadable
  , ObligationId (..)
  , obligationIdText
  , Polarity (..)
  , polarityText
  , Requirement (..)
  , AcceptanceCase (..)
  , ContractCheck (..)
  , ContractTest (..)
  , Obligations (..)
  , unitObligations
  , projectCheckNames
  , projectChecks
  , trivialCommand
  , commandPrograms
  , toolchainPrograms
  , Model
  , modelText
  , defaultModel
  , parseModel
  , Effort (..)
  , effortText
  , inScope
  , contractRefusal
  , behaviorChecks
  , specificFailure
  , failsAsStated
  , declaredOutputs
  , Supersession (..)
  , Revision (..)
  , revisionOf
  , Usage (..)
  , noUsage
  , usageTotal
  , runCharge
  , addUsage
  , Reported (..)
  , reportedUsage
  , reportedComplete
  ) where

import Data.Char qualified as Char
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (Show, show)

import Lockstep.Kernel.GitBasis (protectedPathValid)

{- | Where a run is. The first five are active. Attention waits for a
person's answer; Paused waits only to go on (its person paused it, answered it
while its project's Engineer was busy, or the service stopped and every
invocation of it was confirmed ended), and goes on when its Engineer runs and
capacity allows. The rest are where a run ends.
-}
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
  | Paused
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
      Paused -> "paused"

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
      Paused -> "Paused"

-- | A run in an active stage holds the project's repository: no other run may start.
stageActive :: Stage -> Bool
stageActive stage =
  stage `L.elem` [Planning, Implementing, Verifying, Reviewing, Accepting]

data Role
  = Planner
  | Implementer
  | Reviewer
  | -- | the Engineer in a project's conversation (R4): it answers, it never changes anything
    Conversation
  | -- | the Bard (R5): it writes a briefing from captured records; it reads, it never changes anything
    Bard
  deriving (Bounded, Enum, Eq, Show)

roleText :: Role -> T.Text
roleText role =
  T.pack $
    case role of
      Planner -> "planner"
      Implementer -> "implementer"
      Reviewer -> "reviewer"
      Conversation -> "conversation"
      Bard -> "bard"

roleLabel :: Role -> T.Text
roleLabel role =
  T.pack $
    case role of
      Planner -> "Planner"
      Implementer -> "Implementer"
      Reviewer -> "Reviewer"
      Conversation -> "Conversation"
      Bard -> "Bard"

{- | The activity a role's configuration is for, as Settings names it: the
Planner's is Planning (an Engineer's plan proposal in the conversation is
routed by it too, with the conversation's read-only tools).
-}
activityLabel :: Role -> T.Text
activityLabel role =
  T.pack $
    case role of
      Planner -> "Planning"
      Implementer -> "Implementation"
      Reviewer -> "Independent review"
      Conversation -> "Conversation"
      Bard -> "Bard"

{- | The tools a role's invocation is given (R2-B4). Only the Implementer
writes or runs commands; the Planner and the Reviewer only read, list and
search, as an account that may not write the workspace, so a command cannot
change the code they plan or review. Every engineering tool runs in the
project's development VM, never where the provider runs. The conversation's
read, list and search are answered by Lockstep itself from one commit's Git
objects ('Lockstep.Engine.Machinery'): nothing it does can write.
-}
roleTools :: Role -> [T.Text]
roleTools role =
  fmap T.pack $
    case role of
      Implementer -> ["read", "list", "search", "write", "edit", "exec"]
      _ -> ["read", "list", "search"]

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

{- | The Reviewer's ruling on one refinement of the Contract (R2-B5): its
number in the list the Reviewer was given, whether it keeps the Work Unit's
intent, and why.
-}
data Ruling
  = Ruling
  { rulingNumber :: Integer
  , rulingUpheld :: Bool
  , rulingReason :: T.Text
  }
  deriving (Eq, Show)

-- | Whether the Reviewer ruled on every refinement, and how.
data Scrutiny
  = -- | every refinement was ruled on, with a reason, and upheld
    ScrutinyMet
  | -- | these refinements were not ruled on (or without a reason): the answer cannot be used
    ScrutinyUnanswered [Integer]
  | -- | the Reviewer found these refinements change the intent: a person decides
    ScrutinyRejected [(Integer, T.Text)]
  deriving (Eq, Show)

{- | The refinements (numbered from 1) bind only when the Reviewer upheld
each one, giving a reason. A rejection asks a person even if the Reviewer
otherwise accepted; a refinement it did not rule on makes the review
unusable. Rulings on numbers it was not given are ignored.
-}
scrutinyOf :: Integer -> [Ruling] -> Scrutiny
scrutinyOf count rulings
  | not (L.null rejected) = ScrutinyRejected rejected
  | not (L.null unanswered) = ScrutinyUnanswered unanswered
  | otherwise = ScrutinyMet
 where
  given = [r | r <- rulings, rulingNumber r >= 1, rulingNumber r <= count, not (T.null (T.strip (rulingReason r)))]
  rejected = [(rulingNumber r, rulingReason r) | r <- given, not (rulingUpheld r)]
  unanswered = [n | n <- [1 .. count], n `L.notElem` fmap rulingNumber given]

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

{- | Classify diagnostic evidence separately from the exit code.
The flag means the environment did not establish a verdict. It cannot
turn a failure into a pass, even for adversarial command output.
-}
checkFailure :: T.Text -> (Bool, T.Text)
checkFailure output =
  let
    lines' = L.reverse (L.filter (not . T.null) (fmap T.strip (T.lines output)))
    findLine terms = L.find (\line -> L.any (\term -> T.pack term `T.isInfixOf` T.toLower line) terms) lines'
    starts terms line = L.any (\term -> T.pack term `T.isPrefixOf` T.toLower line) terms
    -- Bare network phrases also occur in test data and successful retries.
    acquisition = starts ["failed to download ", "failed to fetch http", "error pulling image", "failed to pull image", "error downloading ", "could not download ", "error fetching ", "failed to get successful http response", "fatal: unable to access 'https://", "e: failed to fetch http", "error: failed to download ", "error: failed to pull image"]
    registryResponse line =
      starts ["unexpected response 403 ", "unexpected response 429 ", "unexpected response 5"] line
        && T.pack " for http" `T.isInfixOf` T.toLower line
    transport line =
      starts ["curl: (5)", "curl: (6)", "curl: (7)", "curl: (28)", "curl: (35)", "curl: (52)", "curl: (56)", "curl: (60)", "could not resolve host:", "temporary failure resolving", "npm err! code eai_again", "npm err! code econnreset", "npm err! code etimedout"] line
        || T.toLower line == T.pack "tls handshake timeout"
    -- GNU Make exits 2 but reports the recipe's status. Only look past
    -- its summary when the immediately preceding curl error agrees.
    terminalTransport = case lines' of
      line : _ | transport line -> Just line
      summary : line : _
        | starts ["make: *** [", "gmake: *** ["] summary
        , let
            (_, code) = T.breakOnEnd (T.pack "] Error ") summary
        , T.all Char.isDigit code
        , T.concat [T.pack "curl: (", code, T.pack ")"] `T.isPrefixOf` line
        , transport line ->
            Just line
      _ -> Nothing
    report retryable category diagnostic = (retryable, T.pack category <> T.pack " — " <> T.take 500 (T.strip diagnostic))
  in
    case () of
      _
        | Just line <- findLine ["assertion failed", "assertionerror", "expected:", "test failed", "tests failed", "assert failed"] -> report False "Acceptance check" line
        | Just line <- findLine ["syntax error", "not in scope", "compilation failed", "undefined reference"] -> report False "Implementation" line
        | Just line <- findLine ["no space left on device", "cannot allocate memory", "out of memory", "disk quota exceeded", "resource temporarily unavailable"] -> report True "Execution resource" line
        | Just line <- findLine ["could not resolve dependencies", "no matching distribution found", "no matching package version", "no such version", "no matching manifest", "not our ref", "couldn't find remote ref", "no matching version", "unknown package:", "no candidate version", "unable to locate package", "no matching package named", "manifest unknown", "did not match any file"] -> report False "Dependency declaration" line
        | Just line <- L.find registryResponse lines' -> report True "Dependency acquisition" line
        | Just line <- L.find acquisition lines' -> report True "Dependency acquisition" (fromMaybe line (findLine ["proxy after connect", "curl: (", "connection reset by peer"]))
        | Just line <- terminalTransport -> report True "Network or registry" line
        | Just line <- findLine ["failure:"] -> report False "Acceptance check" line
        | Just line <- findLine ["error:"] -> report False "Implementation" line
        | otherwise -> report False "Check failed" (T.takeEnd 500 output)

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

-- Obligations ---------------------------------------------------------------------

{- | The name of one obligation: a Work Unit acceptance criterion (@W1@, …,
numbered by the Supervisor), a requirement or an acceptance case (named by
the Planner). Checks are named by their name, protected tests by their path.
-}
newtype ObligationId
  = ObligationId T.Text
  deriving (Eq, Ord, Show)

obligationIdText :: ObligationId -> T.Text
obligationIdText (ObligationId text) =
  text

-- | 1–32 letters, digits, dots, dashes or underscores.
obligationIdValid :: ObligationId -> Bool
obligationIdValid (ObligationId text) =
  not (T.null text) && T.length text <= 32 && T.all (\c -> Char.isAsciiUpper c || Char.isAsciiLower c || Char.isDigit c || c `L.elem` ("._-" :: String)) text

-- | Whether an acceptance case shows the behavior happening, or being refused.
data Polarity
  = Positive
  | Negative
  deriving (Bounded, Enum, Eq, Show)

polarityText :: Polarity -> T.Text
polarityText polarity =
  T.pack $
    case polarity of
      Positive -> "positive"
      Negative -> "negative"

-- | One thing the result must do, and the Work Unit criteria it fulfils.
data Requirement
  = Requirement
  { requirementId :: ObligationId
  , requirementText :: T.Text
  , requirementBehavior :: Bool
  -- ^ it changes what the project does (so it needs positive and negative verification, test first)
  , requirementFulfils :: [ObligationId]
  }
  deriving (Eq, Show)

-- | One case that shows a requirement is met.
data AcceptanceCase
  = AcceptanceCase
  { caseId :: ObligationId
  , caseRequirement :: ObligationId
  , casePolarity :: Polarity
  , caseText :: T.Text
  }
  deriving (Eq, Show)

-- | A verification command, and the acceptance cases it shows.
data ContractCheck
  = ContractCheck
  { checkName :: T.Text
  , checkCommand :: T.Text
  , checkCovers :: [ObligationId]
  , checkFailsWith :: Maybe T.Text
  {- ^ for a check that shows a behavior change: text its output contains when
  it fails because the behavior is missing (the failing test's name or
  assertion), so test first can tell that failure from any other
  -}
  , checkOutputs :: [T.Text]
  {- ^ what the check builds that a later check may use (a path, or a
  directory ending in @/@): everything else a check leaves beside the
  candidate is removed before the next check runs
  -}
  }
  deriving (Eq, Show)

-- | A test file the Contract fixes before implementation, and the acceptance cases it encodes.
data ContractTest
  = ContractTest
  { testPath :: T.Text
  , testContent :: T.Text
  , testCovers :: [ObligationId]
  }
  deriving (Eq, Show)

-- | What a Contract binds: everything the Supervisor checks a revision and a candidate against.
data Obligations
  = Obligations
  { obligationRequirements :: [Requirement]
  , obligationCases :: [AcceptanceCase]
  , obligationChecks :: [ContractCheck]
  , obligationTests :: [ContractTest]
  , obligationScope :: [T.Text]
  -- ^ the paths (a file, or a directory ending in @/@) the candidate may change
  , obligationArtifact :: Maybe T.Text
  }
  deriving (Eq, Show)

{- | The criteria of a Work Unit, as obligations @W1@, @W2@, …: each non-empty
line of its acceptance criteria (a leading list mark removed), or, when it
has none, the Work Unit as a whole.
-}
unitObligations :: T.Text -> T.Text -> [(ObligationId, T.Text)]
unitObligations title acceptance =
  L.zip [ObligationId (T.pack ("W" <> show n)) | n <- [1 :: Int ..]] $
    case [l | l <- fmap (unmark . T.strip) (T.lines acceptance), not (T.null l)] of
      [] -> [T.pack "Do what the Work Unit asks: " <> title]
      criteria -> criteria
 where
  unmark line =
    T.strip $ case T.uncons line of
      Just (c, rest) | c `L.elem` ("-*•" :: String) -> rest
      _ -> T.dropWhile (\c -> c == '.' || c == ')') (T.dropWhile Char.isDigit line)

-- | Check names the Supervisor gives the project's own build and test commands.
projectCheckNames :: [T.Text]
projectCheckNames =
  fmap T.pack ["project build", "project test"]

{- | The project's configured build and test commands, as checks that bind
every Contract of the run whatever the Planner wrote (R2-B5).
-}
projectChecks :: T.Text -> T.Text -> [ContractCheck]
projectChecks build test =
  [ ContractCheck name command [] Nothing []
  | (name, command) <- L.zip projectCheckNames [T.strip build, T.strip test]
  , not (T.null command)
  ]

{- | A command that succeeds whatever the candidate is: a no-op, or one whose
failure is turned into success at its end. Such a check verifies nothing.
-}
trivialCommand :: T.Text -> Bool
trivialCommand command =
  normal `L.elem` noOps || L.any (`T.isSuffixOf` normal) masks
 where
  normal = T.unwords (T.words (T.dropWhileEnd (== ';') (T.strip command)))
  noOps = fmap T.pack ["", "true", ":", "exit", "exit 0", "/bin/true", "/usr/bin/true", "echo", "echo ok"]
  masks = fmap T.pack ["|| true", "||true", "|| :", "|| exit 0", "; true", "; exit 0", "; :", "&& true || true"]

{- | The programs a shell command starts, as far as they can be told without
running it: the first word of each part between @&&@, @||@, @;@ and @|@,
past any @NAME=value@ assignments, leaving out the shell's own commands and
paths (@./run.sh@, @bin/test@: files of the project). What the readiness
check asks the VM for; the command itself still runs as written.
-}
commandPrograms :: T.Text -> [T.Text]
commandPrograms command =
  L.nub [p | part <- parts, Just p <- [program (T.words part)], p `L.notElem` builtins, not (T.pack "/" `T.isInfixOf` p)]
 where
  parts = L.concatMap (T.splitOn (T.pack ";")) (L.concatMap (T.splitOn (T.pack "|")) (T.splitOn (T.pack "&&") command))
  program ws =
    case L.dropWhile (\w -> T.pack "=" `T.isInfixOf` w && not (T.pack "/" `T.isPrefixOf` w)) ws of
      w : _ -> Just (T.dropWhile (`L.elem` ("({" :: String)) w)
      [] -> Nothing
  builtins =
    fmap T.pack ["cd", "test", "[", "[[", "echo", "printf", "export", "true", "false", "exit", "set", ":", "source", ".", "if", "then", "else", "fi", "for", "do", "done", "while", "!", "{", "}", "(", ")", ""]

-- | A model name or alias as the provider's CLI takes it (@sonnet@, @claude-sonnet-5-5@).
newtype Model
  = Model T.Text
  deriving (Eq, Show)

modelText :: Model -> T.Text
modelText (Model name) =
  name

-- | The model a workspace uses until its owner chooses one.
defaultModel :: Model
defaultModel =
  Model (T.pack "opus")

-- | Lowercase letters, digits, @-@ and @.@, starting with a letter; at most 64.
parseModel :: T.Text -> Maybe Model
parseModel name =
  if valid then Just (Model name) else Nothing
 where
  valid =
    T.length name <= 64
      && T.all (\c -> Char.isAsciiLower c || Char.isDigit c || c == '-' || c == '.') name
      && maybe False (Char.isAsciiLower . fst) (T.uncons name)

-- | The provider CLI's effort levels.
data Effort
  = EffortLow
  | EffortMedium
  | EffortHigh
  | EffortXHigh
  | EffortMax
  deriving (Bounded, Enum, Eq, Show)

effortText :: Effort -> T.Text
effortText effort =
  T.pack $
    case effort of
      EffortLow -> "low"
      EffortMedium -> "medium"
      EffortHigh -> "high"
      EffortXHigh -> "xhigh"
      EffortMax -> "max"

-- | The usual toolchains: the Planner is told which of them the VMs have.
toolchainPrograms :: [T.Text]
toolchainPrograms =
  fmap T.pack ["bash", "python3", "git", "docker", "make", "gcc", "node", "npm", "cargo", "go", "java", "dart", "flutter"]

-- | A plain relative path, or a directory of one ending in @/@.
scopeEntryValid :: T.Text -> Bool
scopeEntryValid entry =
  protectedPathValid (if T.pack "/" `T.isSuffixOf` entry then T.dropEnd 1 entry else entry)

-- | Whether the path is within one of the scope's entries.
inScope :: [T.Text] -> T.Text -> Bool
inScope scope path =
  L.any covers scope
 where
  covers entry
    | T.pack "/" `T.isSuffixOf` entry = entry `T.isPrefixOf` path
    | otherwise = entry == path

{- | Whether a Contract may bind (R2-B5): requirements that between them
fulfil every criterion of the Work Unit; for each requirement at least one
acceptance case, and for a behavior change a positive and a negative one and
a protected test; every case shown by a check; checks named plainly (never
like the project's own), each with a command that can fail; a scope of plain
paths. The first reason it may not, or Nothing.
-}
contractRefusal :: [ObligationId] -> Obligations -> Maybe T.Text
contractRefusal criteria obligations =
  L.find (const True) [reason | (True, reason) <- rules]
 where
  requirements = obligationRequirements obligations
  cases = obligationCases obligations
  checks = obligationChecks obligations
  tests = obligationTests obligations
  ids = fmap requirementId requirements <> fmap caseId cases
  caseIds = fmap caseId cases
  casesOf r = [c | c <- cases, caseRequirement c == requirementId r]
  testedCases = L.concatMap testCovers tests
  checkedCases = L.concatMap checkCovers checks
  names = fmap checkName checks
  paths = fmap testPath tests
  named = T.intercalate (T.pack ", ")
  idList = named . fmap obligationIdText
  unfulfilled = [w | w <- criteria, not (L.any ((w `L.elem`) . requirementFulfils) requirements)]
  without what = [r | r <- requirements, not (what r)]
  rules =
    [ (L.null requirements, T.pack "The Contract has no requirement.")
    , (not (L.all obligationIdValid ids), T.pack "A requirement or case id must be 1–32 letters, digits, dots, dashes or underscores.")
    , (L.nub ids /= ids, T.pack "Two requirements or cases have the same id.")
    , (L.any (T.null . T.strip . requirementText) requirements, T.pack "A requirement says nothing.")
    , (L.any (L.any (`L.notElem` criteria) . requirementFulfils) requirements, T.pack "A requirement fulfils a Work Unit criterion that does not exist (they are " <> idList criteria <> T.pack ").")
    , (not (L.null unfulfilled), T.pack "No requirement fulfils the Work Unit's criteria " <> idList unfulfilled <> T.pack ".")
    , (L.any ((`L.notElem` fmap requirementId requirements) . caseRequirement) cases, T.pack "An acceptance case names a requirement that does not exist.")
    , (not (L.null (without (not . L.null . casesOf))), T.pack "Requirements without an acceptance case: " <> idList (fmap requirementId (without (not . L.null . casesOf))) <> T.pack ".")
    , (not (L.null (without (\r -> not (requirementBehavior r) || bothPolarities r))), T.pack "A behavior change needs a positive and a negative acceptance case: " <> idList (fmap requirementId (without (\r -> not (requirementBehavior r) || bothPolarities r))) <> T.pack ".")
    , (L.null checks, T.pack "The Contract has no verification command.")
    , (not (L.all (nameValid . checkName) checks), T.pack "A check name must be 1–64 letters, digits, spaces, dots, dashes or underscores.")
    , (L.nub names /= names, T.pack "Two checks have the same name.")
    , (L.any (`L.elem` projectCheckNames) names, T.pack "The check names " <> named projectCheckNames <> T.pack " are the project's own checks; the Supervisor adds them.")
    , (L.any ((> 4000) . T.length . checkCommand) checks, T.pack "A check command is longer than 4000 characters.")
    , (L.any (trivialCommand . checkCommand) checks, T.pack "A check succeeds whatever the candidate is (" <> named [checkName c | c <- checks, trivialCommand (checkCommand c)] <> T.pack "): every check must be able to fail.")
    , (L.any (`L.notElem` caseIds) (checkedCases <> testedCases), T.pack "A check or protected test covers an acceptance case that does not exist.")
    , (L.any (`L.notElem` checkedCases) caseIds, T.pack "Acceptance cases no check shows: " <> idList [c | c <- caseIds, c `L.notElem` checkedCases] <> T.pack ".")
    ,
      ( not (L.null vague)
      , T.pack "A check that shows a behavior change must say how it fails while the behavior is missing: "
          <> named vague
          <> T.pack ". Give it fails_with: text its output then contains, such as the failing test's name or assertion (a general word like error or failed does not tell that failure from any other)."
      )
    , (not (L.null (without (\r -> not (requirementBehavior r) || L.any ((`L.elem` testedCases) . caseId) (casesOf r)))), T.pack "A behavior change needs a protected test written now: " <> idList (fmap requirementId (without (\r -> not (requirementBehavior r) || L.any ((`L.elem` testedCases) . caseId) (casesOf r)))) <> T.pack ".")
    , (not (L.all (protectedPathValid . testPath) tests), T.pack "A protected test has a path that is not a plain relative path.")
    , (L.nub paths /= paths, T.pack "Two protected tests have the same path.")
    , (L.null (obligationScope obligations), T.pack "The Contract names no scope: the files the Implementer may change.")
    , (not (L.all scopeEntryValid (obligationScope obligations)), T.pack "A scope entry must be a plain relative path, or a directory ending in /.")
    , (maybe False (not . protectedPathValid) (obligationArtifact obligations), T.pack "The artifact must be a plain relative path.")
    , (not (L.all (L.all scopeEntryValid . checkOutputs) checks), T.pack "A check's output must be a plain relative path, or a directory ending in /.")
    ,
      ( not (L.null unpinned)
      , T.pack "A protected container definition uses an image without its digest: "
          <> named unpinned
          <> T.pack ". Pin every image a protected Dockerfile, Containerfile or compose file uses by its digest (IMAGE@sha256:...), so the test-first run and the verification use the same toolchain."
      )
    ,
      ( not (L.null direct)
      , T.pack "A behavior check runs containers itself: "
          <> named direct
          <> T.pack ". Run them through a protected runner: a protected file of yours (such as tests/run.sh) that builds the tests' image from your protected definition, or runs one pinned by digest, and runs the named protected tests in it; the check is then only: bash tests/run.sh. The image and the tests it runs are both yours, so the candidate's own image or entrypoint cannot stand in for them."
      )
    ,
      ( not (L.null unboundRunners)
      , T.pack "A protected runner that uses containers must name the protected tests it runs and the image they run in: "
          <> named unboundRunners
          <> T.pack ". Name the tests by path, and build from a protected Dockerfile or compose file (-f PATH) or run an image pinned by digest (IMAGE@sha256:...)."
      )
    ]
  unpinned = L.concatMap (\t -> [testPath t <> T.pack " (" <> ref <> T.pack ")" | ref <- unpinnedImages (testPath t) (testContent t)]) tests
  direct = [checkName c | c <- behaviorChecks obligations, usesContainers (checkCommand c)]
  unboundRunners =
    [ testPath t
    | c <- behaviorChecks obligations
    , Just t <- [protectedRunner tests c]
    , usesContainers (testContent t)
    , not (runnerBound tests t)
    ]
  bothPolarities r =
    L.any ((== Positive) . casePolarity) (casesOf r) && L.any ((== Negative) . casePolarity) (casesOf r)
  vague = [checkName c | c <- behaviorChecks obligations, not (maybe False specificFailure (checkFailsWith c))]
  nameValid name =
    not (T.null name) && T.length name <= 64 && T.all (\c -> Char.isAlphaNum c || c `L.elem` (" .-_" :: String)) name

{- | Whether a check's stated failure names something of its own: at least 6
characters, at most 200, and not a word any failure prints (an error, a
traceback, a missing command or file).
-}
specificFailure :: T.Text -> Bool
specificFailure text =
  T.length stripped >= 6 && T.length stripped <= 200 && T.toLower stripped `L.notElem` general
 where
  stripped = T.strip text
  general =
    fmap
      T.pack
      [ "error"
      , "errors"
      , "failed"
      , "failure"
      , "failures"
      , "traceback"
      , "exception"
      , "assertionerror"
      , "assertion failed"
      , "not found"
      , "command not found"
      , "no such file or directory"
      , "exit status 1"
      , "exit code 1"
      ]

{- | Whether a check's failure on the basis is the one it states: its output
holds its 'checkFailsWith' text. A check that states none (one not showing a
behavior change) has no such failure.
-}
failsAsStated :: ContractCheck -> T.Text -> Bool
failsAsStated check output =
  maybe False (\text -> T.strip text `T.isInfixOf` output) (checkFailsWith check)

{- | What the checks may leave for one another: the outputs they declare and
the Contract's artifact. Anything else a check leaves is removed before the
next check runs, so no check's leftovers become another's inputs.
-}
declaredOutputs :: Obligations -> [T.Text]
declaredOutputs obligations =
  L.nub (L.concatMap checkOutputs (obligationChecks obligations) <> maybe [] pure (obligationArtifact obligations))

{- | A command's words, as a person reads its paths: split at spaces, quotes
and shell punctuation, without a leading @./@ or a trailing @/@.
-}
commandWords :: T.Text -> [T.Text]
commandWords command =
  [ T.dropWhileEnd (== '/') (fromMaybe w (T.stripPrefix (T.pack "./") w))
  | w <- T.split (\c -> Char.isSpace c || c `L.elem` ("\"'`;&|()<>=:," :: String)) command
  , not (T.null w)
  ]

{- | Whether a command (or a script, line by line) starts containers: Docker,
Podman or a compose of either, as a program it starts ('commandPrograms'; a
word elsewhere, such as grep docker, is not one). A lint, not a shell's
reading: a program started through another (bash -c "docker ...") is not seen;
the Reviewer and the red and green runs judge what actually runs.
-}
usesContainers :: T.Text -> Bool
usesContainers command =
  L.any (L.any (`L.elem` containerPrograms) . commandPrograms) (T.lines command)
 where
  containerPrograms = fmap T.pack ["docker", "podman", "docker-compose", "podman-compose"]

{- | The protected runner a check is, if it is one: its whole command is
@bash PATH@, @sh PATH@ or @./PATH@ of a protected test (the explicit form a
behavior check runs containers through).
-}
protectedRunner :: [ContractTest] -> ContractCheck -> Maybe ContractTest
protectedRunner tests check =
  case T.words (checkCommand check) of
    [shell, path] | shell `L.elem` fmap T.pack ["bash", "sh"] -> byPath path
    [path] -> T.stripPrefix (T.pack "./") path >>= byPath
    _ -> Nothing
 where
  byPath path = L.find ((== path) . testPath) tests

{- | Whether a protected file defines containers: a Dockerfile or
Containerfile (of any suffix), or a compose file.
-}
containerDefinition :: T.Text -> Bool
containerDefinition path =
  L.any ((`T.isPrefixOf` base) . T.pack) ["dockerfile", "containerfile"]
    || L.any ((`T.isSuffixOf` base) . T.pack) [".dockerfile", ".containerfile"]
    || (T.pack "compose" `T.isInfixOf` base && L.any ((`T.isSuffixOf` base) . T.pack) [".yml", ".yaml"])
 where
  base = T.toLower (T.takeWhileEnd (/= '/') path)

-- | Whether an image reference names its content by digest.
pinnedImage :: T.Text -> Bool
pinnedImage ref =
  case T.breakOn (T.pack "@sha256:") ref of
    (_, rest) -> T.length (T.drop 8 rest) >= 64 && T.all Char.isHexDigit (T.take 64 (T.drop 8 rest))

{- | The images a protected container definition uses without their digest:
in a Dockerfile, each @FROM@ image and @--from=@ image that is not an earlier
stage (nor @scratch@); in a compose file, each @image:@.
-}
unpinnedImages :: T.Text -> T.Text -> [T.Text]
unpinnedImages path content
  | not (containerDefinition path) = []
  | T.pack "compose" `T.isInfixOf` T.toLower path = L.filter (not . pinnedImage) composeImages
  | otherwise = L.filter (not . pinnedImage) (L.nub (go [] (T.lines content)))
 where
  composeImages =
    [ T.dropAround (`L.elem` ("\"'" :: String)) (T.strip rest)
    | line <- T.lines content
    , Just rest <- [T.stripPrefix (T.pack "image:") (T.stripStart line)]
    ]
  go _ [] = []
  go stages (line : rest) =
    case T.words line of
      keyword : args
        | T.toUpper keyword == T.pack "FROM" ->
            let
              plain = L.filter (not . (T.pack "--" `T.isPrefixOf`)) args
              image = L.take 1 plain
              alias = case L.drop 1 plain of
                as' : name : _ | T.toUpper as' == T.pack "AS" -> [T.toLower name]
                _ -> []
              used = [i | i <- image <> froms args, T.toLower i `L.notElem` (T.pack "scratch" : stages)]
            in
              used <> go (alias <> stages) rest
        | otherwise -> [i | i <- froms args, T.toLower i `L.notElem` stages, not (T.all Char.isDigit i)] <> go stages rest
      [] -> go stages rest
  froms args = [i | a <- args, Just i <- [T.stripPrefix (T.pack "--from=") a]]

{- | Whether a protected runner that uses containers names, in its text,
another protected test (its path, a directory of it, or its file name without
extension) and the image the tests run in: a protected container definition
or an image pinned by digest. A lint of the Planner's own file: the Reviewer
judges that it runs those tests in that image, and the test-first run and the
verification show what it does.
-}
runnerBound :: [ContractTest] -> ContractTest -> Bool
runnerBound tests runner =
  L.any (namesTest . testPath) [t | t <- tests, testPath t /= testPath runner, not (containerDefinition (testPath t))]
    && (L.any (`L.elem` ws) definitions || pinned)
 where
  content = testContent runner
  ws = commandWords content
  definitions = [testPath t | t <- tests, containerDefinition (testPath t)]
  pinned = L.any pinnedImage (T.words content)
  namesTest path =
    let
      segments = T.splitOn (T.pack "/") path
      ancestors = [T.intercalate (T.pack "/") (L.take n segments) | n <- [1 .. L.length segments - 1]]
      stem = T.takeWhile (/= '.') (T.takeWhileEnd (/= '/') path)
    in
      L.any (`L.elem` ws) (path : stem : ancestors)

{- | The checks that must fail on the basis with the protected tests in place
(R2-B5's test-first gate): those that show a case of a behavior change. A
check that already passes there does not show the behavior is missing.
-}
behaviorChecks :: Obligations -> [ContractCheck]
behaviorChecks obligations =
  [c | c <- obligationChecks obligations, L.any (`L.elem` behaviorCases) (checkCovers c)]
 where
  behaviorRequirements = [requirementId r | r <- obligationRequirements obligations, requirementBehavior r]
  behaviorCases = [caseId c | c <- obligationCases obligations, caseRequirement c `L.elem` behaviorRequirements]

-- | A revision's recorded reason for changing one obligation: its id, check name, test path, @scope@ or @artifact@.
data Supersession
  = Supersession
  { supersededName :: T.Text
  , supersededJustification :: T.Text
  }
  deriving (Eq, Show)

-- | What a revision does to the obligations of the Contract in force.
data Revision
  = -- | only adds obligations
    Additive
  | {- | changes how obligations are met (wording, a check's command, a test's
    content, narrowing the scope), each justified: it binds, and the Reviewer
    scrutinizes each change against the original intent
    -}
    Refined [T.Text]
  | {- | removes an obligation or changes what is asked or who may change what
    (a requirement's intent, a case's polarity, a behavior made non-behavior,
    a wider scope, a removed artifact): only a person may approve it
    -}
    NeedsPerson [T.Text]
  deriving (Eq, Show)

{- | How a revision changes the Contract in force (R2-B5). Every obligation it
changes or removes must be named by a supersession with a justification, and
a supersession may only name what it changes: names that match prove nothing
about meaning, so a changed command, test or wording is a recorded refinement,
never silently the same obligation.
-}
revisionOf :: Obligations -> Obligations -> [Supersession] -> Either T.Text Revision
revisionOf old new supersessions
  | L.any (T.null . T.strip . supersededJustification) supersessions = Left (T.pack "A supersession has no justification.")
  | not (L.null unjustified) = Left (T.pack "The revision changes obligations without a recorded justification: " <> T.intercalate (T.pack ", ") unjustified <> T.pack ".")
  | not (L.null unchanged) = Left (T.pack "The revision justifies changes it does not make: " <> T.intercalate (T.pack ", ") unchanged <> T.pack ".")
  | not (L.null personal) = Right (NeedsPerson (fmap describe changes))
  | not (L.null changes) = Right (Refined (fmap describe changes))
  | otherwise = Right Additive
 where
  justified = fmap supersededName supersessions
  unjustified = [name | (name, _, _) <- changes, name `L.notElem` justified]
  unchanged = [name | name <- justified, name `L.notElem` [n | (n, _, _) <- changes]]
  personal = [name | (name, _, True) <- changes]
  describe (name, what, _) = name <> T.pack ": " <> what
  byId f xs = [(obligationIdText (f x), x) | x <- xs]
  requirementChanges =
    [ change
    | (name, r) <- byId requirementId (obligationRequirements old)
    , change <- case L.lookup name (byId requirementId (obligationRequirements new)) of
        Nothing -> [(name, T.pack "the requirement is removed", True)]
        Just r'
          | requirementBehavior r && not (requirementBehavior r') -> [(name, T.pack "it is no longer a behavior change", True)]
          | L.any (`L.notElem` requirementFulfils r') (requirementFulfils r) -> [(name, T.pack "it no longer fulfils every criterion it did", True)]
          | requirementText r /= requirementText r' -> [(name, T.pack "its wording changes", False)]
          | otherwise -> []
    ]
  caseChanges =
    [ change
    | (name, c) <- byId caseId (obligationCases old)
    , change <- case L.lookup name (byId caseId (obligationCases new)) of
        Nothing -> [(name, T.pack "the acceptance case is removed", True)]
        Just c'
          | casePolarity c /= casePolarity c' || caseRequirement c /= caseRequirement c' -> [(name, T.pack "it shows something else", True)]
          | caseText c /= caseText c' -> [(name, T.pack "its wording changes", False)]
          | otherwise -> []
    ]
  checkChanges =
    [ change
    | c <- obligationChecks old
    , change <- case L.find ((== checkName c) . checkName) (obligationChecks new) of
        Nothing -> [(checkName c, T.pack "the check is removed", True)]
        Just c'
          | L.any (`L.notElem` checkCovers c') (checkCovers c) -> [(checkName c, T.pack "it no longer shows every case it did", True)]
          | checkCommand c /= checkCommand c' -> [(checkName c, T.pack "its command changes", False)]
          | checkFailsWith c /= checkFailsWith c' -> [(checkName c, T.pack "the failure it states changes", False)]
          | checkOutputs c /= checkOutputs c' -> [(checkName c, T.pack "what it builds for later checks changes", False)]
          | otherwise -> []
    ]
  testChanges =
    [ change
    | t <- obligationTests old
    , change <- case L.find ((== testPath t) . testPath) (obligationTests new) of
        Nothing -> [(testPath t, T.pack "the protected test is removed", True)]
        Just t'
          | L.any (`L.notElem` testCovers t') (testCovers t) -> [(testPath t, T.pack "it no longer encodes every case it did", True)]
          | testContent t /= testContent t' -> [(testPath t, T.pack "its content changes", False)]
          | otherwise -> []
    ]
  widened = [e | e <- obligationScope new, not (inScopeEntry (obligationScope old) e)]
  narrowed = [e | e <- obligationScope old, e `L.notElem` obligationScope new]
  scopeChanges =
    [(T.pack "scope", T.pack "it widens to " <> T.intercalate (T.pack ", ") widened, True) | not (L.null widened)]
      <> [(T.pack "scope", T.pack "it narrows", False) | L.null widened, not (L.null narrowed)]
  artifactChanges =
    case (obligationArtifact old, obligationArtifact new) of
      (Just _, Nothing) -> [(T.pack "artifact", T.pack "the artifact is removed", True)]
      (Just a, Just a') | a /= a' -> [(T.pack "artifact", T.pack "another artifact", False)]
      _ -> []
  changes = requirementChanges <> caseChanges <> checkChanges <> testChanges <> scopeChanges <> artifactChanges
  inScopeEntry scope entry =
    entry `L.elem` scope || inScope scope entry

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

{- | Engineering allowances cover new input, output and cache creation.
Provider account limits and the audit trail still use the full total.
-}
runCharge :: Usage -> Int
runCharge usage =
  usageInput usage + usageOutput usage + usageCacheWrite usage

-- | Total reported usage, including cache reads.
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

{- | What the provider reported of an invocation's usage (R2-B6): the total of
its final result, only what it reported before it ended some other way (at
least that much was used), or nothing.
-}
data Reported
  = ReportedFinal Usage
  | ReportedPartial Usage
  | ReportedNone
  deriving (Eq, Show)

-- | The usage known to have been used: the total, or at least the part reported.
reportedUsage :: Reported -> Maybe Usage
reportedUsage reported =
  case reported of
    ReportedFinal usage -> Just usage
    ReportedPartial usage -> Just usage
    ReportedNone -> Nothing

-- | Whether the whole usage is known: only a final result says so.
reportedComplete :: Reported -> Bool
reportedComplete reported =
  case reported of
    ReportedFinal _ -> True
    _ -> False
