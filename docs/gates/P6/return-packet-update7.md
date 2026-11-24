# Phase 06 Update 7: return packet (D6-SEC v4 package)

**Verdict: the D6-SEC v4 installation package is ready for the owner's decision. Nothing is installed.** D-11 stays
BLOCKED until installation; Gate D is open. No privileged host operation, provider call, VM change or push was made
in Update 7. It was model-free work done unattended, without approval prompts.

Records: `docs/gates/P6-U7/`:
- `d6-sec-v4.md` (the package);
- `d11-plan-v4.md`;
- `review-findings.md` and `review-dispositions.md`;
- `files/` (the anchor, the enforcement configuration template, two LaunchDaemons, the newsyslog entry);
- `package-manifest.md` (digests).

## The required contents (Update 7 §4)

| Required | Where | State |
|---|---|---|
| Stage A's child-anchor persistence | `d6-sec-v4.md` §0, §A | the design rests on it; the attestation extension (former v3 §D) is **built** |
| Stage B's effective lo0 un-skip and exact restoration | §0, §A step 5, §F | the qualified method is the production method (`pf-enforce`), generated from live state |
| InternetSharing's lifecycle residue (D1) | §G; D-11 V16 | tolerated as growth; any change inside D-11's window fails |
| The observed DNS failure and its diagnosis | §0; `P6-U6A/e-u6a-1-stage-b.md` (`STOP_CONDITION_OCCURRED — FEASIBILITY_EVIDENCE_ACCEPTED`) | recorded, not converted to a pass |
| Qualified options-restoration procedure | §A, §F (`--remove`) | full-restating, parse-checked, verified, latched on any anomaly |
| Production attestation of lo0 filterable | §B | `interface-skipped`, plus the new `interface-unverified` |
| Explicit TCP/UDP negative controls | §E; D-11 V3–V9, **V3u (UDP)**, **V1c (blocked on lo0)** | built in `check-d11-host` |
| Approved DNS and ICMP residuals | §H | DNS (a), ICMP (b) `--icmp-policy residual`, as approved in Update 6 |
| Reboot and policy-loss recovery | §D; D-11 V10, V11, V11b | the daemon re-applies at boot and every 30 s; fail-closed in between |
| Connectivity categories (§3) | D-11 V18 | IP, DNS, HTTPS and LOOPBACK each recorded separately for the guest, the host and an owner container |

## What was built

- **`scripts/capsule/pf-enforce`** (new; root, LaunchDaemon). It puts the child in force, un-skips lo0 by a
  full-restating options-only load and verifies the result. It latches on any anomaly and kills host-to-private
  states after a child recovery. It never runs a main load, `-E` or `-d`, and never flushes outside the child.
  Its modes are `--check` and `--remove`.
- **`scripts/capsule/host-boundary-effective`**: the child placement (`com.apple/100.lockstep`) with the refusals
  `anchor-not-first`, `anchor-absent`, `snapshot-malformed`, `policy-unreadable` and `interface-unverified`. The main
  placement is unchanged.
- **`scripts/capsule/pf-attest-helper`**: `--anchor com.apple/100.lockstep`, `anchor-name`, `== apple-children`.
- **`scripts/capsule/host-boundary`**: accepts exactly the two placements.
- **`scripts/lib/check-d11-host`**:
  - new: V1b, V1c, V3u, V11 and V11b recovery through the daemon, V16 (InternetSharing and options), V17, V18,
    and `--pre-install-snapshot`;
  - V11 no longer reloads `/etc/pf.conf`.
- **`docs/gates/P6-U6A/files/e-u6a-1-options.sh`**: now accepts a snapshot with lo0 filtered; regression: a
  byte-identical restore file from S1b.

## Evidence

| Check | Result |
|---|---|
| `check-pf-enforce` (new; stateful stand-in modelled on S1b, pf's own table spelling) | **43/43** |
| `check-host-boundary-effective-u7` (new; measured S1b with the child placement) | **17/17** |
| `check-pf-attest-helper` (H7 child mode added) | **22/22** |
| Earlier attestation fixtures (U3 45, U4 25, U6A 12, review 8, host-boundary 42 + review 9) | all pass, unchanged |
| `check-d11-host` | `bash -n` clean; refuses before any sudo without `--pre-install-snapshot` (exit 64) |
| Full check `scripts/check --integration` (final code) | **all six steps PASSED: format, lint (every fixture above, in the container), build, unit 1131, no-live-model guard, integration 774 + backup/restore** (`.local/evals/phase-06-u7/u7-check-1.log`) |
| Independent review | 14 findings (1 High, 5 Med, 8 Low): all fixed except F11's race, which is mitigated (`review-dispositions.md`) |

## Not established (Update 7 §2)

- Effective blocking of guest TCP/UDP.
- Installation correctness.
- Reboot persistence.
- Indefinite stability.
- Gate D-11.

All are D-11's, after the owner's separate authorization.

## Limitations and residuals

`d6-sec-v4.md` §H: R1–R7.
- Dependence on lo0 filtering.
- A recurring re-skipper.
- The wildcard-order premise.
- The latch stops unattended work until the owner looks.
- pf's table spelling recorded at installation.
- A pre-existing gap, reported and not changed: `capsule-preflight` uses the unprivileged `host-boundary`, which
  cannot read pf on this Mac (M7). The Supervisor's path uses the root snapshot.

## Owner decision requested

**Approve D6-SEC v4 (`docs/gates/P6-U7/d6-sec-v4.md`, at the package commit named in `package-manifest.md`) for one
attended installation (§C, about 45 min), followed immediately by D-11 (`d11-plan-v4.md`), with the rollback (§F)
ready.** Nothing else is asked.
