# Gate D D-11 — host isolation qualification (Update 4 §6)

**D-11: BLOCKED** until D6-SEC is approved and installed. Nothing here marks it passed. Fixture results show Lockstep
reacts correctly to what the host reports; they do not show that the host enforces anything.

## Model-free (run now; all in the lint step, host bash 3.2 and the Linux container as root)

| Check | Result |
|---|---|
| `check-host-boundary` (C-P6.10b, frozen) + `-review` | 42/42, PASS |
| `check-host-boundary-effective` (U3, amended A-U3-2) | 45/45 |
| `check-host-boundary-effective-review` (R-U3, frozen) | 8/8 |
| `check-host-boundary-effective-u4` (§3.5 Q1–Q10) | 25/25 |
| `check-pf-attest-helper` (root helper ↔ attestation) | 15/15 |
| `check-capsule-template` (image pin) | 30/30 |
| `BoundaryHoldTest`, `UpdateThreeReviewTest` (Supervisor holds work when the boundary is not shown) | in the full integration run |
| `check-d11-host` preparation | `bash -n` clean; refuses without `--attended` (exit 64) and without `--icmp-policy` (exit 64) |

## Real host (prepared; BLOCKED)

`scripts/lib/check-d11-host --attended … --icmp-policy residual|block [--control-state DIR] [--lan6-address A]`,
run by the owner right after D6-SEC §C step 8. It uses the owner's own `sudo` (attended), never the narrow sudoers rule.

| Handoff §6 requirement | Step |
|---|---|
| Protected host-LAN services unreachable through the effective policy | V3 (listener on the LAN address) |
| …and the rule is what blocks (negative control) | V3 control (host reaches it); **V3c** an unconfined capsule (owner uid) reaches it |
| Listener created after guest start | V4 |
| Guest root cannot bypass | V5 (iptables flush, default policy, route) |
| Private destinations | V6 (gateway, 10/8, 172.16/12, 100.64/10, 169.254.169.254) |
| IPv4 and IPv6 negative controls | V3–V6 (IPv4); **V6b** guest IPv6 routes measured, `fd00::1`, `fe80::1`, `::1`, and the host's IPv6 address if given |
| DNS per policy | **V13** public names resolve; the host's own name measured (D6-SEC-4 residual) |
| ICMP per policy | **V14** host and gateway echo: blocked (D6-SEC-3 a) or measured residual (b) |
| Public development downloads, DNS | V7 (`apt-get update`, HTTPS) |
| Guest Docker and Compose | V7 |
| Host control and provider credentials protected | V8 (gateway ports 5432, 8320, 22; guest environment scan) |
| Two capsules isolated (M5) | V9 (address, forwarded SSH port) |
| Missing/altered host policy blocks unattended dispatch | V11 (flushed anchor → attestation FAIL), V12 (unattended preflight refuses); Supervisor hold: `BoundaryHoldTest` |
| Host restart and reboot | V10 (manual: reboot, then attestation PASS within 60 s; helper kickstart) |
| Attestation failures stop new unattended work at the safe boundary | V11/V12 + `BoundaryHoldTest` (one execution boundary) |
| The helper's snapshot is pf's own view | **V0b** (main ruleset vs `sudo pfctl -s rules`) |
| The hostagent runs as the boundary uid (M4 premise) | **V2b** |
| States opened during a gap do not survive a restore | V11 restore kills states to private ranges (R-U4-9) |

Measurements the review asked for, to add by hand in the same session (they change pf, so they are not scripted):
- **R-U4-11:** with a temporary `nat on lo0 from any to 192.168.1.197 -> (lo0)` loaded in a scratch anchor, repeat
  V3; it must stay refused. Remove the scratch anchor after.
- `pfctl -a com.apple/nonexistent -s rules` exits non-zero (the helper relies on it to record unreadable).

## Phase 5 baseline (§6)

The U3 run's 75/76 (`L2 first-time provision`: `vmq1` pre-existed) stays in the record. New clean results, with a
genuinely fresh identity (a copy of the candidate `scripts/` in `.local/q` with its own `.local/cvm`; `vmq1` in the
owner's `.local/cvm` not touched, not deleted), on the pinned template:

| Run | Result |
|---|---|
| `check-capsule-vm` (cold, destroys after) | **77/77** (`p5-capsule-vm-fresh-2.log`) |
| `check-capsule-vm --keep` then `check-capsule-recovery` | **76/76** and **19/19**; the disposable capsule destroyed after (`p5-capsule-regressions.log`) |

An earlier attempt from `.local/u4-cvm` failed at create: Lima's 104-character socket-path limit (107 with that
path). Environmental; disclosed; rerun from the shorter path.

## Outstanding host and reboot requirements

D6-SEC-1..6 decisions; the §C install (owner `sudo`, attended); E-U4-1 (Supervisor launches the runtime as the
boundary user) before unattended Caesura; D-11 V0–V14 attended; one reboot for V10.
