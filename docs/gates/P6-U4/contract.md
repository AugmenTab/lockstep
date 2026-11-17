# Contract — Phase 6 Update 4: phase-gate integrity, effective firewall attestation, image pin

- Contract ID: `C-U4@v1`. Status: FROZEN (freeze record below).
- Authority: `.local/plans/phase-06_update4.md` (owner-authorized handoff), §2 A-U3-1, §3 A-U3-2, §4 IMG-U3-1.
- Basis: `phase-6` at `50e4d46`. Its last source revision is `788234f` (fully tested in Update 3): `git diff --stat
  788234f 50e4d46` changes only `docs/gates/P6/return-packet-update3.md` (verified). Tree clean at start.
- Frozen digests verified at start against the U3 records: `PhaseGateTest.hs` `4d353841…a4bf0a`,
  `check-host-boundary-effective` `ab300606…458dba`, `PhaseGateInvariantTest.hs` `c0768b32…ab9ef`,
  `check-host-boundary-effective-review` `bdbc0b98…f1c9`. No reported defect had been corrected before this update.
- Writer: the single Implementer. The Implementer accepts nothing. Gate D, P6.10c, D-11 and P6.12 stay open.

## U4-A — A-U3-1, DG-08 phase-wide human gates

### The amendment (A-U3-1)

| | |
|---|---|
| Governing decision | DG-08: a human gate on a phase governs every eligible entry into that phase |
| File | `test/integration/Lockstep/PhaseGateTest.hs` (C-U2), case `gateHolds` only |
| Original sha256 | `4d35384148c38c30fb5c0111abebdb52e06cfcfcf1cd5d2527b8118054a4bf0a` (as in `P6-U3/dg08-qualification.md`) |
| Amended sha256 | `f4a3df6804bf52afefacfad4ef1e7e9a35125c74dcf30ecaa00fbdeae942967d` |
| Alternative chosen | The request offered (1) move `f3` to `P1`, or (2) keep the fixture and expect the refusal. §2.2 asks to "replace the obsolete expectation permitting ungated progression with the correct phase-wide refusal", which is (2). Moving `f3` would not exercise a phase-wide refusal at all. |

Exact changed assertions (the fixture is unchanged; `f3` stays in the gated `P2` with only a technical edge on `f1`):

```diff
-    passesUntil sc engine 120 ((== 2) <$> acceptedCount sc)
+    passesUntil sc engine 120 ((== 1) <$> acceptedCount sc)
-    count sc "lockstep_bug_admissions" >>= (@?= 2)
+    count sc "lockstep_bug_admissions" >>= (@?= 1)
```

Also changed, text only (no assertion): the case title (it claimed "a boundary without a gate advances
provisionally", which this fixture no longer shows) and three comments. Unchanged and still asserted: no Done before
the signoff; the gate shown `waiting-for-signoff`; after the person's Done, three scheduler admissions (the signoff
releases `f2` and `f3`) and the gate `signed-off`; `plannerCannotRemove` untouched.

Positive assertions §2.2 asks to preserve, and where they stay: ordinary ungated transition —
`PhaseGateInvariantTest.ordinaryBoundary` (U3-frozen, unchanged, passing); dependency-ready scheduling, authorized
release, provisional technical progression, Human Done independent — `gateHolds` (above), `gatedUntilSignoff`, the
Gate D suites (unchanged, passing).

### Implementation (no schema change, no second scheduler)

| # | Decision |
|---|---|
| G1 | `Kernel.PhaseGate.gateHolds`: every unit of a gated phase is held by the prerequisite of **every** gate into that phase (`governedBy`). The representation stays the approved, digest-bound human-acceptance edge (no new plan field). |
| G2 | `Application.Tasks`: the plan links are read for every task (not only tasks with dependencies); the gate prerequisites join the task's **readiness** with edge kind human-acceptance, so the scheduler and a person's own hand-over both wait ("Waiting for: …"). They are **not** dependencies: only real dependencies give a Git basis (`basisCandidates` unchanged), so no synthetic dependency and no `basis-ambiguous` arises. A stored effective document that does not decode, or a gated unit without a task, is an integrity violation, never read as "no gate". |
| G3 | `gatesRemoved` also reports a gate that no longer holds a unit it governed (moved out of the gated phase): a Planner refinement cannot move a unit past the gate (`human-gate-removed`). |
| G4 | `gateCycle`: a plan whose units would wait for themselves through edges and gates is refused at proposal (`invalid-plan: gate-cycle`) and at approval (`gate-cycle`, R-U4-4). Tarjan SCC over one adjacency map (R-U4-3). |
| G5 | The authority satisfying a gate is the person's Done of the prerequisite's task under the **effective** revision, evaluated on every read (restart and replay re-derive it). A revision that gates the phase on another prerequisite needs that one's Done too; a revoked, rejected or invalidated acceptance cannot be signed off (`acceptance-invalidated`), so the phase stays held. |
| G6 | R-U4-2: the dispatcher reads the plan's links once per pass (`projectTaskReader`), not once per unit. |

