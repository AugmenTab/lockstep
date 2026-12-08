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

import Lockstep.Data.Roles (CheckSpec (..), Contract (..), TestSpec (..))

-- | The Work Unit and the project, as every role sees them.
data UnitBrief
  = UnitBrief
  { briefProject :: T.Text
  , briefProjectDescription :: T.Text
  , briefConstraints :: T.Text
  , briefBuild :: T.Text
  , briefTest :: T.Text
  , briefTitle :: T.Text
  , briefDescription :: T.Text
  , briefAcceptance :: T.Text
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
    , "Read the repository first (list, read, search; exec for read-only commands). You cannot change files."
    , "The Contract must be precise and minimal: only what this Work Unit asks for, consistent with the existing code and its conventions."
    , "Write the protected tests now: complete test files that encode every requirement and acceptance criterion, including negative cases (invalid input, errors). They must fail before the work is done and pass after it. The Implementer may not change them."
    , "Give verification commands (checks) that run those tests and any other necessary verification from the repository root, and exit 0 only when the work is right. They run as an unprivileged user in a fresh VM holding exactly the candidate."
    , "If the work produces something a person would try (a program, a package), name it as the artifact and make a check build it. Keep build outputs out of version control (a .gitignore)."
    , "Answer only with the structured output."
    ]

plannerPrompt :: UnitBrief -> Maybe Contract -> T.Text -> T.Text
plannerPrompt brief previous feedback =
  T.unlines $
    [unitSection brief]
      <> case previous of
        Nothing -> []
        Just contract ->
          [ "## The Contract in force"
          , renderContract contract
          , "## Why it must be revised"
          , feedback
          , "Revise it. Keep every check (by name) and every protected test (by path) of the Contract in force; you may change how one is done, and add others, but never drop one."
          ]
      <> ["## Feedback" | isFirst, not (T.null feedback)]
      <> [feedback | isFirst, not (T.null feedback)]
 where
  isFirst = case previous of
    Nothing -> True
    Just _ -> False

implementerSystem :: T.Text
implementerSystem =
  T.unlines
    [ "You are the Implementer of a Lockstep Engineer. You make the change the Contract describes in the workspace, using your tools."
    , environment
    , "The protected test files are already in the workspace. Do not change, move or delete them: a candidate that does is refused."
    , "Run the Contract's checks yourself (exec) and make them pass before you answer candidate. Do not commit: Lockstep collects the workspace itself, and verifies it again in a clean VM."
    , "Stay within the Contract's scope. Keep generated files (build outputs, caches) out of version control with .gitignore."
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
    , "The workspace holds exactly the candidate, in a clean VM, after the Contract's checks ran there (their results are below). You can read the files and run commands (exec), for example the program itself, but your changes are never kept."
    , "Accept only if the candidate is correct, meets every requirement and acceptance criterion of the Contract, has meaningful tests, stays in scope and is simple. Otherwise ask for changes with precise, actionable findings."
    , "Answer only with the structured output."
    ]

reviewerPrompt :: UnitBrief -> Contract -> T.Text -> T.Text -> T.Text -> T.Text
reviewerPrompt brief contract diff checks outputs =
  T.unlines
    [ unitSection brief
    , "## The Contract"
    , renderContract contract
    , "## The change (git diff from the accepted project)"
    , diff
    , "## Independent checks (all passed)"
    , checks
    , "## Generated files left by the checks (ignored by Git, never committed)"
    , if T.null outputs then "none" else outputs
    ]

unitSection :: UnitBrief -> T.Text
unitSection brief =
  T.unlines
    [ "# Project: " <> briefProject brief
    , briefProjectDescription brief
    , optional "Constraints" (briefConstraints brief)
    , optional "The project's build command" (briefBuild brief)
    , optional "The project's test command" (briefTest brief)
    , "# Work Unit: " <> briefTitle brief
    , briefDescription brief
    , optional "Acceptance criteria" (briefAcceptance brief)
    ]
 where
  optional heading text =
    if T.null (T.strip text) then T.empty else "## " <> heading <> "\n" <> text

renderContract :: Contract -> T.Text
renderContract contract =
  T.unlines $
    [ contractSummary contract
    , "Scope:"
    ]
      <> bullets (contractScope contract)
      <> ["Requirements:"]
      <> bullets (contractRequirements contract)
      <> ["Acceptance:"]
      <> bullets (contractAcceptance contract)
      <> ["Checks (each must exit 0):"]
      <> ["- " <> checkSpecName c <> ": " <> checkSpecCommand c | c <- contractCheckList contract]
      <> ["Protected tests:"]
      <> L.concat [["### " <> testSpecPath t, "```", testSpecContent t, "```"] | t <- contractTestFiles contract]
      <> maybe [] (\a -> ["Artifact: " <> a]) (contractArtifact contract)
      <> ["Notes:", contractNotes contract]
 where
  bullets = fmap ("- " <>)
