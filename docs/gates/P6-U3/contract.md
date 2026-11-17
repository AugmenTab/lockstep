# Contract — Phase 6 Update 3: final correctness, Gate D evidence, D6-SEC preparation

- Contract ID: `C-U3@v1`
- Status: FROZEN in increments (freeze records below).
- Authority: `.local/plans/phase-06_update3.md` (owner-authorized handoff).
- Basis: `phase-6` at `de29565` (packet), whose last source revision `f8110d5` was tested in full at `ff314a2`.
  `ff314a2`→`de29565` changes only `docs/gates/P6/return-packet-update2.md` (verified with `git diff --stat`).
- Writer: the single Implementer. The Implementer accepts nothing. Gate D, P6.10c, D-11 and P6.12 stay open.

## U3-A §2.1 — R-U2-8 cancellation liveness

| # | Decision |
|---|---|
| C1 | **One finite, typed rule** (pure `Kernel.Cancellation.cancelDisposition`), from the records only, in this order: already settled → nothing; superseded by a newer hand-over → `not-canceled` (R-U2-3); **never started** (no transaction for the hand-over: no stage or role ran) → `canceled`, reason "its fix never started"; stopped → `canceled`; accepted / Done first → `not-canceled`; halted with an uncertain outcome outstanding → waits for the person (R-U2-1 kept); otherwise → stopped at the next safe point. No rule uses time. |
| C2 | **Never-started settlement is atomic with the start.** A new advisory lock per hand-over (`Transactions.lockWorkOrder`) is taken first by `startTransactionFor` and by the never-started settlement. The settlement, under that lock, reads the rule again and cancels the task (`Tasks.cancelUnstartedIn`, under the task lock) and writes its settlement in one database transaction. A start then refuses `cancel-settled`; `pendingWorkOrders` no longer lists the hand-over. A start that wins the race makes a started fix, stopped at its safe point first (the frozen `cancelBeforeStart` behaviour is unchanged). |
| C3 | Shown on the task page: "Canceled: its fix never started." / "Cancel requested: its fix has not started; Lockstep cancels the task at its next pass and never starts the fix." No migration (outcome `canceled` already allowed). |

Tests → handoff §2.1 list:

| Handoff case | Where |
|---|---|
| Repeated authoritative start refusal | `CancelLivenessTest.refusedStartSettles` (refused `engineer-busy` on every pass) |
| Cancellation before a successful claim | `refusedStartSettles`; frozen `StaleAuthorityTest.cancelBeforeStart` (claim then stop) |
| Unknown effect requiring the person | unit `CancellationTest` (uncertain waits); frozen `StaleAuthorityTest.cancelUncertain`, `UpdateTwoReviewTest.uncertainKept` |
| A newer fix supersedes an older cancel | unit `CancellationTest`; frozen `UpdateTwoReviewTest.staleCancelSettled` |
| Concurrent cancellation and settlement | `concurrentSettlement`, `startRacesSettlement` |
| Restart after a refused hand-over | `idempotentAndRestart` |
| Repeated reconciliation idempotent | `idempotentAndRestart` (one settlement, no new events) |
| No live work behind a terminal canceled status | `startRacesSettlement`; `idempotentAndRestart` (the live neighbour untouched); `refusedStartSettles` (never starts later) |

RED against the implementation basis (src at `de29565`, tests new), `.local/evals/phase-06-u3/ru28-red-integration.log`:
**3 of 4 fail at the defect** (the cancel never settles while the start is refused); `startRacesSettlement` passes
(a guard: the old code never settles, so a start always wins). The unit `CancellationTest` has no stub: its module
is new (compile-level RED). GREEN: `u3a-trial1-integration.log` (R-U2-8 4/4 with R6.3 6/6, R-U2 4/4, DG-08 2/2);
unit `u3a-unit.log` all 1117 passed.

## U3-A §2.2 — DG-08 representation

See `dg08-qualification.md`. Registered: `PhaseGateInvariantTest.tests` (4, they hold). Not registered:
`invariantGaps` (3, RED evidence of the gap; the repair needs owner authority).

## U3-A §2.3 — amendment register

See `amendments-reconciliation.md`. Records only.

## U3-A §2.4, U3-B §3.2 — basis and recovery

