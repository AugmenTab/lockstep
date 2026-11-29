# Return packet — Phase 06 Update 8C (final security admission and qualification readiness)

## For the owner, in one paragraph

- **R1 (HIGH) is fixed.** The deployed Supervisor now attests through the host helper over its authenticated runner
  channel. The helper answers with the decision its own per-run gate takes. The fix was independently reviewed:
  three reviews and a re-review, and **no HIGH finding remains open**.
- **Qualification is one lifecycle with one record:** `start`, then one deliberate reboot, then `resume`. The record
  is bound to:
  - the reviewed revision and package;
  - the installed identity;
  - the boot session.

  The evidence is sealed last and verified.
- **The live positive product admission (V21) is built into D-11.** The real Supervisor, configured as the deployed
  service, runs a scripted task to acceptance in the real capsules.
- **The full model-free regression is green.**
- **Nothing is installed.** The remaining steps are yours:
  1. decide (`docs/gates/P6-U8C/decision-packet.md`);
  2. run `scripts/capsule/d6-sec-qualify start`;
  3. reboot when it says so;
  4. run `scripts/capsule/d6-sec-qualify resume`.

## 1. Identity

| Item | Value |
|---|---|
| Branch | `phase-6` (local; not pushed) |
| Initial revision | `371a4d12654725f376f529563e8cd7a0d1e2bc82` |
| Tested revision (clean) | `7ad7006cbe638dac597d40cea75439520e1fef86` |
| Package commit | `8ad26e5` (`git log -1 -- docs/gates/P6-U8B/package-manifest.md`). The installer gives the runtime release `u8b-8ad26e5`. |
| Final revision | the `docs(update8c)` commit after `7ad7006`. It changes documents only, and adds no package, script or source file. |
| Authorization used | `.local/plans/phase-06_update8c.md`: implementation, model-free verification, independent review, packaging |
| Host effects | **none to host security state.** The only things started were disposable dev and PostgreSQL containers for tests, all removed. No pf, launchd, sudoers or installed-file change; no capsule of the owner's touched; no reboot. |
| Provider usage | zero; no Caesura |

**Commits since `371a4d1`:**
- `8ad26e5`: the implementation, the tests, the documents and the refreshed manifest;
- `c0a02ba`: formatting;
- `04cdd3a`: an hlint fix;
- `7ad7006`: the re-review fixes N1, N2, N4 and N5;
- the final documents commit.

## 2. R5 and Supervisor admission (F-U8B-1, F-U8B-3)

Design and evidence: `docs/gates/P6-U8C/supervisor-attestation.md`.

**Transport.**
- The runner operation is `attest-boundary`. It carries a challenge, no argument vector, and names no run.
- It is authenticated with the runner key, fresh within −120/+10 s, and replay-safe (`attest-seen`).
- The answer is bound to the request's id, challenge and time (30 s slack between the two clocks), its size (16 KiB),
  and the owner's configuration digest.

**Decision.**
- The helper answers with `capsule_admission_decision`, which its per-run gate uses too.
- `parseAttestation`, `boundaryDecision` and `heldPass` are unchanged.
- Holds are logged when they change.

**Configuration.** `scripts/service`:
- for a version 2 configuration, or a `capsule/` directory without one: `LOCKSTEP_UNATTENDED_HELPER_STATE`,
  `…_TRANSPORT=runner` and `…_CONFIG=sha256:<digest>`;
- otherwise, attended.

**Model-free evidence:**

| Evidence | Cases |
|---|---|
| unit `HelperAttestationTest` | 6 |
| integration `SupervisorAttestationTest` | 5. Real helper, adversarial stand-in. Real engine: admitted; loss before a pass, and loss inside a pass, at the per-step check; stopped helper; replacement. |
| `check-capsule-boundary` U8C | real helper, version 2 (real uid separation, root container), and the real Supervisor binary |
| `check-service-boundary` | 12 |

**On the Mac: BLOCKED until installation.** D-11 includes:
- **V21:** the real Supervisor, admitted through the helper, runs a scripted task to acceptance in the capsules. While
  the task is pending, a helper serving another configuration holds it twice, with nothing run.
- **V12c:** it holds during the authorized loss.
- **V12d:** it is admitted again after the verified restore.

V20 is now explicitly component evidence.

## 3. Qualification lifecycle and acceptance matrix (F-U8B-2)

- `scripts/capsule/d6-sec-qualify start | resume | status | abandon`; its decisions are in
  `scripts/lib/qualification-lib.sh`.
- Obligations and the combined matrix: `docs/gates/P6-U8C/obligations.md`.
  - V10 is now fully automated, including post-boot capsule operability and networking.
  - V16 and V0d are the owner's two questions, asked once.
  - V17 applies only at a rollback.
  - H13's established connection is V11e.
  - An unreconciled MANUAL line makes the run ineligible.
- `resume` refuses unless:
  - the record awaits its reboot (a failed run never resumes);
  - the boot session changed;
  - the revision is the recorded one, clean;
  - the package and every installed identity line are unchanged.
- The next step is printed from the actual disposition.

## 4. Evidence integrity (F-U8B-4)

`docs/gates/P6-U8C/evidence-integrity.md`:
- `scripts/lib/evidence-seal.sh` seals last and verifies nested manifests.
- Every operator script was converted to it.
- `check-evidence-seal` reproduces the 8B order and detects it.
- The Update 8B receipts are unchanged. Their known discrepancy (six nested `prepare.log` entries) is verified and
  recorded in `.local/evals/phase-06-u8c/u8b-evidence-verify.txt`.

