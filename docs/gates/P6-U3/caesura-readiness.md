# Update 3 §7 — Caesura (P6.12) readiness and the D6-GATE proposal

- Status: **prepared; nothing run.** No provider call, no Caesura project, no push or deployment.
- Sources read (all in this repository): PRD v0.4 §6.2 (FR-GD-01..), Dependency-Aware Plan v0.4 P6.12 and D6-GATE,
  Bible v2.3 B23-20, the decision register, the Gate C/VM-1 records (provider usage on this Mac).
- Not read: anything outside this repository, including any Caesura project folder.

## 7.1 Inventory of P6.12 inputs

| Input | Where it stands |
|---|---|
| Caesura PRD | **MISSING.** No approved Caesura PRD is in this repository. FR-GD-01: "Do not fabricate feature requirements." The `caesura` text in `PlanTest`/`ProposalTest` (a poem-meter checker) and the Gate D `meter` fixture are test fixtures, not requirements. |
| Architecture and technical constraints | **MISSING** (only the fixture's one-line "pure core, thin CLI, renderer"). |
| Project repository and Git basis | **MISSING:** no Caesura repository is registered. Lockstep can create a new folder project (greenfield). The owner chooses a new folder or an existing checkout (FR-UX-11 is not a hard dependency). |
| Approved greenfield Profile | **Available:** `lockstep-engineering` (C-P6.6; R6.2 runs a planned greenfield unit under it). The owner chooses it on the checks page, or from the Plan page's offer. |
| First meaningful milestone | **MISSING:** the owner's to state (FR-GD-01, B23-20). |
| Work Unit graph | Derived by the Planner from the PRD and architecture at the time (D-01 qualified model-free). Not drafted here, since there are no inputs. |
| Model invocation / retry budget | Proposed below (D6-GATE). |
| Development and verification environment | A new capsule pair (Engineer + verification snapshot) from the template. With D6-SEC: the boundary user's runtime state. Without the image pin: Ubuntu's floating `release` image (see `image-provenance.md`). |
| Human approvals | Plan approval once; Done per unit (Human Done stays independent); gates as the plan designates (DG-08, see `dg08-qualification.md`). |
| Network / external effects | Public package downloads only; no push, no deploy, no secrets; LAN blocked by D6-SEC. |
| Demonstration and acceptance | Proposed below; the owner's to freeze. |

## 7.2 Operator workflow (once the prerequisites hold)

1. **Projects → New project** "Caesura" (new folder), or connect the authorized checkout. Allow Lockstep to work there.
   Choose `lockstep-engineering` checks.
2. **Plan → Ask Lockstep to draft:** paste the approved PRD and architecture (their digests are recorded).
3. Lockstep's Planner proposes a Master Plan: units, typed edges, phases, open questions (nothing runs).
4. Review the graph, the envelope (no external effects; the token budget), the open questions and any human gates.
5. **Approve** that exact revision once.
6. The scheduler hands over the first eligible unit by itself. No manual queue.
7. Dependent units follow on technical acceptance (provisional), each through the full pipeline, one writer at a time.
8. Watch **Progress**. Answer **Decisions** only when Lockstep asks (a halt, a gate, a clarification).
9. Inspect each unit's evidence: task page, records, commits, verification and review.
10. Review the milestone application in its checkout; mark Done per unit when satisfied.
11. Record the Gate D verdict (owner, in the decision register).

No Human Done is needed between technical acceptances. Nothing is pushed or deployed.

## 7.3 D6-GATE — the real-provider authorization proposal

| Item | Proposal (owner to confirm or change) |
|---|---|
| Workload | Caesura's first milestone from the owner's approved PRD: **at least three genuinely dependent units** (FR-GD-02), at most 6 in the approved plan |
| Expected demonstration | a running or demonstrable application increment in the Caesura checkout, its tests green, three or more Supervisor commits each built on its predecessor's accepted commit |
| Provider / model | the owner's Claude subscription session (never an API key; memory: provider auth is subscription), the configured live adapter, the existing role models |
| Budget | **4,000,000 tokens** for the whole trial (the plan envelope's token budget), at most **1,000,000 per unit**. Reference: the Brigid fix used 542,209 tokens. Existing finite budgets per role and stage are unchanged (at most 3 attempts per failing frozen test; the existing candidate and attempt limits). |
| Usage evidence | Usage is counted per role run (R6.5). With a plan budget the scheduler refuses `usage-unknown` while usage is unknown. **Owner decision G-2:** accept per-run usage as the counter, or run with no plan budget and a wall-clock stop (below). |
| Dependency installation | inside the capsule only: apt, language toolchains, package registries over public HTTPS |
| Allowed effects | local commits on Lockstep work branches; files in the Caesura checkout through the Supervisor only |
| Prohibited effects | push, PR, deploy, publishing, secrets in the guest, LAN access, other projects' folders or capsules, any `brigid*` capsule |
| Prerequisites for unattended execution | D6-SEC installed with V1–V12 passed (real D-11); the attestation helper running; `LOCKSTEP_UNATTENDED_HELPER_STATE` set; the provider login valid (renewal path S1); Gate D D-01–D-10 accepted |
| Expected human interactions | plan approval (1); answers to genuine halts (0–3 expected); per-unit Done at the end (≥3); the final verdict |
| Stop conditions | the budget reached; any `host-boundary-lost`; 2 consecutive role failures on one unit; a wall clock of 8 h; any request to push or deploy (refused and stopped); the provider login expired |
| Recovery | worker restart (D-07); halts wait for the owner; nothing is replayed; uncertain outcomes stay the owner's |
| Final evidence | the plan revision and digest; the three-unit trace (bases, commits, records, role runs); the app's test and run output; usage per run; the attestation log for the run; the D-11 record; the owner's Done and verdict |

## Exact remaining steps before the live run

1. The owner supplies the approved Caesura PRD, architecture and first milestone (this packet's MISSING rows).
2. D6-SEC approved and installed; D-11 (V1–V12) passed on the real host.
3. Owner decisions: DG08-U3-1, IMG-U3-1 (optional), D6-GATE G-1 (this table) and G-2 (usage).
4. Gate D D-01–D-10 accepted.
5. A fresh provider sign-in on the morning of the run.