`GateDRecoveryTest` (5): restart between acceptance and successor dispatch; replay after the claim; two schedulers
racing; ancestor rejected after downstream start; a gated successor with ungated work going on; a predecessor with no
recorded commit refuses (`prerequisite-basis-unrecorded`), never the checkout, and recovers once redone. No product
change: the behaviour was already correct (§2.4: "preserve it"). It is a qualification, so it has no stub; all 5
passed at their first trial (`u3a-trial1-integration.log`).

The §2.4 negative case uses a database state no current application path makes (an accepted fix whose commit is
not recorded, set by SQL as an older database or an outside Ticket closure could leave it). It is disclosed as such.

## Freeze record (U3-A)

Formatted (`scripts/format`), linted (`check-step lint`: no hints), built `--pedantic`, then digests:

| File | sha256 |
|---|---|
| `test/integration/Lockstep/CancelLivenessTest.hs` | `f3e4c10a15795a77b5f312a0e2e1747dd9d581c464ceb3ca934e9a78939da08d` |
| `test/integration/Lockstep/GateDRecoveryTest.hs` | `92969e595396d9036b0d675c4042f892631094d24df4cd6bf99e82e566fe616b` |
| `test/integration/Lockstep/PhaseGateInvariantTest.hs` | `c0768b325b9024cb761f4b16ad31d06b4be065f5cc4e162d63d03d8b9ceab9ef` |
| `test/unit/Lockstep/Kernel/CancellationTest.hs` | `46a5448e0e374222f2b70e0903566312446a9dfe54ff0c97d19758bfec9c2223` |
| `test/integration/Main.hs` (shared runner, additive) | `88baecf041ff14339cbf811b520f43cdb73fcf5b18432ea75d18ddcd5985791b` |
| `test/unit/Main.hs` (shared runner, additive) | `b73c3b7a10a24539044a861ba368c1d3376dcca1eca3ca014d62a2c7d157bdca` |

Disclosed: the lint step flagged one hint (`isJust`) in `CancelLivenessTest` after the GREEN trial; it was fixed
before the digests above (no assertion changed). No existing frozen test was changed.

## U3-B §3.1 — D-10 in a real browser

