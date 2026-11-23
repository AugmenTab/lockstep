# Caesura (P6.12) — inputs and budget readiness (Update 5 §7)

- Status: **prepared; nothing run.** No provider call, no Caesura project, no push or deploy. Builds on
  `P6-U4/caesura-launch.md` (import contract, checklist and workload candidate unchanged except below).

## Product inputs (owner-supplied; not Phase 6 defects; not fabricated)

| Input | Status |
|---|---|
| Approved Caesura PRD | MISSING |
| Approved architecture / constraints | MISSING |
| Repository and Git basis | MISSING |
| First milestone | MISSING |
| Workload candidate | 3–6 genuinely dependent Work Units (one chain of ≥ 3), pending the PRD |

## Provider budget: what is and is not enforced

The U4 "4,000,000 tokens (≤ 1,000,000 per unit)" was a proposal. **It is not an enforceable spending cap and must
not be described as one.** Facts from the code:

- A plan envelope's `token-budget` cannot be used: Lockstep does not record usage for it, so a plan with a budget
  dispatches nothing (`UsageNotKnown`, fail closed; `Lockstep.Application.Dispatch`).
- The usage that is recorded (per role run, from the provider's answer) does not cover every provider invocation:
  Planner drafting and clarification runs are outside it.

So D6-GATE must choose **option 2** (unless a complete enforceable usage budget is built first — option 1, not built):

| Limit | Enforced by | Value |
|---|---|---|
| Units in the plan | plan validation (`max-units`) | 6 |
| Implementer attempts per unit | engine (`maxAttempts`) | 2 |
| Corrections per attempt | engine (`maxCorrections`) | 2 |
| Output tokens per provider request | helper (`CLAUDE_CODE_MAX_OUTPUT_TOKENS`, provider config) | the configured value |
| Wall clock per role run | helper (`runner_limits`; capsule command limit) | 600 s read-only, 1200 s writing; capsule command limit 1800–7200 s by profile |
| Whole trial wall clock | **operator procedure only** (stop the service) | 8 h proposed |
| Aggregate tokens for the trial | **not enforced** | advisory only; watched in the usage records, which miss drafting/clarification |

## Updated D6-GATE request (changes to `P6-U4/caesura-launch.md` §21)

| Item | Request |
|---|---|
| Budget | option 2 above, stated as such: per-unit, per-attempt, per-request and per-run limits enforced; the 8 h stop and any token total are the operator's, not Lockstep's |
| DG08-U4-1 | **implemented** (Update 5): a gated milestone's signoffs are bound to the prerequisite's approved digest; renewal on the plan page |
| Execution mode | unattended only after D6-SEC installed and D-11 passed; E-U4-1 is built (version 2 configuration for the Caesura capsule pair) |
| Upgrade note | gated phases whose prerequisite was Done before this update need one signoff each on the plan page (no signoff is inferred) |

Minimum remaining steps are those of U4 §23, with E-U4-1 struck (built) and "write the Caesura capsule
configuration as version 2" added after D-11.
