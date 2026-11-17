# DG-08 human-gate representation — Update 3 §2.2 qualification

- Representation under test: a human gate is a human-acceptance edge from a unit of one phase to a unit of another,
  part of the approved, digest-bound plan (C-U2 G1). No `PlanDocument` field.
- Verdict: **the representation is NOT yet ratifiable under the owner's invariants.** It holds six of the nine required
  scenarios. It fails "an explicit phase gate must block every entry path into the gated phase". The repair is ready, but
  it needs a frozen-test amendment, so that dependency branch is stopped for the owner (handoff §9: "Test amendment
  requiring new owner authority — stop affected change; continue independent work"). Nothing is self-ratified.

## Results (real scheduler, engine, Git, PostgreSQL; scripted roles; `u3a-trial1-integration.log`)

| Required scenario | Result | Where |
|---|---|---|
| Ordinary phase transition: automatic provisional progression | **holds** | `PhaseGateInvariantTest.ordinaryBoundary`; C-U2 `PhaseGateTest.gateHolds` (f3) |
| Explicitly gated transition refused until signoff (scheduler and a person's own hand-over) | **holds** for the edge's dependent | `gatedUntilSignoff` |
| Approved gate release (once, exactly the gated unit) | **holds** | `gatedUntilSignoff`; `GateDRecoveryTest.gateWithIndependentWork` |
| Rejection/invalidation before signoff | **holds**: gate stays closed until redone and signed off | `rejectionKeepsGate` |
| Restart and event replay | **holds** | `gatedUntilSignoff` (fresh runtime, replays) |
| Planner refinement: drop / weaken / move the gated unit into its prerequisite's phase | **holds**: `human-gate-removed` | `refinementAndStaleApproval`; C-U2 `plannerCannotRemove`, R-U2-2 |
| Stale approval after plan revision | **holds**: `stale-digest`, `already-decided`; the gate stays bound to the revision in effect | `refinementAndStaleApproval` |
| Multiple entry nodes / entry node with no predecessor in the earlier phase | **FAILS**: an ungated unit of the gated phase is handed over before the signoff | `invariantGaps.entryWithoutPredecessor` (RED: handed over 1, expected 0) |
| Unit reached through a different dependency path | **FAILS** | `invariantGaps.otherPath` (RED: 1, expected 0) |
| Unit added to the gated phase by a permitted Planner refinement | **FAILS**: proposed, approved, handed over | `invariantGaps.plannerAddsUnit` (RED: 1, expected 0) |

Root cause: `Kernel.PhaseGate` gates the edge's dependent only, and `Tasks.linksFor` reads no plan links for a task
with no dependencies, so a unit of the gated phase without the edge never sees the gate.

## The repair (prepared, not applied)

Items 1–2 are written as `.local/proposals-u3/dg08-phase-wide-kernel.patch` (compiled once, not tested). Items 3–4
are specified here, not yet written. No schema change:

1. `Kernel.PhaseGate.governedBy` / `gateHolds`: a gate governs **every unit of its gated phase**. Each such unit is
   released only by the person's Done of every gate prerequisite into its phase.
2. `gatesRemoved` also reports a gate that no longer holds a unit it governed (a unit moved out of the gated phase),
   so a Planner refinement cannot bypass it that way (`human-gate-removed`).
3. `Tasks`: plan links always read for a plan unit; the gate prerequisites join the task's readiness (scheduler and a
   person's hand-over both wait, "Waiting for: …"). They are **not** basis candidates, so the Git basis rule (R6.1) is
   unchanged and no `basis-ambiguous` can arise from a gate.
4. Plan validation: a plan whose gates hold each other's phases (a gate cycle) is refused (`gate-cycle`).

**The amendment it needs (A-U3-1, for the owner):** C-U2 `test/integration/Lockstep/PhaseGateTest.hs`, case
`gateHolds` (digest `4d35384148c38c30fb5c0111abebdb52e06cfcfcf1cd5d2527b8118054a4bf0a`). Its fixture puts `f3` in the gated
phase `P2` with only a technical edge, and it asserts that `f3` advances before the signoff (`acceptedCount == 2`,
admissions 2 before Done; 3 scheduler admissions after). Under the invariant `f3` must wait. The minimal amendment
moves `f3` to `P1` (keeping the test's intent, "a boundary without a gate advances provisionally"). The alternative is
changing its expectations to admissions 1 before Done. Either needs the owner's word.

## Owner decision requested

- **DG08-U3-1:** ratify the edge representation **with** the phase-wide repair (authorize A-U3-1 and the patch), or
  keep the edge-only semantics and withdraw the "every entry path" invariant.
