# Gate D D-11 — readiness after Update 5 (§7)

**D-11: BLOCKED** on the attended D6-SEC installation (`d6-sec-decisions.md` §C). No software blocker is known
between that installation and the real qualification. Nothing here marks D-11 passed.

## What changed in the procedure (`scripts/lib/check-d11-host`)

| Change | Why |
|---|---|
| The capsules are made and run by the **installed release** through the **sudoers rule, noninteractively** (`sudo -n -H -u _lockstep_capsule -- /usr/local/libexec/lockstep/scripts/capsule-runtime --state <boundary state>`) | the same path the helper uses; U4's script used the repository runtime with the owner's own sudo |
| `--release SHA256` (install-runtime's output) and `--exchange ABS_DIR` (the owner's run exchange) required | the release qualified is the one installed; the helper's exchange is the one installed |
| V0c negatives require sudo's own refusal (`sudo: …`); a V0c with a hostile caller PATH/BASH_ENV; V2b checks every host agent of `d11a` in this Lima home, by uid | review R-U5-B7 (they could pass vacuously) |
| Premise to measure: Lima's host agent arguments contain its instance directory (`--pidfile …/lockstep-NAME/ha.pid`); the helper and attestation identify host agents that way (R-U5-B6). If not, V15 fails closed (`no host agent runs`) | measured by V2b/V15 |
| **V0c** the installed manifest digest is that release; the rule runs it without a password; the rule does **not** run the repository runtime nor the runtime on another state | the sudoers line and the layout, measured |
| **V0** in two parts: the policy alone (dedicated helper state, no capsule configuration), then the whole chain once the helper runs a version 2 configuration | the attestation now binds the execution identity (U5-D) |
| **V15** the real `control-helper --runner` with a version 2 configuration for `d11a`/`d11b`; one signed run-write travels Supervisor channel → helper → sudo → installed runtime → `d11a`; its tree comes back; the guest user is measured | the trusted invocation chain, on the real host |
| V3c's unconfined control uses the repository runtime as the owner (version 1) | the control must not be the boundary user |
| Teardown removes the D-11 capsule configuration with its capsules | V10's post-reboot attestation is then the policy's |

The boundary-user identity the script expects (`_lockstep_capsule`) is the helper's, the sudoers line's and the
anchor's (`user _lockstep_capsule`). The uid is whatever the installation allocated; nothing hard-codes it (pf resolves
the name at load, the attestation resolves it with `id -u`).

Unchanged and still required: two disposable capsules and the isolation test (V9, D6-SEC-6); V1–V8; V11 drift and the
state kill; V12 preflight refusal; V13 (DNS) and V14 (ICMP) **reported separately from the TCP/UDP results** against the
owner's D6-SEC-3/-4 choices; the reboot (V10, by hand); the two hand measurements (R-U4-11 NAT control; a missing
anchor's read exits non-zero).

Verified now: `bash -n` clean; refuses without `--attended` (exit 64) and without `--release` (exit 64) before any
`sudo` (`.local/evals/phase-06-u5/` transcript in the packet). Not run otherwise (it needs the installation).

## Model-free evidence that stands in until then (not D-11)

| Check | Result |
|---|---|
| `check-capsule-boundary` (container, real uid separation, real installer/helper/runtime/attestation) | 107/107; RED against `1a07d81`: 51 of 107 fail |
| `check-host-boundary*`, `-effective*`, `check-pf-attest-helper`, `check-capsule-template` | unchanged, in the lint step (full check) |
| `BoundaryHoldTest`, `UpdateThreeReviewTest` (Supervisor holds on a failed attestation) | full integration run |

## Exact run order on the day

D6-SEC §C steps 0–12 → `check-d11-host … --release …` (V0c, V1, V2, V0, V0b, V15, V2b, V3–V9, V13, V14, V11, V12) →
the two hand measurements → reboot → V10 by hand → record results against N1–N8 (ICMP and DNS separately).
