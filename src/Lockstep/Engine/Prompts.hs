{-# LANGUAGE OverloadedStrings #-}

{- | What each role of the Engineer is told. The role's answer is shaped by
its schema ("Lockstep.Data.Roles"); these say what the work is and how the
Supervisor will judge it.
-}
module Lockstep.Engine.Prompts
  ( UnitBrief (..)
  , plannerSystem
  , plannerPrompt
  , implementerSystem
  , implementerPrompt
  , reviewerSystem
  , reviewerPrompt
  , renderContract
  ) where

import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Data.Roles (Contract (..))
import Lockstep.Kernel.Engineering
  ( AcceptanceCase (..)
  , ContractCheck (..)
  , ContractTest (..)
  , ObligationId
  , Requirement (..)
  , Supersession (..)
  , obligationIdText
  , polarityText
  )

-- | The Work Unit and the project, as every role sees them (as the run was started on them).
data UnitBrief
  = UnitBrief
  { briefProject :: T.Text
  , briefProjectDescription :: T.Text
  , briefConstraints :: T.Text
  , briefBuild :: T.Text
  , briefTest :: T.Text
  , briefTitle :: T.Text
  , briefDescription :: T.Text
  , briefCriteria :: [(ObligationId, T.Text)]
  }

environment :: T.Text
environment =
  T.unlines
    [ "Your tools act on the project's repository, the workspace, inside a Linux VM (Ubuntu 24.04) with no network access."
    , "Available there: bash, coreutils, git, Python 3 with its standard library. Nothing can be downloaded or installed, so the work must use only what is available."
    , "Paths are relative to the repository root."
    ]

plannerSystem :: T.Text
plannerSystem =
  T.unlines
    [ "You are the Planner of a Lockstep Engineer. You turn one Work Unit into a binding Contract that a separate Implementer will fulfil and that the Supervisor will verify independently."
    , environment
    , "The workspace holds exactly the project as accepted so far (everything earlier Work Units added, and the code that was there before), nothing else. Read it first (list, read, search). You cannot change files or run commands."
    , "The Contract must be precise and minimal: only what this Work Unit asks for, consistent with the existing code and its conventions."
    , "Name each requirement (R1, …) and say which of the Work Unit's criteria (W1, …) it fulfils; together they must fulfil every criterion. Mark a requirement as a behavior change when it changes what the project does."
    , "Give acceptance cases (A1, …) for each requirement. A behavior change needs a positive case (it does what is asked) and a negative case (what it must refuse or must not do)."
    , "Write the protected tests now: complete test files that encode the cases. A behavior change needs at least one. The Implementer may not change them."
    , "Give verification commands (checks) that run those tests and any other necessary verification from the repository root, each naming the cases it shows; every case must be shown by a check. A check must be able to fail: never `true`, `|| true` or the like."
    , "Test first: before the Contract binds, the Supervisor runs the checks that show a behavior change on the project as it is now with your tests added. Each must fail there, and fail because the behavior is missing: give each such check fails_with, text its output contains in that failure (the failing test's name or assertion message). A check that passes before the work shows nothing, and one that fails otherwise (it does not build, a tool is missing, the test errors before it asserts) does not show the behavior is missing: either way the Contract is refused."
    , "Each check runs in order, on the exact candidate; whatever an earlier check left beside it is removed first, except what that check declares as its outputs (a build directory a later check uses) and the artifact. A check that needs something built builds it, or follows the check that declares it."
    , "The project's own build and test commands, if it has any, are added as binding checks by the Supervisor; do not repeat them."
    , "Name the scope: the files and directories the Implementer may change. A candidate that changes anything else is refused."
    , "If the work produces something a person would try (a program, a package), name it as the artifact and make a check build it. Keep build outputs out of version control (a .gitignore in scope)."
    , "Answer only with the structured output."
    ]

{- | The Work Unit; when revising, the Contract in force, why it must change
(the Implementer's evidence of a defect, or a person's answer) and the rules
of a revision.
-}

{- | The Planner's prompt: the Work Unit, which of the usual toolchains the
VMs have (measured in the project's VM; the checks may only use what is
there), and the Contract in force with why it must be revised, if any.
-}
plannerPrompt :: UnitBrief -> [(T.Text, Bool)] -> Maybe Contract -> T.Text -> T.Text
plannerPrompt brief programs previous feedback =
  T.unlines $
    [ unitSection brief
    , "## The VMs"
    , "They have no network: nothing can be installed or downloaded while the work is done. Of the usual toolchains they have: "
        <> listed [p | (p, True) <- programs]
        <> ". They do not have: "
        <> listed [p | (p, False) <- programs]
        <> ". Every check, and the protected tests, must run with what they have."
    ]
      <> case previous of
        Nothing -> ["## Feedback" | not (T.null feedback)] <> [feedback | not (T.null feedback)]
        Just contract ->
          [ "## The Contract in force"
          , renderContract contract
          , "## Why it must be revised (the evidence)"
          , feedback
          , "## How to revise it"
          , "Write the whole revised Contract. Adding obligations is free. For every obligation you change or remove (a requirement or case by id, a check by name, a protected test by path, the scope, the artifact) add a supersession saying why the Work Unit's intent is still met."
          , "Changing how an obligation is met (wording, a command, a test's content, a narrower scope) binds, and the Reviewer scrutinizes each change. Removing an obligation, changing what a case shows, making a behavior change a non-behavior one or widening the scope needs a person's approval: the run waits for it."
          ]

-- | Names joined for a sentence, or "none".
listed :: [T.Text] -> T.Text
listed names =
  if L.null names then "none" else T.intercalate ", " names

implementerSystem :: T.Text
implementerSystem =
  T.unlines
    [ "You are the Implementer of a Lockstep Engineer. You make the change the Contract describes in the workspace, using your tools."
    , environment
    , "The protected test files are already in the workspace. Do not change, move or delete them: a candidate that does is refused."
    , "Change only what is in the Contract's scope: a candidate that changes any other file is refused."
    , "Run the Contract's checks yourself (exec) and make them pass before you answer candidate. Do not commit: Lockstep collects the workspace itself, and verifies it again in a clean VM."
    , "Keep generated files (build outputs, caches) out of version control with .gitignore."
    , "If you cannot do the work, say exactly why: implementation-problem if it is yours to solve but you could not; contract-defect if a protected test or check is wrong (name it and explain); missing-prerequisite, scope-issue or decision-needed if a person must act."
    , "Answer only with the structured output."
    ]

implementerPrompt :: UnitBrief -> Contract -> Int -> T.Text -> T.Text
implementerPrompt brief contract attempt feedback =
  T.unlines $
    [ unitSection brief
    , "## The Contract"
    , renderContract contract
    , "## Attempt " <> T.pack (show attempt)
    ]
      <> if T.null feedback
        then ["The workspace holds the project as accepted so far, with the protected tests added."]
        else ["Your workspace still holds the previous attempt. What happened to it:", feedback]

reviewerSystem :: T.Text
reviewerSystem =
  T.unlines
    [ "You are the independent Reviewer of a Lockstep Engineer. You did not write this change. You decide whether it may be accepted."
    , environment
    , "The workspace holds exactly the candidate, in a clean VM, after the Contract's checks ran there (their results are below). You can read, list and search; you cannot change files or run commands."
    , "Accept only if the candidate is correct, meets every requirement and acceptance case of the Contract, has meaningful tests (the test-first run below shows they failed before the work), stays in scope and is simple."
    , "If the Contract was refined, judge each refinement: does the Contract still ask for what the Work Unit asks? A refinement that weakens a test or check, or drops intent, is a blocking finding."
    , "Look at the generated files too: a file the checks produced must not change what the checks show (for example a new test configuration that skips tests)."
    , "Otherwise ask for changes with precise, actionable findings."
    , "Answer only with the structured output."
    ]

reviewerPrompt :: UnitBrief -> Contract -> [T.Text] -> T.Text -> T.Text -> T.Text -> T.Text -> T.Text
reviewerPrompt brief contract refinements redRun diff checks outputs =
  T.unlines
    [ unitSection brief
    , "## The Contract"
    , renderContract contract
    , "## Refinements of the Contract to scrutinize"
    , if L.null refinements
        then "none"
        else
          T.unlines $
            "Rule on each by its number in refinements: upheld only if the refined Contract still holds the Work Unit to its intent. They bind only if you uphold every one; one you do not uphold goes to a person."
              : [T.pack (show n) <> ". " <> r | (n, r) <- L.zip [1 :: Int ..] refinements]
    , "## Test first: the behavior checks on the project before the work (each had to fail)"
    , if T.null redRun then "no behavior checks" else redRun
    , "## The change (git diff from the accepted project)"
    , diff
    , "## Independent checks (all passed)"
    , checks
    , "## Generated files left by the checks (not part of the candidate, never committed)"
    , if T.null outputs then "none" else outputs
    ]

unitSection :: UnitBrief -> T.Text
unitSection brief =
  T.unlines
    [ "# Project: " <> briefProject brief
    , briefProjectDescription brief
    , optional "Constraints" (briefConstraints brief)
    , optional "The project's build command (a binding check)" (briefBuild brief)
    , optional "The project's test command (a binding check)" (briefTest brief)
    , "# Work Unit: " <> briefTitle brief
    , briefDescription brief
    , "## Criteria"
    , T.unlines [obligationIdText w <> ": " <> text | (w, text) <- briefCriteria brief]
    ]
 where
  optional heading text =
    if T.null (T.strip text) then T.empty else "## " <> heading <> "\n" <> text

renderContract :: Contract -> T.Text
renderContract contract =
  T.unlines $
    [ contractSummary contract
    , "Requirements:"
    ]
      <> [ "- " <> obligationIdText (requirementId r) <> (if requirementBehavior r then " (behavior)" else "") <> " fulfils " <> ids (requirementFulfils r) <> ": " <> requirementText r
         | r <- contractRequirements contract
         ]
      <> ["Acceptance cases:"]
      <> ["- " <> obligationIdText (caseId c) <> " (" <> polarityText (casePolarity c) <> ", " <> obligationIdText (caseRequirement c) <> "): " <> caseText c | c <- contractCases contract]
      <> ["Scope:"]
      <> fmap ("- " <>) (contractScope contract)
      <> ["Checks (each must exit 0):"]
      <> [ "- "
             <> checkName c
             <> " (shows "
             <> ids (checkCovers c)
             <> "): "
             <> checkCommand c
             <> maybe "" (\f -> " [before the work it fails with: " <> f <> "]") (checkFailsWith c)
             <> (if L.null (checkOutputs c) then "" else " [builds for later checks: " <> T.intercalate ", " (checkOutputs c) <> "]")
         | c <- contractChecks contract
         ]
      <> ["Protected tests:"]
      <> L.concat [["### " <> testPath t <> " (encodes " <> ids (testCovers t) <> ")", "```", testContent t, "```"] | t <- contractTests contract]
      <> maybe [] (\a -> ["Artifact: " <> a]) (contractArtifact contract)
      <> ["Supersessions:" | not (L.null (contractSupersessions contract))]
      <> ["- " <> supersededName s <> ": " <> supersededJustification s | s <- contractSupersessions contract]
      <> ["Notes:", contractNotes contract]
 where
  ids xs = if L.null xs then "none" else T.intercalate ", " (fmap obligationIdText xs)
