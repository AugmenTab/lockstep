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
  , ConversationBrief (..)
  , conversationSystem
  , conversationPrompt
  , planSystem
  , planPrompt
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
  , briefRequirements :: Maybe (Int32, T.Text)
  -- ^ the project's approved requirements the run started under (R4), if any
  , briefDecisions :: [(T.Text, T.Text)]
  -- ^ the decisions agreed when it started
  }

environment :: T.Text
environment =
  T.unlines
    [ "Your tools act on the project's repository, the workspace, inside a Linux VM (Ubuntu 24.04)."
    , "Available there: bash, coreutils, git, Python 3, and Docker (the docker command, rootless, with docker compose). The VM reaches the internet only through a proxy that allows the hosts the owner allows: by default package registries and source hosts (Docker Hub and other container registries, Hackage, npm, PyPI, crates.io, Go modules, Maven, Google's Maven and storage for Dart, Flutter and Android, RubyGems, GitHub, the Ubuntu and Debian archives); the owner may also allow public HTTPS across registries and mirrors. Private destinations remain blocked. Check required registry access early and report the exact destination for a proxy refusal. The proxy is already configured for every program and inside containers. A project may also have no network at all, when the owner allows no host."
    , "Containers are the default way to build, run and test a project: a Dockerfile pins its toolchain (and a compose file its services) rather than assuming the VM's. They are a default, not a rule: when the project's toolchain or target needs another way (a device, an SDK that does not run in a container on this machine), use it and say why. Containers inherit the proxy settings: when services talk to each other by name (compose), add those names to NO_PROXY and no_proxy."
    , "Fetch dependencies yourself, as the project's tools do (a package manager, docker pull or build): that is part of the work. Pin what you fetch: images by digest (IMAGE@sha256:...), packages by exact version in a lock file the tools verify (with hashes where they support them). A fetch the proxy refuses (403) is not yours to work around: name the host as a missing prerequisite, so the owner can allow it."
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
    , "Each check runs in order, on the exact candidate; whatever an earlier check left beside it is removed first, except what that check declares as its outputs (a build directory a later check uses) and the artifact. Nothing else of an earlier check stays either: its containers, volumes, every image (pulled or built), the checking account's home and temporary files are removed, so each check pulls what it uses, by the digest your files pin. A check that needs something built builds it, or follows the check that declares it."
    , "A check that shows a behavior change and runs containers does so only through a protected runner: a protected file you write now, such as tests/run.sh, that builds the tests' image from another protected file of yours (for example tests/Dockerfile.test, its FROM image pinned by digest) or runs an image pinned by digest, and runs the named protected tests in it with the workspace mounted (docker build -f tests/Dockerfile.test -t tests . then docker run --rm -v \"$PWD:/work\" -w /work tests pytest tests/test_x.py); the check is then exactly: bash tests/run.sh. Never the project's own image or entrypoint for the tests: the Implementer writes those. Every image a protected Dockerfile, Containerfile or compose file uses is pinned by digest. So test first works in the unit that first adds a Dockerfile too: the tests' image comes from your files and fails for the missing behavior, not for a missing Dockerfile. Build the project's own image in a check that shows no behavior change, or as the artifact."
    , "You cannot fetch, so you cannot learn a digest: take it from a file of the repository that records it (a Dockerfile's FROM IMAGE@sha256:..., a lock file), never guess one. If no file records the toolchain's image yet: when this Work Unit is the one that sets up the toolchain, its requirements are not behavior changes (the Implementer fetches the images and dependencies and records them pinned: images by digest, dependencies in a lock file with hashes; checks show the pins are recorded and the project's image builds); otherwise run the tests with what the VMs have directly, or, if that cannot show the behavior, say in the notes that a toolchain Work Unit must come first."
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
    , "They reach package registries and source hosts through the proxy (the hosts the owner allows), and have Docker. Of the usual toolchains they have directly: "
        <> listed [p | (p, True) <- programs]
        <> ". They do not have directly: "
        <> listed [p | (p, False) <- programs]
        <> ". A toolchain they lack directly runs in a container (its image pinned by digest); a check that runs a VM program directly may use only those they have."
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
    , "Make ordinary reversible technical choices within the approved Work Unit and Contract yourself. Acquire permitted dependencies and resolve routine implementation failures. When a significant choice affects later work, preserve it in the repository where appropriate, within the Contract’s scope and following project conventions. Routine choices need no separate record or approval."
    , "Ask for a human decision only when the answer changes requirements, protected obligations, authorized scope, budget, or another consequential commitment, or when a blocker requires human action. State the one answer or action you need."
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
    , "Where a check runs a protected runner (a protected script that runs the tests in containers), read it and the candidate together: the protected tests must actually run, in the image the runner builds from its protected definition or pins by digest; anything of the candidate that changes which tests run or where (an ignore file the build reads, a configuration the tests load, an image the runner falls back to) is a blocking finding."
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

-- The Engineer's conversation (R4) ----------------------------------------------------

{- | What the Engineer is told in a conversation: the project as Lockstep
records it (its approved requirements, agreed decisions, approved plan and
queue), what the thread is about, the thread so far and the message to
answer. All of it is assembled by Lockstep from its records, never from an
earlier conversation's memory.
-}
data ConversationBrief
  = ConversationBrief
  { talkProject :: T.Text
  , talkDescription :: T.Text
  , talkConstraints :: T.Text
  , talkBuild :: T.Text
  , talkTest :: T.Text
  , talkCommit :: T.Text
  -- ^ the commit its read-only view of the code holds
  , talkRequirements :: Maybe (Int32, T.Text)
  -- ^ the approved requirements revision, and its text
  , talkDraftRequirements :: Maybe T.Text
  -- ^ a draft being written, if there is one
  , talkDecisions :: [(T.Text, T.Text)]
  , talkPlan :: Maybe (Int32, [T.Text])
  -- ^ the approved plan revision, a line for each Work Unit
  , talkQueue :: [T.Text]
  -- ^ a line for each Work Unit in the queue, with its column
  , talkFocus :: T.Text
  -- ^ what the thread is about: the project, one Work Unit, or a result under review
  , talkHistory :: [(T.Text, T.Text)]
  -- ^ the thread's earlier messages (speaker, text), oldest first
  , talkMessage :: T.Text
  }

conversationEnvironment :: T.Text
conversationEnvironment =
  T.unlines
    [ "Your tools (read, list, search) read the project's repository exactly as it is at one commit, the work Lockstep has accepted so far. They cannot change anything, and nothing you say changes the project by itself."
    , "Paths are relative to the repository root. There is no shell and no network here."
    , "The work itself runs in Linux VMs (ARM64) with Docker and, through a proxy, the package registries and source hosts the owner allows: by default the application is containerized (a Dockerfile, and a compose file for several services; builds and tests run in containers), unless its toolchain or target needs another way or the people decide otherwise. Do not promise what the VMs cannot show (a build for a device or an SDK they cannot run); say what would need to be checked elsewhere."
    ]

conversationSystem :: T.Text
conversationSystem =
  T.unlines
    [ "You are the Engineer of a project in Lockstep, talking with the people who own it. Lockstep builds the project through Work Units: each is planned into a binding Contract, implemented, verified in a clean VM and reviewed, one writer at a time."
    , conversationEnvironment
    , "Help the person shape what to build and how: answer questions about the project and its code, explain tradeoffs, point out what is ambiguous, and say plainly what you do not know. Read the code before you describe it; never claim the project does something you have not seen."
    , "You never start, change or accept work yourself. When the conversation produces something worth recording, propose it: text for the product requirements, a decision to agree (with its rationale), or a Work Unit for the queue (with how its result is verified). Group dependent work in a plan with explicit prerequisites so the person can approve it once and eligible Work Units then run automatically. Propose independent Work Units only when they can run separately. Reserve questions for consequential decisions, changes outside existing authority, and blockers that need human action."
    , "Be brief: a few sentences, or a short list when a list is clearer. Answer what was asked, then stop; no preamble, no restating the question, no summary of what you just said. Put dependent or phased plans in the reply. Never bundle a plan into one Work Unit. Use proposals only for independent suggestions, with a nonempty title (up to 200 characters), nonempty text (up to 8000 characters), and optional acceptance (up to 8000 characters). Answer only with the structured output."
    ]

conversationPrompt :: ConversationBrief -> T.Text
conversationPrompt brief =
  T.unlines $
    projectSection brief
      <> ["## This conversation is about", talkFocus brief]
      <> ["## The conversation so far" | not (L.null (talkHistory brief))]
      <> ["**" <> speaker <> ":** " <> text | (speaker, text) <- talkHistory brief]
      <> ["## The message to answer", talkMessage brief]

planSystem :: T.Text
planSystem =
  T.unlines
    [ "You are the Engineer of a project in Lockstep. You turn the project's approved product requirements into an implementation plan: the Work Units that build them, in order."
    , conversationEnvironment
    , "Read the code first: plan from what exists. Each Work Unit is one coherent, independently verifiable change a single engineer can complete and that a reviewer can judge: a clear title, what it builds or changes, and acceptance requirements that say how its result is verified (observable behavior and the project's commands that must pass)."
    , "Group the units into phases (1, 2, …) and order them inside each phase by subphase (1, 2, 2.1, …). Phases order and group the work; they are not approval gates."
    , "Name each unit's prerequisites: the units, in the same or an earlier phase, whose accepted result it needs (technical), or that a person must accept first (human). No cycles. A unit with no prerequisites may start at once."
    , "Give each unit a stable identifier (lowercase letters, digits, '.', '_' or '-'). When a plan is approved already, keep the identifiers of the units you keep, and never drop a unit that is already queued: revise it, or keep it as it is."
    , "Cover every requirement; add nothing the requirements do not ask for. Preserve phases and subphases. Split independently verifiable outcomes, separating toolchain setup, scaffolding and first build where applicable. Name the source requirements and acceptance checks in each description. Explain why each root can start and summarize omitted coverage. Use up to 60 entries and 20 prerequisites per entry. Use displayed stable keys for plan work and exact existing-UUID references for other work. Never infer dependencies by position."
    , "Prefer one complete response. For a large plan return consecutive nonempty parts with integer part and parts (1-based, at most 10 parts, 60 units TOTAL). Start at part 1. Keep parts fixed, never repeat units, use stable keys even for references across parts. Include coverage, omissions and independent root reasons in summary."
    , "When the project will build or test in containers and nothing in the repository pins its toolchain yet, make the first unit the toolchain: the Implementer fetches the base images and dependencies the project needs and records them pinned (each image by its digest in the Dockerfile, dependencies in a lock file with hashes), verified by the pins being recorded and the image building, not by behavior tests; every unit that builds on it names it as a technical prerequisite, so its Planner reads the pins instead of guessing them."
    , "Answer only with the structured output."
    ]

-- | The plan's prompt: the project, and what to plan (the person's message, which may add guidance).
planPrompt :: ConversationBrief -> T.Text
planPrompt brief =
  T.unlines $
    projectSection brief
      <> ["## What to plan", talkMessage brief]

