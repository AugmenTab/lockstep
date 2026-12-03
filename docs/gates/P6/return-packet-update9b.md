# Return: Phase 06 Update 9B — D-11 execution unblock

| Item | Value |
|---|---|
| Basis | `61cd372` |
| **Final revision** | Code `76254ad` (commits `db8bbfe`, `a12b5c9`, `76254ad`). This record is the commit after it. |
| Files changed | `scripts/lib/qualification-lib.sh`, `scripts/capsule/d6-sec-qualify`, `scripts/lib/check-qualify-noninteractive`, `docs/gates/P6-U8C/operator-procedure.md` (§6) |

## Installed package (unchanged)

- **Installed release:** v4.2, package `8ad26e5`, release `u8b-8ad26e5` (release-manifest `3c8ee8ae…`).
- **Installed rules:** file `8365fc93…`, the child's `ba644750…`.
- **Untouched files:** `git diff --quiet 61cd372 76254ad` over every privileged package file, the manifest and `d11-inventory.tsv` finds no difference.
- **Preparation at `a12b5c9`** (`.local/evals/phase-06-update9b/prepare-2/`):
  - **13/13 PASS**, with `PASS manifest`.
  - The installed rules file is exactly this package's.
  - `PASS host-boundary-effective`: the effective-policy attestation of the installed v4.2.
  - Code changes after that were one message string and a doc row. The affected regressions were re-run (below).
- **Enforcement:**
  - The unprivileged view shows `com.lockstep.pf-enforce` loaded, last exit code 0, and the attestation passing.
  - The root-only `lockstep-pf-enforce --check` was not run by me (no password). The owner's `start` checks enforcement as part of D-11.

## Corrections

- **F-U9A-2 (`secd`):**
  - **The rule.** `/usr/libexec/secd` joins the fixed list of verified agents. It is exempt only when its argv is exactly that path **and** the running pid passes `codesign --verify -R='anchor apple and identifier "com.apple.secd"'`. There is no generic Apple-signed exception, and the classification grants no authority.
  - **One rule everywhere.** The list exists once (`q_boundary_workloads`). `host_quiet_refusal`, the noninteractive baseline, `q_fault_exposure` and D-11's `fault_exposure_now` (before and after authentication, at V11 and V11b) all use it.
  - **Unchanged elsewhere.** Complete enumeration and the fail-closed behaviour are unchanged. The dedicated account's credential separation is unchanged too: no rule, file, environment variable or sudoers entry was touched.
- **F-U9A-1 (installer precondition):**
  - **The check.** Before the frozen installer runs, the lifecycle checks the boundary user's processes.
  - **Only verified agents running:** it names the attended `sudo launchctl bootout user/401` as the documented precondition (operator procedure §6). It never runs that command itself.
  - **Any other or unverifiable process:** it says to stop that process, with no bootout suggestion.
  - **Already installed:** this path skips the installation, so no cleanup is needed.
- **F-U9A-3 (truthful outcome):**
  - **How it is decided.** `q_install_outcome` decides from the installer's own evidence (its evidence directory and its anchored RESULT/REFUSED lines) together with the exit status. The outcomes are not-run, refused, failed-unchanged, failed-restored, recovery-required and uncertain.
  - **No false restore claim.** A sudo failure before the installer runs is reported as `not-run`, never as a restore.
  - **Uncertain cases.** A kill, a deadline, or an evidence directory without a log is `uncertain`: the run exits 2 and must be abandoned after checking the enforcement.

## Regression

- **`check-qualify-noninteractive`:** 227 PASS, 0 FAIL, on bash 3.2.57 (`check-qualify-noninteractive-final.log`). The new B1–B10 cases cover:
  - `secd` verified, unverified, impersonated through argv, signed with the wrong identity, and with its identity unavailable;
  - the four agents together, and the four beside an unexpected workload (still blocks the policy loss);
  - enumeration unavailable;
  - the F-U9A-1 check;
  - every installation outcome, including both real installer logs (installed, refused).
- **`check-qualification-lib`:** 0 failures.

## Boundary-process classification on the host

Read-only preflight using the committed lifecycle's own functions (`preflight-final.txt`):

| Check | Result |
|---|---|
| `distnoted`, `lsd`, `cfprefsd`, `secd` | all four verify as Apple's |
| Workload | none |
| Fault exposure | none |
| `host_quiet_refusal` | passes |
| `installed_package_refusal 8ad26e5` | empty: the installed v4.2 is recognised, so there will be no reinstall |

The gate no longer refuses because of `secd`.

## Independent review

Details are in `docs/gates/P6-U9/review-update9b.md`.

- **Review:** 1 HIGH (a missing log was taken as "nothing changed"), fixed. 5 LOW: 4 fixed, 1 residual (fixture coverage on a host that has v4.2).
- **Re-review:** no HIGH or MEDIUM. 2 wording LOW, fixed.

## Owner command for D-11

Run this in a genuine terminal window, not Claude Code's `!` prefix:

```sh
scripts/capsule/d6-sec-qualify start
```

It recognises the installed v4.2 and runs D-11 (with V21 and the policy-loss fault on disposable capsules), then the two observations. It never reboots. Reboot only if its `NEXT:` line says so, then run `scripts/capsule/d6-sec-qualify resume <ID>`.

Phase 06 and D-11 are not accepted. Caesura has not been started.
