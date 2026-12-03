# Gate D D-11 — host isolation qualification (Update 3 §6)

**D-11: BLOCKED** (the boundary is not installed; D6-SEC awaits the owner). Nothing here marks it passed.

## Model-free fixture qualification (done)

| Check | What it shows | Result |
|---|---|---|
| `scripts/lib/check-host-boundary` (C-P6.10b, frozen) | the anchor-digest attestation against a stand-in `pfctl` | PASS (lint step) |
| `scripts/lib/check-host-boundary-review` (R-P6.10b, frozen) | anchor naming and uid identity | PASS |
| `scripts/lib/check-host-boundary-effective` (U3, frozen) | the **effective** policy from the root snapshot: freshness and trust, enabled, anchor reached, nothing deciding first, no skipped interface, the rules for the capsule uid, the table's ranges, drift detected on the next check | 34/34 PASS (host bash 3.2; Linux container as root) |
| `BoundaryHoldTest` (U3, frozen) | the Supervisor refuses new unattended work and holds active fixes when the boundary is not shown; it resumes after | 3/3 PASS |

**These do not pass D-11.** They show that Lockstep's side reacts correctly to what the host reports. They do not show
the host enforces anything.

## Real host-enforcement qualification (prepared, not run)

`scripts/lib/check-d11-host --attended …` (refuses to run without `--attended`; `bash -n` clean). It maps one-to-one
onto the handoff's §6 list:

| Handoff §6 | Step |
|---|---|
| host-LAN service reachable before enforcement (negative control) | V3 control |
| same service inaccessible after | V3 |
| service starting after guest launch stays inaccessible | V4 |
| guest root cannot disable the host rule | V5 |
| other private destinations protected | V6 |
| guest DNS and public downloads work | V7 (`apt-get update`, HTTPS) |
| guest Docker and Compose work | V7 |
| provider credentials outside the guest | V8 (environment scan) |
| Supervisor Git and control channels protected | V8 (gateway ports) |
| two capsules isolated | V9 (address and forwarded SSH; also M5) |
| reboot and helper restart reconcile | V10 (manual, instructions printed) |
| effective-rule drift detected | V11 |
| unattended dispatch refuses when attestation fails | V12 (preflight); `BoundaryHoldTest` for the Supervisor |

Remaining privileged qualification: all of the above, attended, right after the D6-SEC install. Two parts can't be
scripted unattended: V10 (reboot) and the first `sudo` prompt.