## 5. Hardening (§8) and the remaining residuals

`docs/gates/P6-U8C/residuals.md`:
- S5 is fixed (`translation-loopback`, 14 cases).
- S8 is fixed (an allocation lock, records only, one holder per port).
- V19 is strengthened (own and B's live control ports, directly and via the gateway).
- H13 is fixed.
- R7 is partly fixed (no restart without admission).
- R5's live gate (LOW), H5, and residuals 1–16 are stated precisely. The reserved range is **not** claimed to be
  exclusive.

## 6. Independent reviews (§10)

Records: `docs/gates/P6-U8C/review-findings.md` (A, L, P) and `review-rereview.md`.

| Review | Outcome |
|---|---|
| A (transport and security) | no HIGH; R1 resolved in code |
| L (lifecycle) | two HIGH: L1 (another package's v4.2 counted as installed) and L2 (non-D-11 boundary capsules under the fault). Both fixed, re-review VERIFIED. |
| P (admission) | no HIGH. MEDIUM P1–P3 fixed. |

The re-review found no HIGH and confirmed that R1 is resolved. Its LOW findings N1, N2, N4 and N5 are fixed.

**Open, all LOW or INFO:** R5 live gate (P13), R7 (P14a), H5, A10, T3, P7, P10, L19, L20 (plists), N3, N6–N9.

## 7. Regression (§11)

**`scripts/check --integration` on the clean revision `7ad7006`: ALL PASSED** (`.local/evals/phase-06-u8c/check-4.log`):
- format;
- lint and static checks, every new check included;
- build `--pedantic`, with `check-capsule-boundary`, 0 failures;
- unit: **1138**;
- the no-live-model guard;
- integration: **781**;
- backup/restore.

Earlier runs, kept as evidence:
- check-1: a format slip;
- check-2: an hlint hint;
- check-3: one failure in the frozen P3.1 `ControlHelperTest` ("journal lacks start/end").
  - It is a race between the pane helper's result file and its journal line, in code this increment did not change.
  - It did not recur in check-4.
  - The test is frozen, so it was not edited. The helper's order (result, then journal `end`) is the crash-safe one.
  - It is reported for the Planner as an existing flaky test.

## 8. Package and installation readiness (§9)

- The manifest was refreshed (`host-boundary-effective`, `capsule-runtime`) and committed in the package commit
  `8ad26e5`.
- The preparation passes and its evidence verifies after it returns
  (`.local/evals/phase-06-u8c/prepare-manifest-2`).
- The installer is unchanged: root-only stage, integrity, refusal, verified revert, `UNFINISHED` marker.
- The lifecycle adds:
  - a package-bound "already installed" check;
  - quiet-host checks before the installation and before D-11, and again before the fault;
  - a refusal on the marker;
  - recovery stages;
  - interruption and `abandon`.

## 9. The owner's commands

```sh
scripts/capsule/d6-sec-qualify start          # optional first: scripts/capsule/d6-sec-qualify start --plan
# reboot only when its NEXT line says so
scripts/capsule/d6-sec-qualify resume
```

Details, prompts, and what to do if anything stops: `docs/gates/P6-U8C/operator-procedure.md`.

## 10. Acceptance matrix (U8C)

| ID | Requirement | Status |
|---|---|---|
| U8C-01 | Production Supervisor attestation transport | **PASS** (implemented, reviewed) |
| U8C-02 | Authenticated container-to-helper path verified | **PASS model-free** (real helper and binary, U8C-A/C); real container on the Mac: **BLOCKED** (V21) |
| U8C-03 | Positive and negative model-free Supervisor admission | **PASS** |
| U8C-04 | Security-loss disposition and recovery | **PASS model-free**; on the Mac V12c/V12d **BLOCKED** |
| U8C-05 | Durable qualification identity | **PASS** (implemented, tested decisions) |
| U8C-06 | Actual reboot identity change required | **PASS** (R2) |
| U8C-07 | Combined qualification verdict | **PASS** (implemented) |
| U8C-08 | Manual obligations reconciled | **PASS** (`obligations.md`) |
| U8C-09 | Live-host positive admission prepared | **PASS (prepared)**; its result **BLOCKED** until installation |
| U8C-10 | New manifests verify after completion | **PASS** (`check-evidence-seal`; preparation evidence verified) |
| U8C-11 | Remaining findings corrected or dispositioned | **PASS** |
| U8C-12 | Exact candidate independently reviewed | **PASS** (A, L, P at the uncommitted candidate; re-review at `8ad26e5`; N fixes at `7ad7006`) |
| U8C-13 | Full model-free regression green | **PASS** (`7ad7006`) |
| U8C-14 | Consolidated owner procedure | **PASS** |
| U8C-15 | Return packet and retrospective | **PASS** |

**Implementation complete; operational qualification not performed** (it needs your authorization).

## 11. Recommended owner decision

**Approve D6-SEC v4.2 as packaged at `8ad26e5`**, accepting the residuals in `decision-packet.md` §2. Then run the
two commands of §9. Gate D acceptance and Caesura stay behind a passing qualification.

## 12. Evidence archive

`.local/evals/phase-06-u8c/`, sealed with `SHA256SUMS`. It holds:
- the check logs;
- the preparation runs;
- the 8B verification;
- the targeted unit and integration test logs.

It holds no key or credential. The retrospective is `.local/retros/retro-06_update8c.md`, and `retro-06.md` has an
appended entry.
