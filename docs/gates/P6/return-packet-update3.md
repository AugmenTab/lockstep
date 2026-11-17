# Phase 6 — return packet for update 3 (§10)

**Summary.** Four items are fixed or qualified:
- **R-U2-8 is fixed.** A cancel of a hand-over that never started now settles truthfully, with no live work hidden.
- **The amendment register is reconciled.** Only a label was wrong.
- **The prerequisite-basis refusal has integration evidence**, including its recovery.
- **D-10 has a Chromium test** on persisted Supervisor states.

Five Gate D recovery scenarios were added. The Supervisor re-attests the host boundary at every execution boundary.
M1, M2, M2b and M7 were measured (attended): H1 is feasible for TCP/UDP, but not for ICMP or DNS. The final full
check passed at `788234f`: unit 1120, integration 759, backup/restore.

Five branches stopped for owner authority:
- **DG-08** fails "every entry path into the gated phase"; the repair needs amendment A-U3-1.
- **R-U3-2** (a High review finding, earlier anchors): its fix needs amendment A-U3-2. There is no live exposure.
- **The image pin**: the digest is signature-verified, but the pin is not applied (IMG-U3-1).
- **D6-SEC** is `READY_FOR_D6_SEC_APPROVAL`. Nothing is installed.
- **Caesura** lacks its PRD and milestone.

D-11, P6.12 and Gate D stay open. **Nothing is self-accepted.**

- Branch `phase-6`. Writer: the single Implementer. Not pushed. No provider call, no Caesura run.
- Authority: `.local/plans/phase-06_update3.md`. Records: `docs/gates/P6-U3/*.md`.
- Basis: `de29565`. `ff314a2` was fully tested, and `ff314a2..de29565` changed only the packet (verified).
- Commits: `3841dc3` (U3-A) → `55d0ebe` (U3-B/D) → `788234f` (review remediation, D-11 script, Caesura) → this packet.

## Engineering acceptance

| Item | Result | Record |
|---|---|---|
| P6.1–P6.10b, U2, D-01–D-10 | **Recorded as accepted by the owner**, with their limitations, per the Update 3 §0 disposition. Not re-opened. | handoff §0 |
| R-U2-8 cancellation liveness | **Fixed.** A finite typed rule (`Kernel.Cancellation`). A never-started hand-over settles `canceled` under a per-hand-over start lock, in one database transaction with the task's cancellation, and can never start afterwards. Uncertainty still waits for you. RED 3/4 → GREEN 4/4. | `contract.md` §2.1 |
| DG-08 representation | **Not ratifiable yet.** It holds 6 of 9 scenarios: provisional boundaries; the gated unit refused until signoff and released by it; restart and replay; rejection before signoff; a Planner drop, weaken or move refused; stale approval refused. It **fails** for entry units without a predecessor, other paths, and Planner-added units (RED evidence). The repair is prepared; it needs A-U3-1 (the frozen C-U2 `PhaseGateTest.gateHolds` expects the ungated behaviour). | `dg08-qualification.md` |
| Amendment register | An identifier collision in the Update 2 retro only. Every digest and diff matches your approvals. An erratum was appended; no history was rewritten. | `amendments-reconciliation.md` |
| Prerequisite Git basis | `prerequisite-basis-unrecorded` refuses, never the checkout, however many passes. Once the prerequisite is redone, the dependent builds on the redone commit. No product change. | `GateDRecoveryTest.unrecordedBasisRecovers` |

## Gate D

| | Result |
|---|---|
| D-01–D-10 existing evidence | retained, unchanged, and passed again in both full checks |
| D-10 Chromium | **PASSED.** Graph; gated phase; active, eligible-but-writer-busy, blocked and stopped units; "Checked and committed, waiting for your Done"; the rejected ancestor's descendant on Decisions; evidence on the task page; a new sign-in returns to the plan. |
| Recovery | **PASSED (5):** restart between acceptance and successor dispatch; replay after the claim; two schedulers racing; ancestor rejected after downstream start (plus R-U3-10 with scripts); a gate with ungated work going on; the unrecorded basis. Cancel against a refused hand-over: R-U2-8. Stale request after invalidation and `usage-unknown`: existing frozen cases, rerun green. |
| Phase 5 regressions (rerun on real VMs after the final check, disposable `vmq1`/`vmv1` only; `brigid*` untouched) | `check-capsule-vm`: 75 PASS, 1 FAIL ("L2 first-time provision": `vmq1` already existed from an earlier `--keep` run, so the cold path answered `already=yes`; a precondition, not a regression); `check-capsule-recovery` 19/19; `check-capsule-lan` 63/63; `check-capsule-runner` 91/91; `check-capsule-e2e` 6/6 (hand-over to Done through the real service in capsules). Logs `.local/evals/phase-06-u3/p5-*.log`. |
| Final integration suite | **`788234f`: all passed.** Format, lint and static checks (all four host-boundary checks), build, unit 1120, no-live-model guard, integration 759, backup/restore. `.local/evals/phase-06-u3/full-check-2.log`. |
| Earlier full check `55d0ebe` | 755/756; one C-P3.2 `LifecycleHelperTest` case failed once and passed when rerun alone (a flake; disclosed) |
| D-11 | **BLOCKED** (needs the installed boundary) |

