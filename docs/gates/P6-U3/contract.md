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

## Allowed paths (U3-A)

New: `src/Lockstep/Kernel/Cancellation.hs`, the freeze files, `docs/gates/P6-U3/**`. Changed:
`Application/{Cancellation,Engine,Tasks}.hs`, `Persistence/Transactions.hs` (`lockWorkOrder`), the runners,
`lockstep.cabal` (hpack). Rollback: the branch; no migration.
