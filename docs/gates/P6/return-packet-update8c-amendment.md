# Return packet: Phase 06 Update 8C amendment (final pre-qualification)

## Identity

| Item | Value |
|---|---|
| Basis | `phase-6` at `7d502d5` |
| Amendment commit | `74797efd96dbbf7609a03aca0a22beeaab2a11b3` (code and documents) |
| Final revision | the `docs(update8c-amend)` commit after `74797ef` (this packet only) |
| Privileged package | **unchanged**: package commit `8ad26e5`, runtime release `u8b-8ad26e5`. No file of `docs/gates/P6-U8B/package-manifest.md` was touched, and the preparation at `74797ef` verifies every package digest. |
| Haskell and runtime | **unchanged** since the last full regression `7ad7006`. No change in `src`, `app`, `test`, the build configuration, the image, `control-helper`, `service`, `capsule-runtime` or `helper-capsule.sh` (`.local/evals/phase-06-u8c-amend/unchanged-basis.txt`). |
| Host effects | none. Nothing installed, no pf, launchd or sudoers change, no reboot, no provider use, no Caesura. |

## 1. F-U8C-1: qualification completeness

**The defect is reproduced.** The 8C `q_d11_disposition` returns `eligible` for `PASS SMOKE` + `PASS V21`, and for the
same with an added `UNKNOWN` scenario (`red-8c-library.txt`).

**The correction.** `scripts/lib/d11-inventory.tsv` is the mandatory inventory.
- It is derived from `d11-plan-v4.md`, `check-d11-host`'s 8/8B header and `obligations.md`.
- It has 47 attended criteria and the post-reboot V10. Each count is the exact number of lines the harness emits for
  that criterion on the lifecycle's own arguments, so each line is one subcriterion.

`q_check_results` (in `qualification-lib.sh`) fails closed on any of these:
- missing or short evidence;
- a malformed line or an unknown disposition;
- a FAIL, BLOCKED, NOT_RUN or INCONCLUSIVE line;
- an unknown scenario;
- a disposition the criterion's class does not allow, for example a MANUAL line where a PASS is due, or an
  ACCEPTED_RESIDUAL outside V14;
- a contradiction: mixed outcomes, more lines than the criterion has, or a duplicated line;
- V11e MEASURED without the unreachable V11m behind it;
- a harness **exit status or terminal verdict line** that is not the one its results give. The attended run must be
  `INCOMPLETE`, exit 1, with only V0d, V16, V10 and V17 outstanding.

**Post-reboot.** The run must be the complete V10 disposition: 11 checks, exit 0, `VERDICT PASS`.

**The final verdict.** `q_final` decides again from the sealed evidence:
- the attended results, with the sealed verdict;
- the owner's two observations;
- the boot-session change;
- the post-reboot results;
- the seals.

A post-reboot pass therefore cannot complete incomplete attended evidence. `check-qualification-lib` I1 holds the
inventory and the harness to the same scenarios.

## 2. F-U8C-2: credential-safe evidence export

**Separation.** D-11's helper state (channel keys, the runner key) and the V3c control capsule's state are now in
`.local/qualification-state/<ID>/` (0700), outside the evidence. `resume` uses them after the reboot, and nothing
deletes them early.

**Export.** `scripts/capsule/d6-sec-qualify export [ID]`, which also runs automatically at the end of `resume`.
- It is an allowlist of the lifecycle's own files and the evidence trees, with regular files only.
- Excluded by name or path: links, key files, credential-named files, helper and Lima state, unsafe names, and the
  owner's host data.
- Every file is content-scanned for private-key blocks, provider tokens, and the literal values of this
  qualification's own keys.
- The result is a 0600 `<ID>-evidence.tar.gz` holding `EXPORT-README.txt`, `EXPORT-MANIFEST` and
  `EXPORT-EXCLUDED.txt`.

**Regression.** E1–E9 plant representative credentials: channel keys, an SSH key, a token file, an RSA block, an
`sk-ant-` line, key values inside logs, a link to a key, and a tab-named decoy with a link to AWS credentials. The test
then unpacks the real archive and asserts that none of them enters it. Details: `docs/gates/P6-U8C/evidence-integrity.md` §4.

## 3. Operational restriction (§4)

`u8c-admission` (V21) refuses a capsule or verification capsule whose record is not `disposable yes` (tests A1–A3).
R7, persistent guest execution before admission, **stays open and tracked** (`residuals.md` item 4). A passing
qualification does not authorize unattended execution in persistent capsules.

## 4. Regression evidence (`.local/evals/phase-06-u8c-amend/`, sealed)

| Evidence | Result |
|---|---|
| `check-qualification-lib-host.log` (macOS, bash 3.2) | 177 checks, 0 failures |
| `lint-4.log` (dev container: the whole lint and static-check step) | passed. `check-qualification-lib` 0 failures; all 19 static checks 0 failures. |
| `prepare/` (at `74797ef`, clean tree) | passed: manifest digests, `bash -n`, 12 checks |
| `start-plan.txt` | the plan at `74797ef`; the state path is outside the evidence |
| `red-8c-library.txt` | RED: the 8C library accepts the counterexamples |
| `lint-1.log` … `lint-3.log` | earlier runs. `lint-1` stopped on the forbidden-facility scan (a `.ssh/` path pattern), which was removed; `lint-2` and `lint-3` passed before the review fixes. |

A full `scripts/check --integration` was not rerun, because the Haskell and runtime content is unchanged since `7ad7006` (§3 of the amendment).

## 5. Independent review

Details: `docs/gates/P6-U8C/amendment-review.md`.

- **Review.**
  - No HIGH.
  - One MEDIUM, fixed: a tab-named decoy could smuggle a linked credentials file into the export.
  - Five LOW, fixed: removed state, counted rather than identified subcriteria, owner host data, locking, an untested
    refusal.
  - INFO: one fixed, the rest recorded.
- **Re-review.**
  - It counted every success path of the harness by hand: all exact counts match.
  - No HIGH or MEDIUM remains.
  - Two LOW, fixed: V6 lines identical when the LAN gateway is a fixed private destination, and the `abandon` lock.
  - Two INFO, fixed; the rest recorded.

## 6. Commands for the owner

After approving v4.2 (`docs/gates/P6-U8C/decision-packet.md`):

```sh
scripts/capsule/d6-sec-qualify start       # install (sudo) + attended D-11 + two questions; optional first: start --plan
# only if its NEXT line says so: reboot the Mac, log in
scripts/capsule/d6-sec-qualify resume      # post-reboot V10, final verdict, seal, and the return archive
scripts/capsule/d6-sec-qualify export      # (re)make the credential-safe return archive at any time; or: export <ID>
```

- **Return archive:** `.local/evals/phase-06-u8c/exports/<ID>-evidence.tar.gz`. Send this file, not the
  qualification directory.
- **Before `start`:** keep one owner container running (`personal-site-preview-1`).
- **Operational state:** `.local/qualification-state/<ID>/` stays until the qualification is final; remove it yourself
  afterwards.

Procedure details: `docs/gates/P6-U8C/operator-procedure.md`.
