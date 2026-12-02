# Phase 06 Update 11 — Caesura Acceleration: return packet

Date 2026-12-02 · branch `phase-6` · single Implementer · no Planner role taken; nothing self-accepted; D-11 not
declared passed (its historical failures stand); Gate D not claimed.

## Outcome

**Ready for the attended Caesura trial, and blocked only on owner inputs.** The QEMU restricted-proxy backend is built
and qualified (D-11R attended class). A genuine model-free Work Unit was accepted through the production path with
the boundary **required**. Caesura did **not** start: its PRD, architecture, repository basis and first milestone are
recorded as MISSING in every Phase 06 record, and §17.1 forbids inventing them. Escalation reasons: a missing
prerequisite, plus O6 and the final attended launch.

## What was built (M1–M5)

| | Change |
|---|---|
| M1 proxy (O5) | `scripts/runner/provider/egress-proxy passthrough --policy public --listen 127.0.0.1:N`: CONNECT to :443 by name only; host-side resolution; refuses loopback/private/link-local/CGNAT/ULA/multicast/v4-mapped/own addresses and mixed answers; connects to the checked IP (pinned). The default (allowlist, container listener) is unchanged. |
| M2 backend | `scripts/capsule-runtime-qemu` (a fork of the runtime) + `scripts/capsule/qemu-backend.sh`: one QEMU process per capsule (`restrict=on,ipv6=off`, one hostfwd 127.0.0.1→:22, one guestfwd→its own proxy, `-nodefaults -monitor none`), pinned image digest, qcow2 overlay, cloud-init seed, Lockstep-owned ssh config/key, snapshot/restore, cancel. Audit = running argv equals the recorded argv, plus a static policy check, plus the proxy's identity and liveness. Selected only by the marker `capsules/backend-qemu`; a capsule made by another backend is refused (no fallback either way). |
| Why a fork | `scripts/capsule-runtime` must stay byte-identical to the installed 8B privileged package (frozen `check-state-dir-u8a` D1; O2 "preserve"). It is unchanged at HEAD. Lima/pf stay inactive. |
| M3 admission | Capsule config **version 3** (`helper-capsule.sh`): `runtime-uid-accepted UID` (O6) and verify-capsule are required. Admission at helper start, before every run and for `attest-boundary` checks: config digest unchanged, uid, marker, both capsules `backend=qemu audit=ok network=restricted-proxy` (a stopped verification capsule: its recorded vector), and the snapshot present. `scripts/service` already makes any non-v1 config **BoundaryRequired** (digest-bound); no Haskell change. |
| M4 recovery | `start` on a running QEMU capsule whose proxy died restarts only that recorded proxy, then re-audits (found by D-11R F03). |
| M5 harness | `scripts/capsule/d11r-qualify` (D-11R attended class) and `scripts/capsule/caesura-attended-launch [--check\|--restore]`. |

## Qualification evidence (`docs/gates/P6-U11/`)

| Property (Update 11 §5) | Evidence | Result |
|---|---|---|
| Feasibility on this host (X1) | `x1/README.md` | PASS |
| Host filesystem and credential isolation | D-11R G (no host share or path, no credential env, no Claude config) | PASS |
| Host and private-network denial; resistance to guest root | D-11R G01 (38 targets, before and after guest root re-addresses, re-routes and flushes its firewall); a guest container | PASS |
| Confinement during host network churn | D-11R N01: 195 attempts, 0 connected; control 14/14 | PASS |
| Proxy fail-closed | D-11R F01–F04; X1 F01–F03 | PASS |
| Proxy address policy | `check-egress-address` (19/19); D-11R G02 (exact 403s) | PASS |
| Authenticated control | D-11R C01–C03, A03 (127.0.0.1 only) | PASS |
| Cross-capsule isolation | D-11R X01 | PASS |
| Cancel and cleanup | D-11R K01–K03 (cancelled in 10 s; QEMU and proxy gone; restart audited) | PASS |
| Complete product admission; a genuine accepted Work Unit; protected tests; canonical Git authority | `e2e/run2-final` (and `run1`): real helper (v3) + real service + browser; BoundaryRequired, `attest-boundary` pass; 6 runs in the Engineer's capsule, 4 verifications in the snapshot-restored capsule, none in the Engineer's; frozen test on the branch, main unchanged, no remote, Done by the human | PASS |
| D-11R runs | run1 (before fixes: 3 harness defects + the M4 defect; kept), run2 qualification pair 24/24, **run4 Caesura pair 27/27** | PASS |

Regressions: `check-live-proxy` against an image overlay with the new proxy 21/21. `scripts/check` step 1 PASS. Step 2:
all checks PASS (including `check-state-dir-u8a` 30/30, `check-r5-admission`, `check-service-boundary`, and
`check-qualify-noninteractive` run separately) **except a pre-existing failure** in `check-qualification-lib` C2–C8:
its `mktemp -d /private/tmp/…` is a macOS path that doesn't exist in the Linux check container (from `ebea50c`;
files not touched here; frozen, so not edited). Step 3 build + `check-capsule-boundary` PASS. Unit and integration
NOT_RUN: no Haskell changed (the e2e suite ran the built Supervisor).

## Not qualified / limits

- The unattended/reboot class (O3): QEMU processes do not survive a reboot, and no launchd job exists. Gate D needs it.
- The runtime runs as the owner uid (O6, below). Linux/Windows NOT_RUN. ICMP to 10.0.2.2 is answered by slirp itself.
- Side effects (X1): `ca-certificates` upgraded by brew as a qemu dependency. The OrbStack start auto-started the owner's
  `development-easy` stack (untouched; unreachable from capsules).
- State: `.local/u11/rt`, with Caesura pair `caesura-e`/`caesura-v` running (audited, snapshot taken) and qualification
  capsules `qeng1` (stopped) and `qver2`. The owner's `.local/control/capsule/config` (Brigid, v1) is untouched.

## Owner action (one)

O6: a dedicated unprivileged uid is not practical without an admin reinstall. The only such path is the root-owned
8B release plus sudoers, tied to the pf package. So the **owner uid is required** for the attended trial. The single
action covers that decision and the launch:

1. Put the approved Caesura **PRD** and **architecture** at `.local/u11/caesura/prd.md` and `.local/u11/caesura/architecture.md`
   (and have the repository folder ready to connect as the project).
2. Accept owner-uid execution: `echo 501 > .local/u11/caesura/runtime-uid-accepted`
3. While present: `scripts/capsule/caesura-attended-launch`. Then in the browser: project → Plan → draft → review →
   **Approve once**. To stop: `scripts/capsule/caesura-attended-launch --restore`.

Budgets (from `P6-U5`, option 2): 6 units, 2 attempts/unit, 2 corrections/attempt, per-run limits, 8 h operator stop,
tokens advisory, subscription only, no push/deploy. Stop on `host-boundary-lost`, 2 consecutive role failures, login
expiry, or any push/deploy request. `--check` today: READY except items 1–2.
