# Update 9 — independent review of the noninteractive qualification

**Scope.** Commit `64cd474` against `bba0072`. The review was read-only, against the Update 9 handoff §3, §5, §7, §8
and §10.

**What it confirmed holds:**
- There is no second, weaker acceptance path. `observe` only moves `pending-owner` to `awaiting-reboot`. `resume` still
  goes through the unchanged `q_resume_refusal` and `q_final`.
- Same-boot `V10S` lines can never satisfy the post-reboot V10 rows.
- Without `D11_NONINTERACTIVE`, the attended behaviour of `check-d11-host` is unchanged.
- There is no record-key collision.

## Findings and dispositions

| # | Sev. | Finding | Disposition |
|---|---|---|---|
| H1 | HIGH | The lifecycle ran D-11 under `bounded 21600`. A deadline, or a signal to the group, could kill D-11's own restoration inside the fault window. That would leave the enforcement daemon booted out with the disposable capsules exposed. | **Fixed.** No outer deadline around D-11, as in the attended run. In noninteractive mode, `check-d11-host` routes INT, TERM and HUP through `trap cleanup EXIT`. After D-11 returns, the lifecycle checks `launchctl print system/com.lockstep.pf-enforce` and `lockstep-pf-enforce --check` itself. If either fails it records `RECOVERY_REQUIRED` with the exact command. |
| M1 | MED | "Persistent" restoration authorization was inferred from the text of `sudo -l`. sudo applies the last matching entry, so the text can mislead. `check-d11-host` also trusted the environment variable. | **Fixed.** It is decided empirically with `sudo -n -k`, which ignores any cached credential: `/usr/bin/true`, plus the restoration's read-only commands (`launchctl print`, `lockstep-pf-enforce --check`, `pfctl -s info`). The lifecycle does this before any mutation. `check-d11-host`'s fault gate repeats it itself (`restore_auth`). The listing is kept for the record only. |
| M2 | MED | A fault stage deferred at D-11's gate was reported as FAILED ("a fix needs a new package"). | **Fixed.** A new `q_d11_fault_deferred` returns ok only when both hold: every negative line is the gate's NOT_RUN of a fault scenario, and the rest is complete under the unchanged `q_check_results` against the inventory without the fault rows. The run is then BLOCKED (stage `fault`). It is never eligible: `q_d11_disposition` and `q_final` are unchanged. |
| M3 | MED | Mutations could start on a cached timestamp. The many `sudo -n` calls would also refresh it, which is close to keeping sudo alive. | **Fixed.** In noninteractive mode, root means `sudo -n -k` only, so a cached timestamp is never used or refreshed. The installation and D-11 also need the restoration authorization above. |
| L1 | LOW | The F-U9-1 exemption matches argv. A process already running as `_lockstep_capsule` could spoof it. | **Residual (recorded).** Only the installed runtime, its Lima children, or root can run as that user, so a spoof presupposes a compromised boundary. Every other process still refuses. Hardening option: require ppid 1 and check the executable (`lsof -p PID -d txt`). |
| L2 | LOW | `q_v0d_auto` passed when a variable was kept again after `!env_keep`. | **Fixed.** |
| L3 | LOW | The idle helper was stopped before the build and preparation results were known. Activity counted only runtime processes. | **Fixed.** The helper is stopped only immediately before an installation that will run. Activity now includes `guest-exec`, `u8c-admission`, `check-d11-host` and `capsule-control-smoke`. |
| L4 | LOW | `v16-automated = same` is strict: any change in the owner's other workloads during the run withholds the intermediate disposition. | **Accepted.** It is deliberate: preservation is never assumed. Each change is named in `observations/v16-host-compare.txt` for the owner's review. |
| L5 | LOW | `observe` writes the record after the automatic export. | **Fixed.** It exports again on exit. |
| L6 | LOW | The new trees carry the main pf rules and the owner's container and VM command lines. | **Accepted.** No authentication material. Raw `sudo -l`, `sudo -V` and socket tables are excluded by name, and every exported file is content-scanned by `q_export_scan`. |
| L7 | LOW | Auto-selection could probe an arbitrary owner container. | **Fixed.** Only `personal-site-preview-1`, the one the earlier updates already probe, or `--owner-container`. Otherwise D-11 is BLOCKED. |

## Re-review of the fixes

**Result.** No HIGH or MEDIUM remains. H1, M1, M2, M3, L2, L3, L5 and L7 were each confirmed fixed.

**What the re-review confirmed:**
- **`sudo -n -k CMD`** ignores cached credentials and does not refresh them.
- **The trap change** is guarded, so attended behaviour is unchanged.
- **The H1 post-check** can only add RECOVERY_REQUIRED, never a PASS.
- **`q_d11_fault_deferred`** can make nothing eligible and hides no real failure.

**Three LOW points:**

| # | Finding | Disposition |
|---|---|---|
| RR1 | A second signal during `cleanup` could cut the restoration short. The orchestrator's own interrupt path skips the post-D-11 check. | **Fixed.** In noninteractive mode, `cleanup` first ignores INT, TERM and HUP. The interrupt message now says the enforcement was not checked and that `abandon` shows `--check`. An outer SIGKILL cannot be handled: residual. |
| RR2 | Only the read-only forms of the restoration commands were proven. | **Fixed.** `sudo -n -k -l` now also checks the exact restoration command lines (`launchctl bootstrap …`, `lockstep-pf-enforce --apply`, `pfctl -O -f`), in the lifecycle and at D-11's gate. |
| RR3 | D-11 has no overall time limit, so it depends on its own per-step bounds. | **Residual (recorded).** This is deliberate (H1): an outer kill is the greater risk in the fault window. The per-step bounds were not re-audited in this update. |

**Regression.** `scripts/lib/check-qualify-noninteractive` was extended with L10 (M2), L3 (L2), S2 (H1, M1, M3) and
N1b (L7). It reports 134 passes and 0 failures on macOS, bash 3.2. `check-qualification-lib` and `check-d11-lib`
still pass.
