# Contract — Phase 6 Update 5: revision-bound signoff, boundary-user execution, installed runtime

- Contract ID: `C-U5@v1`. Authority: `.local/plans/phase-06_update5.md` (owner-authorized), §2 DG08-U4-1 (U5-A), §3
  E-U4-1 (U5-B), §4 layout (U5-C), §5 qualification (U5-D).
- Basis: `phase-6` at `9b43d87`; its last source revision is `1a07d81` (`git diff --stat 1a07d81 9b43d87` touches only
  `docs/gates/P6/return-packet-update4.md` and `docs/gates/P6-U4/**` records: no unqualified code). Tree clean at start.
  U4 frozen digests verified at start and unchanged at the end (table below).
- Writer: the single Implementer, who accepts nothing. Gate D, P6.10c, D-11, P6.12 stay open.

## U5-A — DG08-U4-1, revision-bound phase signoff

| # | Decision |
|---|---|
| A1 | A signoff authorizes entry into one gated phase on one gate prerequisite as one approved content digest states it (`Kernel.PhaseGate.GateRequirement`: prerequisite unit key, gated phase, `unitDigestText` — the unit's fields, the edges into it, the sources it cites). Digest equality is the only equivalence: no change is declared administrative, by the Planner or anyone. |
| A2 | `lockstep_phase_signoffs` (migration, append-only, immutable): project, effective revision at recording, prerequisite key and task, phase, digest, source `done`/`signoff`, transaction (for `done`), actor, key, request digest; unique per (project, prerequisite, phase, digest). |
| A3 | Readiness (`Application.Tasks.planLinks` → `loadViewWith`): a Done gate prerequisite whose current requirement has no signoff adds a `ready-for-signoff` prerequisite ("Waiting for: X (phase signoff)"). Every reader goes through it: the scheduler (`projectTaskReader`), a person's hand-over (`admitTask` under `lockTasks`), views. Gates still give no Git basis. |
| A4 | The person's Done (`Engine.decideCompletion`, inside the Done's transaction) records signoffs for the gates the effective plan has on the fix's unit — only for requirements whose digest equals the one in the revision the scheduler handed the fix over under (R-U5-A2). |
| A5 | The owner's signoff (`Application.PhaseSignoffs.signoffPhaseGate`; plan page form, `POST /app/api/projects/:id/plan/signoffs`): a person only; the revision named by number and digest must be the effective one (`superseded`, `stale-digest`, `unknown-revision`); a gate it has (`unknown-gate`); the prerequisite's latest fix Done or its Ticket done with no newer fix live (`prerequisite-not-done`); idempotent key; a requirement already signed off settles to the recorded row. Nothing is reopened; the earlier Done and signoffs stay. |
| A6 | Gate status (`PhaseGates`): `signed-off`, `signoff-required` (Done, no current signoff), `waiting-for-signoff`. |
| A7 | Locks: signoff writers take `lockSignoffs` last; the table has no foreign key into the EXCLUSIVE-locked projects/tasks tables (R-U5-A1 deadlock). |

Upgrade effect (owner decision 5 in the packet): a gated phase whose prerequisite was Done before this update has no
recorded signoff and shows `signoff-required` until the owner signs it off once; nothing is inferred.

Qualification: `PhaseSignoffTest` (integration, 6 cases covering §2.4 1–10 plus R-U5-A2) and the unit
`Kernel.PhaseSignoffTest` (7). RED against `1a07d81` (`.local/u5red`, baseline-API subset): the two hold cases fail
(`[1,1]` and `1` handed over), the unchanged-prerequisite guard passes; the API cases are compile-level RED. GREEN:
DG suites 21/21 (15 existing unchanged + 6), unit 1131; then the full check.

## U5-B / U5-C — boundary-user execution and the installed release

