{- | The structured answers of the Engineer's roles, each with one Fleece
schema. The same schema decodes the answer ("Fleece.Aeson"), stores it
('Lockstep.Data.Fleece.fleeceField') and is given to the provider as the shape
the answer must take ('Lockstep.Data.JsonSchema.jsonSchema').
-}
module Lockstep.Data.Roles
  ( Contract (..)
  , contractSchema
  , storedContractSchema
  , contractObligations
  , ImplementerAnswer (..)
  , implementerSchema
  , ReviewerAnswer (..)
  , reviewerSchema
  , Finding (..)
  , Severity (..)
  , severityText
  ) where

import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Fleece.Core ((#+))
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Kernel.Engineering
  ( AcceptanceCase (..)
  , ContractCheck (..)
  , ContractTest (..)
  , ImplementerOutcome
  , ObligationId (..)
  , Obligations (..)
  , Polarity (..)
  , Requirement (..)
  , ReviewVerdict
  , Ruling (..)
  , Supersession (..)
  , implementerOutcomeText
  , obligationIdText
  , polarityText
  , reviewVerdictText
  )

{- | The Planner's answer, and once accepted by the Supervisor, a binding
Contract revision (stored with the project's own checks, which the Supervisor
adds).
-}
data Contract
  = Contract
  { contractSummary :: T.Text
  , contractRequirements :: [Requirement]
  , contractCases :: [AcceptanceCase]
  , contractTests :: [ContractTest]
  , contractChecks :: [ContractCheck]
  , contractScope :: [T.Text]
  , contractArtifact :: Maybe T.Text
  , contractNotes :: T.Text
  , contractSupersessions :: [Supersession]
  }

contractObligations :: Contract -> Obligations
contractObligations contract =
  Obligations
    { obligationRequirements = contractRequirements contract
    , obligationCases = contractCases contract
    , obligationChecks = contractChecks contract
    , obligationTests = contractTests contract
    , obligationScope = contractScope contract
    , obligationArtifact = contractArtifact contract
    }

contractSchema :: FC.Fleece t => FC.Schema t Contract
contractSchema =
  FC.describeSchema (T.pack "The binding Contract for this Work Unit. Every check runs, as written, in a clean Linux VM against the exact candidate; the work is accepted only if every check exits 0. The project's own build and test commands, if it has any, are added as binding checks by the Supervisor.")
    . FC.object
    $ FC.constructor Contract
      #+ FC.required "summary" contractSummary (described "What will be built, in two or three sentences." FC.text)
      #+ FC.required "requirements" contractRequirements (described "What the result must do: every criterion of the Work Unit (W1, W2, …), made precise. Between them the requirements must fulfil every criterion." (FC.list requirementSchema))
      #+ FC.required "cases" contractCases (described "The acceptance cases that show each requirement is met. A behavior change needs a positive case (it does what is asked) and a negative case (it refuses what it must refuse)." (FC.list caseSchema))
      #+ FC.required "tests" contractTests (described "Test files written now, before implementation; the Implementer may not change them. A behavior change needs one, and its checks must fail on the code as it is now." (FC.list testSchema))
      #+ FC.required "checks" contractChecks (described "Verification commands, run in the repository root with bash; at least one, each able to fail (never `true`, `|| true` and the like). Every acceptance case must be shown by a check." (FC.list checkSchema))
      #+ FC.required "scope" contractScope (described "The files (a path) and directories (a path ending in /) the Implementer may change, relative to the repository root. Protected tests are in scope implicitly. Anything else changed is refused." (FC.list FC.text))
      #+ FC.optional "artifact" contractArtifact (described "A file one of the checks builds that a person can download and try, as a path relative to the repository root." FC.text)
      #+ FC.required "notes" contractNotes (described "Anything the Implementer must know: conventions, constraints, decisions." FC.text)
      #+ FC.required "supersessions" contractSupersessions (described "Only when revising a Contract: for every obligation you change or remove (a requirement or case by id, a check by name, a test by path, \"scope\" or \"artifact\"), why. Empty for a first Contract." (FC.list supersessionSchema))

obligationIdSchema :: FC.Fleece t => FC.Schema t ObligationId
obligationIdSchema =
  FC.transform obligationIdText ObligationId FC.text

requirementSchema :: FC.Fleece t => FC.Schema t Requirement
requirementSchema =
  FC.object $
    FC.constructor Requirement
      #+ FC.required "id" requirementId (described "A short id: R1, R2, …" obligationIdSchema)
      #+ FC.required "text" requirementText (described "The requirement, precisely." FC.text)
      #+ FC.required "behavior" requirementBehavior (described "true if it changes what the project does (then it needs positive and negative cases and a protected test); false for documentation, configuration or refactoring that changes no behavior." FC.boolean)
      #+ FC.required "fulfils" requirementFulfils (described "The Work Unit criteria (W1, W2, …) it fulfils." (FC.list obligationIdSchema))

caseSchema :: FC.Fleece t => FC.Schema t AcceptanceCase
caseSchema =
  FC.object $
    FC.constructor AcceptanceCase
      #+ FC.required "id" caseId (described "A short id: A1, A2, …" obligationIdSchema)
      #+ FC.required "requirement" caseRequirement (described "The requirement it shows." obligationIdSchema)
      #+ FC.required "polarity" casePolarity (described "positive: the behavior happens; negative: what must be refused or must not happen." (FC.boundedEnum polarityText))
      #+ FC.required "text" caseText (described "The case: input or situation, and what is expected." FC.text)

checkSchema :: FC.Fleece t => FC.Schema t ContractCheck
checkSchema =
  FC.object $
    FC.constructor withOutputs
      #+ FC.required "name" checkName (described "A short name: letters, digits, spaces, dots, dashes or underscores." FC.text)
      #+ FC.required "command" checkCommand (described "The bash command." FC.text)
      #+ FC.required "covers" checkCovers (described "The acceptance cases this check shows." (FC.list obligationIdSchema))
      #+ FC.optional
        "fails_with"
        checkFailsWith
        ( described
            "Required for a check that shows a behavior change: text its output contains when it fails because the behavior is still missing, such as the failing test's name or its assertion message (not a general word like error or failed). Before the work, the check must fail with this text in its output."
            FC.text
        )
      #+ FC.optional
        "outputs"
        (\c -> if L.null (checkOutputs c) then Nothing else Just (checkOutputs c))
        ( described
            "What this check builds that a later check uses (a path, or a directory ending in /), such as a build directory. Everything else a check leaves is removed before the next check runs; the artifact is always kept."
            (FC.list FC.text)
        )
 where
  withOutputs name command covers failsWith outputs =
    ContractCheck name command covers failsWith (fromMaybe [] outputs)

testSchema :: FC.Fleece t => FC.Schema t ContractTest
testSchema =
  FC.object $
    FC.constructor ContractTest
      #+ FC.required "path" testPath (described "Relative to the repository root; letters, digits and . _ + @ - / only." FC.text)
      #+ FC.required "content" testContent (described "The whole file." FC.text)
      #+ FC.required "covers" testCovers (described "The acceptance cases this test encodes." (FC.list obligationIdSchema))

supersessionSchema :: FC.Fleece t => FC.Schema t Supersession
supersessionSchema =
  FC.object $
    FC.constructor Supersession
      #+ FC.required "obligation" supersededName (described "The id, check name, test path, \"scope\" or \"artifact\" changed." FC.text)
      #+ FC.required "justification" supersededJustification (described "Why, and why the Work Unit's intent is still met." FC.text)

{- | How a Contract revision is stored: the current shape, or a Contract
written before requirements and cases had ids (R2-B5), read as one with
numbered requirements and cases that fulfil nothing. Such a Contract binds
only the run it was written for.
-}
storedContractSchema :: FC.Fleece t => FC.Schema t Contract
storedContractSchema =
  FC.transformNamed (FC.unqualifiedName "StoredContract") Left (either id fromLegacy) (FC.eitherOf contractSchema legacySchema)

data Legacy
  = Legacy
  { legacySummary :: T.Text
  , legacyScope :: [T.Text]
  , legacyRequirements :: [T.Text]
  , legacyAcceptance :: [T.Text]
  , legacyTests :: [(T.Text, T.Text)]
  , legacyChecks :: [(T.Text, T.Text)]
  , legacyArtifact :: Maybe T.Text
  , legacyNotes :: T.Text
  }

fromLegacy :: Legacy -> Contract
fromLegacy legacy =
  Contract
    { contractSummary = legacySummary legacy
    , contractRequirements = [Requirement (numbered 'R' n) text False [] | (n, text) <- L.zip [1 :: Int ..] (legacyRequirements legacy)]
    , contractCases = [AcceptanceCase (numbered 'A' n) (numbered 'R' 1) Positive text | (n, text) <- L.zip [1 :: Int ..] (legacyAcceptance legacy)]
    , contractTests = [ContractTest path content [] | (path, content) <- legacyTests legacy]
    , contractChecks = [ContractCheck name command [] Nothing [] | (name, command) <- legacyChecks legacy]
    , contractScope = legacyScope legacy
    , contractArtifact = legacyArtifact legacy
    , contractNotes = legacyNotes legacy
    , contractSupersessions = []
    }
 where
  numbered :: Char -> Int -> ObligationId
  numbered c n = ObligationId (T.pack (c : show n))

legacySchema :: FC.Fleece t => FC.Schema t Legacy
legacySchema =
  FC.objectNamed (FC.unqualifiedName "LegacyContract") $
    FC.constructor Legacy
      #+ FC.required "summary" legacySummary FC.text
      #+ FC.required "scope" legacyScope (FC.list FC.text)
      #+ FC.required "requirements" legacyRequirements (FC.list FC.text)
      #+ FC.required "acceptance" legacyAcceptance (FC.list FC.text)
      #+ FC.required "tests" legacyTests (FC.list (pairSchema "LegacyTest" "path" "content"))
      #+ FC.required "checks" legacyChecks (FC.list (pairSchema "LegacyCheck" "name" "command"))
      #+ FC.optional "artifact" legacyArtifact FC.text
      #+ FC.required "notes" legacyNotes FC.text

pairSchema :: FC.Fleece t => String -> String -> String -> FC.Schema t (T.Text, T.Text)
pairSchema name first second =
  FC.objectNamed (FC.unqualifiedName name) $
    FC.constructor (,)
      #+ FC.required first fst FC.text
      #+ FC.required second snd FC.text

-- | How an Implementer attempt ended.
data ImplementerAnswer
  = ImplementerAnswer
  { implementerOutcome :: ImplementerOutcome
  , implementerSummary :: T.Text
  , implementerDetail :: T.Text
  }

implementerSchema :: FC.Fleece t => FC.Schema t ImplementerAnswer
implementerSchema =
  FC.describeSchema (T.pack "How this attempt ended. The Supervisor collects the workspace itself; this answer only says what happened.")
    . FC.object
    $ FC.constructor ImplementerAnswer
      #+ FC.required "outcome" implementerOutcome (described "candidate: the work is done and the checks pass in the workspace. implementation-problem: you could not make it work. contract-defect: a protected test or check is wrong (say exactly which and why). missing-prerequisite, scope-issue, decision-needed: a person must decide (say what)." (FC.boundedEnum implementerOutcomeText))
      #+ FC.required "summary" implementerSummary (described "What you did, in a few sentences." FC.text)
      #+ FC.required "detail" implementerDetail (described "For anything but candidate: the problem, the defect or the question, precisely." FC.text)

data Severity
  = Blocking
  | Advice
  deriving (Bounded, Enum, Eq)

severityText :: Severity -> T.Text
severityText severity =
  T.pack $
    case severity of
      Blocking -> "blocking"
      Advice -> "advice"

data Finding
  = Finding
  { findingSeverity :: Severity
  , findingPath :: Maybe T.Text
  , findingDetail :: T.Text
  }

data ReviewerAnswer
  = ReviewerAnswer
  { reviewerVerdict :: ReviewVerdict
  , reviewerSummary :: T.Text
  , reviewerFindings :: [Finding]
  , reviewerRulings :: Maybe [Ruling]
  }

reviewerSchema :: FC.Fleece t => FC.Schema t ReviewerAnswer
reviewerSchema =
  FC.describeSchema (T.pack "Your independent review of the candidate against the Contract.")
    . FC.object
    $ FC.constructor ReviewerAnswer
      #+ FC.required "verdict" reviewerVerdict (described "accept only if the candidate is correct, meets every requirement, has meaningful tests, stays in scope and is simple, and every refinement of the Contract keeps the Work Unit's intent; otherwise changes." (FC.boundedEnum reviewVerdictText))
      #+ FC.required "summary" reviewerSummary (described "Your assessment in a few sentences." FC.text)
      #+ FC.required "findings" reviewerFindings (described "Actionable findings; any blocking finding means changes." (FC.list findingSchema))
      #+ FC.optional "refinements" reviewerRulings (described "One ruling for each numbered refinement of the Contract you were given (none if there are none)." (FC.list rulingSchema))

rulingSchema :: FC.Fleece t => FC.Schema t Ruling
rulingSchema =
  FC.object $
    FC.constructor Ruling
      #+ FC.required "refinement" rulingNumber (described "The refinement's number." FC.integer)
      #+ FC.required "upheld" rulingUpheld (described "true if the refined Contract still holds the Work Unit to its intent; false if it lets the work do less or something else (a person then decides)." FC.boolean)
      #+ FC.required "reason" rulingReason (described "Why, in a sentence or two." FC.text)

findingSchema :: FC.Fleece t => FC.Schema t Finding
findingSchema =
  FC.object $
    FC.constructor Finding
      #+ FC.required "severity" findingSeverity (FC.boundedEnum severityText)
      #+ FC.optional "path" findingPath FC.text
      #+ FC.required "detail" findingDetail FC.text

described :: String -> FC.Schema t a -> FC.Schema t a
described text =
  FC.describeSchema (T.pack text)