## Host security

- **M1:** guest → host-LAN connections arrive as the hostagent (UID 501) over `lo0`.
- **M2:** guest TCP and UDP leave as the hostagent; DNS leaves through the system resolver, so it can't be attributed
  to a UID.
- **M2b:** guest ICMP reaches the host, the LAN gateway and the internet via the hostagent's ICMP sockets.
- **M3:** a review only; feasible with one sudoers rule.
- **M5:** NOT_RUN.
- **M7:** `pf` can't be read unprivileged.

See `host-measurements.md`.

- **H1:** feasible for TCP/UDP. ICMP and DNS are residuals and your decision (D6-SEC-3, -4). M4 is proven only by the
  attended V3'.
- **Revised D6-SEC** (`d6-sec-package.md`):
  - DNS pass rule dropped (it would pass nothing);
  - Lockstep's anchor first;
  - a root read-only snapshot helper (needed by M7);
  - the exact files, the uid, the sudoers rule, IPv4/IPv6, persistence, verification, existing capsules, atomicity,
    rollback, and decisions D6-SEC-1..6.
- **Offline attestation:**
  - `host-boundary-effective` with `check-host-boundary-effective` (34) and `-review` (8);
  - the Supervisor holds work when the boundary is not shown (`BoundaryHoldTest`, `UpdateThreeReviewTest`).
  - Detection window: one role invocation. It is not a kill switch.
- **Image:** `release-20261017` arm64, `sha256:50e24e1fb79e89116e939d90aa7738f7af48c442fa1bc2510131e0b39c50348e`. The
  signature is good ("UEC Image Automatic Signing Key", `D2EB44626FDDC30B513D5BB71A5D6C4C7DB87C81`). **Not pinned:**
  pinning would make the runtime reconfigure `brigid1`/`brigidv`. See `image-provenance.md` (IMG-U3-1).
- **D-11:** the fixtures are qualified, which does **not** pass D-11. The real script `scripts/lib/check-d11-host
  --attended` (V0–V12) is ready. See `d11-qualification.md`.
- **Remaining privileged qualification:** the D6-SEC install, V1–V12 attended, including a reboot (V10).
  Rollback: D6-SEC §14.

## Caesura

See `caesura-readiness.md`.
- **Missing:** the approved PRD, the architecture, the repository and the first milestone. None is in this
  repository, and none was fabricated.
- **Proposed D6-GATE:**
  - at least 3 dependent units (at most 6);
  - 4M tokens in all, 1M per unit;
  - the subscription session;
  - no push or deploy;
  - an 8 h stop;
  - the full evidence list.
- **Steps to start:** PRD and milestone → D6-SEC and D-11 → decisions → Gate D D-01–D-10 accepted → a fresh sign-in.

## Integrity

- **Independent review:** `review.md`. 10 findings (2 High, 3 Medium, 5 Low). All are fixed with RED-first evidence,
  except R-U3-2, which is stopped for A-U3-2.
- **Frozen tests:** no existing frozen test was changed. New frozen files are listed in `contract.md`.
- **Host operations performed:**
  - `ipconfig getifaddr`, `lsof`, `ps`, `route get`, `ping` (the gateway, 3 packets);
  - `/sbin/pfctl -s info|rules` (denied);
  - one `ls -l` of `/dev/pf` and `/etc/pf.*`, which raised a prompt;
  - a finite `nc` listener on `192.168.1.197:18321`, killed after M1;
  - one disposable capsule `u3m1` (stopped, not destroyed);
  - the Phase 5 checks' own disposable VMs (P5 row).
  - No `sudo`, no `pf` change, no user created, no installation.
- **External network operations:**
  - the guest's `example.com:443` connect;
  - DNS lookups of `example.org` and `ubuntu.com`;
  - pings to `1.1.1.1`;
  - four public HTTPS reads for the image provenance;
  - the Phase 5 checks' package downloads inside their VMs.
- **Model usage:** zero.
- **Known limitations:**
  - DG-08's gap;
  - R-U3-2;
  - DNS and ICMP residuals;
  - re-attestation is per role invocation, not continuous;
  - the §2.4 negative case uses a database state set by SQL (no current app path makes it);
  - M5 was not run.
- **Your decisions:** Gate D acceptance; A-U3-1 (DG08-U3-1); A-U3-2; IMG-U3-1; D6-SEC-1..6; D6-GATE G-1/G-2; the
  Caesura PRD and milestone; deleting `.local/u3-measure`.
