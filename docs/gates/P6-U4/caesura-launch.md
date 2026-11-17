# Caesura (P6.12) — launch readiness and the D6-GATE request (Update 4 §7)

- Status: **prepared; nothing run.** No provider call, no Caesura project created, no push or deploy. Builds on
  `P6-U3/caesura-readiness.md` (its §7.2 workflow and §7.3 table stay the proposal; changes below).
- Sources searched: this repository only. Nothing outside it was read.

## 18–19. Source material

| Input | Status |
|---|---|
| Approved Caesura PRD | **MISSING** (not in the repository; never fabricated) |
| Approved architecture / technical constraints | **MISSING** |
| Canonical repository and Git basis | **MISSING** (owner: a new folder project, or an existing checkout and the commit to start from) |
| First meaningful milestone | **MISSING** (owner's to state) |
| Greenfield Profile | available: `lockstep-engineering` (C-P6.6) |
| Phase-wide human gates | **now qualified** (A-U3-1, `P6-U4/contract.md`) |
| Pinned capsule image | **now applied** for new capsules (`image-pin.md`) |
| Host-enforced boundary | prepared, not installed (`d6-sec-decisions.md`); D-11 BLOCKED |

## Source-import contract (so actual artifacts drop in without redesign)

1. The owner places the approved documents as UTF-8 Markdown, each ≤ the draft limits `requestDraft` enforces
   (`prd-invalid` / `architecture-invalid` otherwise), and records their SHA-256 in the decision register entry for
   D6-GATE (the Planner's draft records the same digests as plan sources; a later document change is a new revision).
2. The PRD names the first milestone as a section the Planner can cite (acceptance criteria cite sources; an uncited
   criterion is refused, R-P6.4-9).
3. Any constraint that must never be relaxed (no network services, language, licensing) goes in the architecture
   document; the plan envelope's external effects stay **off**.
4. Human gates: if the owner wants a signoff between milestone phases, the PRD says so; the plan expresses it as a
   human-acceptance edge into that phase, and DG-08 now holds the whole phase.

## 20. Proposed first milestone and workload boundary (candidate, not approved)

The milestone itself is the PRD's. The boundary Lockstep proposes for it: **3 to 6 genuinely dependent Work Units**
(at least one chain of three: each builds on its predecessor's accepted commit), one code-writing Engineer, greenfield
Profile, one project capsule pair (Engineer + verification snapshot) from the pinned template, independent
verification and review per unit, local commits only. If the PRD's first milestone needs more than 6 units, the
owner either trims it or approves a larger envelope explicitly.

## 21. D6-GATE authorization request

As `P6-U3/caesura-readiness.md` §7.3, with these updates:

| Item | Request |
|---|---|
| G-1 workload and envelope | 3–6 dependent units; `maxUnits` 6; external effects off; no push, PR, deploy or publication |
| Provider | the owner's subscription session, existing role models (never an API key) |
| Budget (proposal) | 4,000,000 tokens for the trial, ≤ 1,000,000 per unit; existing per-role/attempt limits unchanged |
| G-2 usage evidence | per-role-run usage as the counter (R6.5), or no plan budget and the wall-clock stop only |
| Wall clock | 8 h; then stop at the next safe boundary |
| Stop conditions | budget reached; any `host-boundary-lost`; 2 consecutive role failures on one unit; the provider login expired; any push/deploy request (refused and stopped) |
| Execution mode | **unattended only after** D6-SEC installed, D-11 passed and E-U4-1 built; an attended rehearsal is possible before that, but it is not the Gate D run (criterion 12) |
| New: DG08-U4-1 | whether a Done given before a revision changes its unit must be renewed (affects gated milestones only) |

## 22. Operator launch and monitoring checklist

Before: [ ] PRD, architecture, milestone, repository basis supplied and digested · [ ] D6-GATE decision recorded ·
[ ] D-11 passed and E-U4-1 built · [ ] Gate D D-01–D-10 accepted · [ ] fresh provider sign-in that morning ·
[ ] `scripts/capsule-preflight --unattended` PASS (unattended mode) · [ ] disk space for two capsules (≥ 70 GiB).

Launch: Projects → New project "Caesura" (or connect the checkout) → choose `lockstep-engineering` → Plan → Ask
Lockstep to draft (paste PRD + architecture) → review graph, gates, envelope, open questions → **Approve once**.

Monitor: Progress (active unit, waiting reasons, "Waiting for: …" behind gates); Decisions (answer only halts, gate
signoffs, clarifications); the Supervisor log for `host-boundary-lost`; usage per run; the wall clock.

Close: inspect each unit's task page (basis, commits, verification, review); run the milestone in the checkout; mark
Done per unit; record the Gate D verdict (owner) against the twelve §7 criteria.

## 23. Exact minimum remaining steps to start the live run

1. Owner supplies the Caesura PRD, architecture, milestone and repository basis.
2. Owner decides D6-GATE (G-1, G-2) and DG08-U4-1.
3. D6-SEC-1..6 decided and installed (§C), E-U4-1 built and qualified, D-11 V0–V14 passed with the reboot (V10).
   (An attended run without these could exercise the workflow, but it **cannot** satisfy Gate D criterion 12, "the
   host-enforced unattended security requirements remained satisfied", so it would not be the Gate D acceptance run.)
4. Gate D D-01–D-10 accepted by the owner.
5. `scripts/capsule-preflight --unattended` PASS on the morning of the run.
6. Fresh provider sign-in; approve the drafted plan once; the scheduler starts.