| # | Decision |
|---|---|
| B1 | A capsule configuration of version 2 (12 lines; `scripts/capsule/boundary-lib.sh`) is the explicit, auditable selection: project, capsule, verification capsule, Lockstep project, boundary user, the runtime path (only `/usr/local/libexec/lockstep/scripts/capsule-runtime`), the release digest, the host-boundary policy identity, the state, the exchange. Version 1 is the unchanged attended mode. |
| B2 | One invocation path (`caprt`): `/usr/bin/sudo -n -H -u USER -- RUNTIME --state STATE OP ARGS`; no fallback, no retry as the owner. Checked at start and before every run: configuration unchanged, record matches, user, group membership, release trusted, state owned and not group-writable, exchange the owner's 0750, every host agent of both capsules under the boundary uid (by Lima home). Refusal: `capsule-boundary-refused` per run, or capsule mode unavailable. |
| B3 | Exchange (after review R-U5-B1/B2): the owner's; runs filled privately, then read-only to the group; the runtime writes only into the run's `.capsule-out`; results return as streams of the installed-only `export` op; the helper re-checks archives and extracts privately; cancel is a `mkdir`. |
| B4 | Attestation (`host-boundary-effective`, the Supervisor's): with a capsule configuration present, it must be version 2 naming the record's user and policy, the release trusted, the state the user's, host agents the user's, the exchange safe, and the helper's announcement this configuration. (At `1a07d81` it passed a version 1 configuration: R-U5-B8.) |
| C1 | Installed layout = the repository's (`scripts/capsule-runtime`, `scripts/capsule/…`) under `/usr/local/libexec/lockstep`, with `release-manifest`; self-verification as in `d6-sec-decisions.md` §B; PATH pinned before any tool; never root; only its execution user; resources re-checked at use against the manifest digest at start. |
| C2 | `scripts/capsule/install-runtime`: root only; refuses while the boundary user, any helper or runtime runs; staged, verified identical to the source but for `#!/bin/bash`, two renames, `.previous` kept, `--rollback`. |

Operation vocabulary: unchanged for a repository runtime; an installed release adds exactly `export` (read-only,
its own files in one run's `.capsule-out`). No generic execution.

Qualification (U5-D): `scripts/lib/check-capsule-boundary`, in the lint step (the dev container as root; real uid
separation through a setuid sudo stand-in that passes the caller's PATH as macOS does; stand-in Lima, Docker, rsync;
`cp -c`/bsdtar listing wrappers): **107/107**. RED with the same fixture against `1a07d81`'s runtime, helper,
preflight and attestation: **51 of 107 fail**. Cases: I1–I2 install; C1–C13 layout and self-verification; B1–B21
helper chain, refusals, cancellation, crash recovery, writer, takeover, credentials, cross-uid channel, hostile
exchange; D1–D7 attestation; B16 version 1 unchanged.

## Freeze record (C-U5)

| File | sha256 |
|---|---|
| `test/integration/Lockstep/PhaseSignoffTest.hs` (new) | `91a20a1bd0bf6cd040a52809cb8e82d856efc445941ca121781df128e0af8262` |
| `test/unit/Lockstep/Kernel/PhaseSignoffTest.hs` (new) | `087fbd196b10c58be46f1a8ddd7ea274cac192a25a022b1545efd3475d018cb4` |
| `test/integration/Main.hs` (additive: `PhaseSignoffTest.tests`; was `f4a69232…eaefd70`) | `322a7920ce6e05f0bbb197673d29693e5eb699b71bfcd3538c07da91bb5925d1` |
| `test/unit/Main.hs` (additive; was `10a751c8…5b24ba`) | `775e10e10f73bc35948c4115b206e05a95b7d9b43dddec784e0f5d5e11f223d3` |
| `scripts/lib/check-capsule-boundary` (new) | `5b3416f70960ab710b63a5d57aef257248c3f46aec6e078c12e969cbe557dd42` |

Unchanged (verified): `PhaseGateTest.hs` `f4a3df68…942967d`, `PhaseGateWideTest.hs` `84371398…d27d34c`,
`PhaseGateInvariantTest.hs` `c0768b32…9ceab9ef`, unit `PhaseGateWideTest.hs` `d17fadea…99c0115`,
`check-host-boundary-effective` `d5b373a0…3458ba5`, `-u4` `de41c2ab…10c781d9c`, `check-pf-attest-helper`
`83f7a8ec…051cd883`, `check-capsule-template` `a13c5df5…6c40df89a`. No frozen assertion was amended.

## Allowed paths

`src/Lockstep/{Kernel/PhaseGate,Persistence/{PhaseSignoffs,Migrations,Dispatch},Application/{PhaseSignoffs,PhaseGates,Tasks,Engine},Web/{App,PlanPage,Fields,Routes/App}}.hs`;
the tests above; `scripts/{capsule-runtime,capsule-preflight,control-helper}`,
`scripts/capsule/{helper-capsule.sh,boundary-lib.sh,host-boundary-effective,install-runtime}`,
`scripts/lib/{check-step,check-capsule-boundary,check-d11-host}`; `docs/gates/P6-U5/**`. Rollback: the branch; the
new migration only adds a table.