`GateDBrowserTest.journeyCase`: headless Chromium (the frozen `test/browser/app_driver.py`), the real `lockstep serve`
on the PostgreSQL the actual scheduler and engine wrote (scripted roles; no constructed HTML). The operator opens the
approved plan and sees:
- the dependency-linked units ("needs Make f2 return 2 (needs it working)") and the human-gated phase P2 ("needs Make
  f1 return 1 (needs your Done on it)");
- the active fix ("Handed over"), work blocked behind the gate ("Waiting for: Make f1 return 1."), eligible work
  waiting for the writer ("Waiting: Lockstep is working on …") and the rejected ancestor ("Stopped:");
- technical acceptance that is not Done ("Checked and committed, waiting for your Done");
- the rejected ancestor's affected descendant on Decisions (`ancestor-rejected`);
- a fix's evidence on its task page ("Checks this work runs under").

After the sign-in ends, a new sign-in returns to the same plan page. Looking changed nothing: no Done, 3 hand-overs.
Browser security checks are unchanged (the same service, CSP and session).

Disclosed: the first trial (`d10-browser-trial1.log`) passed every page check, but the final count expected 4 hand-overs
where the plan gives 3 (f3 is behind the gate, f5 behind the writer). The expectation was corrected before the digests.
Trial 2 (`u3b-trial1-integration.log`): OK.

## U3-D §5.2, §5.3 — effective attestation and periodic re-attestation (nonprivileged)

| # | Decision |
|---|---|
| H1 | **Effective-policy attestation** `scripts/capsule/host-boundary-effective`. It never runs `pfctl` (M7: unprivileged `pfctl` cannot open `/dev/pf`). It reads the root helper's snapshot (D6-SEC §3) and checks: root-owned and not group/other-writable, fresh (≤ 60 s), pf enabled, the anchor reached from the main ruleset, no `pass … quick` rule before it, no skipped interface (lo0: M1), the recorded rules, each rule for the capsule uid, and every required range in `<lockstep_private>`. The frozen C-P6.10b `host-boundary` is unchanged: its check pins exactly two `pfctl` reads on `PATH`. Moving it onto the snapshot is a later step that needs amendment authority. |
| H2 | **Re-attestation at execution boundaries** (`Kernel.HostBoundary`, `Effects.HostBoundary.attest`, `EngineWorker`). When unattended capsule execution is configured (`LOCKSTEP_UNATTENDED_HELPER_STATE`, with `LOCKSTEP_HOST_BOUNDARY_ATTEST` naming the attestation), the boundary is attested at the start of every engine pass, before every step of a fix, and before clarifications and drafts. If it is not shown (refused, unverified, or the check cannot run), the pass hands nothing over, starts nothing, holds every active fix at the stage boundary it is at, and reports `host-boundary-lost <code>`. Cancels whose fixes already stopped are still settled (database only). Nothing is replayed; unknown-effect and cancellation semantics are unchanged. Not configured: attended use, nothing held (every existing test). |
| H3 | **Detection window:** one role invocation. A role already running when the boundary is lost finishes (up to its own limit, e.g. 30 min for a capsule run) before the next check holds its fix. This is not a network kill switch. |

Tests: unit `HostBoundaryTest` (3); integration `BoundaryHoldTest` (3: refuses new work; holds a fix mid-way and then
resumes it to acceptance; an attestation that cannot run holds as unverified). Fixture check
`scripts/lib/check-host-boundary-effective` (E1–E9, 34 results; in the lint step; run on the host's bash 3.2 and in
the Linux container as root). RED: the hook and modules are new (compile-level RED). Disclosed: the first container
run of the fixture check failed 4 cases. Its fixtures assumed a non-root user, and a rewritten snapshot kept a chowned
owner. The fixtures were corrected before the digests. **None of this passes D-11.**

## Freeze record (U3-B, U3-D)

| File | sha256 |
|---|---|
| `test/integration/Lockstep/GateDBrowserTest.hs` | `acf88b5a3e0749918e15278e53e13d3a24c2ff7b86b707762579eb29b976f476` |
| `test/integration/Lockstep/BoundaryHoldTest.hs` | `f1f2ac3fd977c96128bb56b4f04598b7bd552f2b21da392d295a7189bfc7d557` |
| `test/unit/Lockstep/Kernel/HostBoundaryTest.hs` | `b5cbc439ca3ea277f7729ceab5442b5893f2c0da2dd866bb7b9abb94484ecfe7` |
| `scripts/lib/check-host-boundary-effective` | `ab3006066b38140b07b3942eb300530ad0844f0141b2036b67b9d6de1c458dba` |
| `test/integration/Main.hs` (shared runner, additive) | `c45765543770de2442b9e2bae0cfeb048ad99fa728a02d21248b945ccc8c7aaa` |
| `test/unit/Main.hs` (shared runner, additive) | `5c1ace925679cbdc72f8c89555516338abb2b3620979a15a230eff488499686b` |

Unit: all 1120 passed (`u3b-unit.log`). Lint step (with both host-boundary checks and the new one): clean
(`u3b-lint-4.log`).

## Review remediation (R-U3; `review.md`)

| File | sha256 |
|---|---|
| `test/integration/Lockstep/UpdateThreeReviewTest.hs` | `c3003c78234c6ea8304064a71a4cc8b33f6b7b6cd39808669e27948084e7b3cf` |
| `scripts/lib/check-host-boundary-effective-review` | `bdbc0b98940c037892ee94dcfd0f6666c8b73b1724e535249a4971e881f4f1c9` |
| `test/integration/Main.hs` (shared runner, additive) | `ce0a27f7935fcfd06611ead0a20b81958673b2b09f44aa77118a357abc478cbd` |

RED: the review check against the reviewed script (`hbe-at-55d0ebe`), 6/8 fail at their defects;
`UpdateThreeReviewTest.draftHeld` against the reviewed `EngineWorker` (`ru3-5-red.log`): fails (the draft ran, 1
revision). `stepHeld` and `rejectionWithScripts` are guards that hold before and after. GREEN: `ru3-trial1-integration.log`
(17/17, with R6.3, R-U2-8 and the re-attestation suites), the lint step (`ru3-lint.log`).

## U3-D §5.4 — image provenance

See `image-provenance.md`: digest verified by signature; pin not applied (it would reconfigure existing capsules).

## Allowed paths (U3-A)

New: `src/Lockstep/Kernel/Cancellation.hs`, the freeze files, `docs/gates/P6-U3/**`. Changed:
`Application/{Cancellation,Engine,Tasks}.hs`, `Persistence/Transactions.hs` (`lockWorkOrder`), the runners,
`lockstep.cabal` (hpack). Rollback: the branch; no migration.
