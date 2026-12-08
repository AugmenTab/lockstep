{- | The structured answers of the Engineer's roles, each with one Fleece
schema. The same schema decodes the answer ("Fleece.Aeson"), stores it
('Lockstep.Data.Fleece.fleeceField') and is given to the provider as the shape
the answer must take ('Lockstep.Data.JsonSchema.jsonSchema').
-}
module Lockstep.Data.Roles
  ( Contract (..)
  , contractSchema
  , contractChecks
  , contractTests
  , CheckSpec (..)
  , TestSpec (..)
  , ImplementerAnswer (..)
  , implementerSchema
  , ReviewerAnswer (..)
  , reviewerSchema
  , Finding (..)
  , Severity (..)
  , severityText
  ) where

import Data.Text qualified as T
import Fleece.Core ((#+))
import Fleece.Core qualified as FC
import Flipstone.Prelude

import Lockstep.Kernel.Engineering
  ( ContractCheck (..)
  , ContractTest (..)
  , ImplementerOutcome
  , ReviewVerdict
  , implementerOutcomeText
  , reviewVerdictText
  )

-- | The Planner's answer, and once accepted by the Supervisor, a binding Contract revision.
data Contract
  = Contract
  { contractSummary :: T.Text
  , contractScope :: [T.Text]
  , contractRequirements :: [T.Text]
  , contractAcceptance :: [T.Text]
  , contractTestFiles :: [TestSpec]
  , contractCheckList :: [CheckSpec]
  , contractArtifact :: Maybe T.Text
  , contractNotes :: T.Text
  }

data CheckSpec
  = CheckSpec
  { checkSpecName :: T.Text
  , checkSpecCommand :: T.Text
  }

data TestSpec
  = TestSpec
  { testSpecPath :: T.Text
  , testSpecContent :: T.Text
  }

contractChecks :: Contract -> [ContractCheck]
contractChecks contract =
  [ContractCheck (checkSpecName c) (checkSpecCommand c) | c <- contractCheckList contract]

contractTests :: Contract -> [ContractTest]
contractTests contract =
  [ContractTest (testSpecPath t) (testSpecContent t) | t <- contractTestFiles contract]

contractSchema :: FC.Fleece t => FC.Schema t Contract
contractSchema =
  FC.describeSchema (T.pack "The binding Contract for this Work Unit. Every check runs, as written, in a clean Linux VM against the exact candidate; the work is accepted only if every check exits 0.")
    . FC.object
    $ FC.constructor Contract
      #+ FC.required "summary" contractSummary (described "What will be built, in two or three sentences." FC.text)
      #+ FC.required "scope" contractScope (described "The files and areas the Implementer may change." (FC.list FC.text))
      #+ FC.required "requirements" contractRequirements (described "What the result must do: every requirement of the Work Unit, made precise." (FC.list FC.text))
      #+ FC.required "acceptance" contractAcceptance (described "The cases that show it works, including negative cases (invalid input, errors)." (FC.list FC.text))
      #+ FC.required "tests" contractTestFiles (described "Test files written now, before implementation; the Implementer may not change them." (FC.list testSchema))
      #+ FC.required "checks" contractCheckList (described "Verification commands, run in the repository root with bash; at least one. They must exercise the tests." (FC.list checkSchema))
      #+ FC.optional "artifact" contractArtifact (described "A file one of the checks builds that a person can download and try, as a path relative to the repository root." FC.text)
      #+ FC.required "notes" contractNotes (described "Anything the Implementer must know: conventions, constraints, decisions." FC.text)

checkSchema :: FC.Fleece t => FC.Schema t CheckSpec
checkSchema =
  FC.object $
    FC.constructor CheckSpec
      #+ FC.required "name" checkSpecName (described "A short name: letters, digits, spaces, dots, dashes or underscores." FC.text)
      #+ FC.required "command" checkSpecCommand (described "The bash command." FC.text)

testSchema :: FC.Fleece t => FC.Schema t TestSpec
testSchema =
  FC.object $
    FC.constructor TestSpec
      #+ FC.required "path" testSpecPath (described "Relative to the repository root; letters, digits and . _ + @ - / only." FC.text)
      #+ FC.required "content" testSpecContent (described "The whole file." FC.text)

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
  }

reviewerSchema :: FC.Fleece t => FC.Schema t ReviewerAnswer
reviewerSchema =
  FC.describeSchema (T.pack "Your independent review of the candidate against the Contract.")
    . FC.object
    $ FC.constructor ReviewerAnswer
      #+ FC.required "verdict" reviewerVerdict (described "accept only if the candidate is correct, meets every requirement, has meaningful tests, stays in scope and is simple; otherwise changes." (FC.boundedEnum reviewVerdictText))
      #+ FC.required "summary" reviewerSummary (described "Your assessment in a few sentences." FC.text)
      #+ FC.required "findings" reviewerFindings (described "Actionable findings; any blocking finding means changes." (FC.list findingSchema))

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