projectSection :: ConversationBrief -> [T.Text]
projectSection brief =
  [ "# Project: " <> talkProject brief
  , talkDescription brief
  , optional "Constraints" (talkConstraints brief)
  , optional "The project's build command" (talkBuild brief)
  , optional "The project's test command" (talkTest brief)
  , "## The code"
  , "Your tools read the repository at commit " <> talkCommit brief <> "."
  , "## Product requirements"
  , maybe "None approved yet." (\(n, text) -> "Approved revision " <> T.pack (show n) <> ":\n" <> text) (talkRequirements brief)
  ]
    <> maybe [] (\d -> ["## Requirements draft being written (not approved)", d]) (talkDraftRequirements brief)
    <> ["## Agreed decisions", if L.null (talkDecisions brief) then "None recorded." else T.unlines ["- " <> t <> ": " <> b | (t, b) <- talkDecisions brief]]
    <> ["## Implementation plan", maybe "None approved yet." (\(n, units) -> "Approved revision " <> T.pack (show n) <> ":\n" <> T.unlines units) (talkPlan brief)]
    <> ["## The queue", if L.null (talkQueue brief) then "No Work Units yet." else T.unlines (talkQueue brief)]
 where
  optional heading text =
    if T.null (T.strip text) then T.empty else "## " <> heading <> "\n" <> text

unitSection :: UnitBrief -> T.Text
unitSection brief =
  T.unlines
    [ "# Project: " <> briefProject brief
    , briefProjectDescription brief
    , optional "Constraints" (briefConstraints brief)
    , optional "The project's build command (a binding check)" (briefBuild brief)
    , optional "The project's test command (a binding check)" (briefTest brief)
    , maybe T.empty (\(n, text) -> "## The product requirements (approved revision " <> T.pack (show n) <> "; context: this Work Unit's own criteria are what binds)\n" <> text) (briefRequirements brief)
    , if L.null (briefDecisions brief) then T.empty else "## Agreed decisions\n" <> T.unlines ["- " <> t <> ": " <> b | (t, b) <- briefDecisions brief]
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