Open owner decision **DG08-U4-1** (review R-U4-1, Medium): a Done given **before** a later revision changes the
prerequisite unit's text still counts (the Ticket stays `done`). The approving owner sees the change in the
reconciliation, so it is not unauthorized, but it is a signoff of different content. Making it stale needs a
re-signoff path for a Done task, which does not exist today; that is a product decision, not taken here.

### Qualification (§2.4)

| Required | Where | Result |
|---|---|---|
| Ungated phase transition proceeds automatically | `PhaseGateInvariantTest.ordinaryBoundary` | PASS |
| Explicit gate blocks the first unit | `gatedUntilSignoff`; amended `gateHolds` | PASS |
| … a unit without an incoming cross-phase edge | `invariantGaps.entryWithoutPredecessor`; `PhaseGateWideTest.everyEntry` (f3) | PASS |
| … every alternative entry path | `invariantGaps.otherPath`; `everyEntry` (f5 via f4) | PASS |
| … a newly added unit | `invariantGaps.plannerAddsUnit` (proposed, approved, held) | PASS |
| Planner refinement cannot remove the gate | C-U2 `plannerCannotRemove`; U3 `refinementAndStaleApproval`; `movedOut` (to P1, to ungated P3) | PASS |
| Owner signoff releases the correct phase | `ownPhaseOnly` (P2 released, P3 still held by its own gate) | PASS |
| Stale signoff cannot release a revised phase | `staleSignoff` (a revision gates P2 also on f4: f1's earlier signoff releases nothing) — see DG08-U4-1 for the changed-prerequisite case | PASS |
| Revoked or invalidated authority blocks dispatch | `invalidatedAuthority` (a plan change invalidates f1's acceptance: Done refused, P2 held, released after redo and Done); `rejectionKeepsGate` | PASS |
| Restart and event replay do not bypass | `gatedUntilSignoff`, `everyEntry` (fresh runtimes, replays) | PASS |
| Unrelated eligible work continues | `everyEntry` (f6 in P3, f4 in P1); `GateDRecoveryTest.gateWithIndependentWork` | PASS |
| Negative controls | `gateCycles` (mutual phases; a prerequisite needing its own gated phase; owner and Planner); unit `PhaseGateWideTest` (4) | PASS |

- RED, against the U3 source (`788234f`, fresh clone, these tests copied in; `.local/evals/phase-06-u4/dg08-red.log`):
  **9 of 15 fail at the defect** — amended `gateHolds` (admissions 2, expected 1); the three gap cases (each handed
  over 1, expected 0); `everyEntry` ([0,1,1]); `staleSignoff` ([1,0,1]); `invalidatedAuthority` ([0,1]); `movedOut`
  (`DraftProposed 2`); `gateCycles` (accepted). The six that pass are guards the old representation already held.
  The unit `PhaseGateWideTest` imports new functions (compile-level RED).
- GREEN: `dg08-green-2.log`, **15/15**; after the review remediation, the final full check (below).
- **The DG-08 representation (edge + phase-wide hold) is qualified** on this evidence, with DG08-U4-1 open.

## U4-B — A-U3-2, effective firewall attestation (R-U3-2)

### The amendment (A-U3-2)

| | |
|---|---|
| File | `scripts/lib/check-host-boundary-effective` (U3-frozen) |
| Original sha256 | `ab3006066b38140b07b3942eb300530ad0844f0141b2036b67b9d6de1c458dba` |
| Amended sha256 | `d5b373a04d6e3495198b1c9b295917b60fc851b58386a2a41911d889c3458ba5` |
| Change | Exactly the R-U3-2 proposal in `P6-U3/review.md`: E1's fixture snapshot gains `== anchor-contents com.apple/*` (Apple-like rules, no rule deciding first), and new cases E10 are appended: contents missing → `anchor-uninspected`; `pass … quick` inside → `anchor-bypassed`; `pass quick on lo0` inside → `anchor-bypassed`; unexpanded nested anchor → `anchor-uninspected`; non-quick pass inside, and an empty anchor → pass; restored → pass. **No existing assertion changed** (E1–E9 text and expectations identical; `git diff 788234f` shows additions only). |

RED: the amended check against the U3 attestation (`au32-red.log`): **8 failures, all E10 bypass/uninspected cases**
(the old script PASSes them); E1–E9 and the E10 controls pass. GREEN: 45/45. The frozen R-U3 review check (8/8) and
C-P6.10b checks (42 + review) still pass unchanged.

### Implementation (`scripts/capsule/host-boundary-effective`)

| # | Check | Code |
|---|---|---|
| A1 | Every filter anchor called before Lockstep's must be in the snapshot, flattened (`== anchor-contents NAME`); a `pass … quick` inside, a nested call left unexpanded, or any `pass` inside an anchor itself called `quick` refuses | `anchor-uninspected`, `anchor-bypassed` |
| A2 | Translation: a `nat/rdr/binat pass` rule skips filtering (pf.conf(5)); refused in the main ruleset and in every translation anchor (`== nat-contents NAME`, required) | `translation-bypass`, `anchor-uninspected` |
| A3 | A read the helper could not make (`== unreadable …`), or a missing section (partial snapshot) | `policy-unreadable` |
| — | Unchanged: freshness ≤ 60 s, root-owned non-writable snapshot, enabled, exact unconditioned anchor line, no `pass … quick` before it, no skipped interface (lo0), recorded rules digest, capsule uid, table ranges incl. IPv6 `::1`, `fc00::/7`, `fe80::/10` | as U3 |

The root helper `scripts/capsule/pf-attest-helper` (prepared for D6-SEC-5; never installed or run with real pfctl)
writes exactly this format: translation then filter rules in `main-rules`, earlier anchors and translation anchors
flattened through `pfctl -a … -s Anchors` and `-s rules|nat`, a nested `quick` call or depth > 8 left as its call line
(fail closed), every failed read recorded first, the whole file written atomically after a size check, a ruleset that
changed while being read recorded unreadable, and the output directory refused unless it is the helper's own, a real
directory and not group/other-writable (R-U4-5..-7).

Detection window unchanged: one execution boundary (one role invocation). Periodic snapshots do **not** prove the
policy stayed loaded between observations; nothing here claims continuous enforcement monitoring.

### Qualification (§3.5) — `scripts/lib/check-host-boundary-effective-u4` (macOS-shaped snapshots)

| §3.5 | Cases | Result |
|---|---|---|
| 1 correct policy, effective path | Q1 (D6-SEC order; Apple's anchor after with rules) | PASS |
| 2 anchor bypassed by an earlier rule | Q2: `pass quick on lo0` before; Apple's first with `pass quick` inside; Apple's called `quick` with a plain pass; `nat pass` in main; `rdr pass` in Apple's NAT anchor; unexpanded nested anchor | refused |
| 3 missing anchor invocation | Q3: no anchor line; an anchor called only `out on en0` | refused |
| 4 different table members | Q4: other members; IPv6 ULA missing; `::1` missing | refused |
| 5 wrong UID | Q5 | refused |
| 6 interface skip | Q6: `lo0 (skip)`, `en0 (skip)` | refused |
| 7 pf disabled | Q7 | refused |
| 8 unreadable policy | Q8: helper read failure; no interfaces section; no info section; translation anchor absent; earlier anchor absent | refused |
| 9 stale snapshot | Q9 | refused |
| 10 correctly ordered policy restored | Q10 before (refused) / after (PASS) | PASS |

RED against the U3 attestation (`hbe-u4-red.log`): **11 failures** — it PASSed ten bypassed or partial snapshots,
including one with no interfaces section (which would hide `lo0 (skip)`). GREEN 25/25 (host bash 3.2 and the Linux
container as root). Helper ↔ attestation: `scripts/lib/check-pf-attest-helper` 15/15 (stand-in pfctl: flattening two
anchors deep, quick nested call, NAT, failed reads, directory trust, read-only calls).

**R-U3-2 is closed** by the independent security review (`review.md`) for the planned configuration. This is
fixture-level: real enforcement is D-11.

## U4-C — IMG-U3-1, pinned base image, versioned templates

- Provenance re-verified offline from the retained evidence (`img-verify.log`): `gpgv` 2.2.40 "Good signature from
  'UEC Image Automatic Signing Key <cdimage@ubuntu.com>'", RSA `D2EB44626FDDC30B513D5BB71A5D6C4C7DB87C81`, made
  2026-10-17 20:33:10 UTC; `SHA256SUMS` line 21 `50e24e1f…0348e *ubuntu-24.04-server-cloudimg-arm64.img`. The booted
  guest reports cloud build `serial: 20261017`.
- Mechanism: a capsule's record carries `template vN`; a record without one predates versions and is `v1`. Every
  version shares today's settings (so a future safety setting still reaches every capsule by `reconfigure`); a version
  only fixes the base image its disk was made from. `v1` = the floating `release` image, existing capsules only;
  `v2` = `release-20261017` + digest, every new capsule. Any other version is `template=unknown`: start and reconfigure
  refuse. A disk is made (create, or a start that would make a missing disk — R-U4-8) only from one https aarch64
  image with the approved digest (`image-digest-missing|-unapproved`, `image-arch-wrong`, `image-not-*`); a Lima
  digest failure is `image-digest-mismatch`.
- `scripts/lib/check-capsule-template` (stand-in limactl): 30/30. RED against the U3 runtime with the pin applied
  (`img-red.log`): 15 failures — notably the pre-pin capsule reads `template=stale` and `reconfigure` refuses
  (`base-image-changed-reprovision-required`): the exact hazard of applying the pin without versions.
- Real host: a fresh disposable capsule `u4img1` provisioned from the pin (`template v2`, digest in its `lima.yaml`,
  `audit=ok template=current`), booted, `apt-get install jq`, `docker run hello-world`, Compose: all OK
  (`img-guest.out`); destroyed. Fresh-identity `check-capsule-vm` 77/77 and (`--keep`) 76/76 + `check-capsule-recovery`
  19/19 on the pinned template (`.local/q`, own state; destroyed).
- Existing capsules: `brigid1`/`brigidv` records, configurations and `brigidv`'s `verify.disk` are byte-identical
  before and after (digests in `image-pin.md`); copies inspected by the new runtime read `audit=ok template=current`.
  Nothing under `.local/cvm` was written.

## Freeze record (C-U4)

Formatted, linted (no hints; all host-boundary and template checks in the lint step), built `--pedantic`:

| File | sha256 |
|---|---|
| `test/integration/Lockstep/PhaseGateTest.hs` (A-U3-1) | `f4a3df6804bf52afefacfad4ef1e7e9a35125c74dcf30ecaa00fbdeae942967d` |
| `test/integration/Lockstep/PhaseGateWideTest.hs` | `84371398b713b22804d52eafdf5894db87229429a1cdeac18080c38e6f27d34c` |
| `test/unit/Lockstep/Kernel/PhaseGateWideTest.hs` | `d17fadead2f9ea669ce50614e65f3fb7e195930c49fd73a3b0512711599c0115` |
| `test/integration/Main.hs` (additive: `PhaseGateInvariantTest.invariantGaps`, `PhaseGateWideTest.tests`) | `f4a69232aadfe6926751a7cc36c859928c2108bf1467d25b9d7851350eaefd70` |
| `test/unit/Main.hs` (additive) | `10a751c83a2878e1d0fa330fba415bae14eb23999d1a6d2a3488c5a6747b24ba` |
| `scripts/lib/check-host-boundary-effective` (A-U3-2) | `d5b373a04d6e3495198b1c9b295917b60fc851b58386a2a41911d889c3458ba5` |
| `scripts/lib/check-host-boundary-effective-u4` | `de41c2ab0ca9dab92a70c4026f02fb0b607db5389db3eb654b5963f10c781d9c` |
| `scripts/lib/check-pf-attest-helper` | `83f7a8ec02fb701646c87fdfe18d211975e96913a5d35e0ea65d2087051cd883` |
| `scripts/lib/check-capsule-template` | `a13c5df5fac972b7bdf5eac2ecae8226a1339f3c6b1518d84656beb8c40df89a` |
| `test/integration/Lockstep/PhaseGateInvariantTest.hs` (U3, unchanged; `invariantGaps` now registered) | `c0768b325b9024cb761f4b16ad31d06b4be065f5cc4e162d63d03d8b9ceab9ef` |

Disclosed fixture slips, all corrected before these digests (no assertion weakened): a plan title with a space made
an invalid idempotency key (`movedOut`); in the container (root) `uid 0` was the capsule uid (Q5) and GNU `stat -f`
reads the filesystem (helper); my own `grep` treated `/*` as a regex and a failure-fixture file name was wrong
(helper check); the template stand-in did not model the disk Lima makes at start (added with R-U4-8).

## Allowed paths

`src/Lockstep/{Kernel/PhaseGate,Application/Tasks,Application/Plans,Application/Dispatch}.hs`; the test files above;
`scripts/capsule/{host-boundary-effective,pf-attest-helper,lima-capsule.yaml,lima-capsule-images-v1.yaml}`,
`scripts/capsule-runtime`, `scripts/lib/{check-step,check-d11-host}` and the new checks; `docs/gates/P6-U4/**`.
Rollback: the branch; no migration.
