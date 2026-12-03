# Return packet — Phase 06 Update 8B (control channel, qualification integrity, R5, operator tooling)

**For the owner, in one paragraph.**
- F-D11-1 is established from direct observation: in Lima 2.3.0, the boundary user's own Lima control channel is TCP
  to 127.0.0.1, even with SSH over vsock.
- The fix is **D6-SEC v4.2**: a fixed control port per boundary capsule, and two narrow pass rules (uid 401, lo0,
  127.0.0.1:47400–47431 only; replies ACK-only). It is built, independently reviewed (three reviews plus a re-review;
  no HIGH open) and packaged with one staged, integrity-bound installer that reverts on failure.
- It is **not installed**: it is a live firewall change, so it needs your decision (`docs/gates/P6-U8B/decision-packet.md`).
- D-11's false-pass defects are fixed, and the full suite now starts only after a capsule-control smoke test passes.
  That smoke test correctly FAILs on today's v4.1 policy.
- R5 holds for the preflight and the helper's per-run gate. It remains **open** for the containerized Supervisor.
- **To proceed:** `scripts/capsule/d6-sec-update8b-run` (one sudo prompt), then the attended reboot and
  `scripts/capsule/d6-sec-update8b-qualify --post-reboot`.

## 1. Identity

| Item | Value |
|---|---|
| Branch | `phase-6` (not pushed) |
| Initial revision | `e3f1d21` |
| Final revision | the `feat(update8b)` commit of §11 (`git log -1 -- docs/gates/P6-U8B/package-manifest.md`) |
| Scope and authorization | `.local/plans/phase-06_update8b.md`: implementation and bounded qualification. No new privileged installation, no live firewall change, no Caesura, no provider use. |
| Host effects performed | **None to host security state.** Disposable capsule `u8bsmoke` was provisioned and destroyed twice through the narrow sudoers rule, as the smoke test's baseline on v4.1. A disposable owner-uid VM `u8bx` (repo-local `LIMA_HOME`, user-mode network only) ran the E1–E4 experiments and was deleted. The owner's capsules and containers were not touched. pf, launchd and installed files were not changed. |
| Provider usage | zero |

## 2. Control channel (deliverables 1–2)

`docs/gates/P6-U8B/control-channel-analysis.md`.

**Observed under v4.1:** uid-401 `limactl hostagent` stays in SYN_SENT to its own `127.0.0.1` SSH listener, and the
provision fails after 602 s (`f-d11-1-netstat-v41.txt`, `smoke-baseline-v41-run2/`).

**Read in Lima v2.3.0 source:**
- the vsock forwarder still listens on 127.0.0.1 TCP;
- every ssh is `-F /dev/null`;
- the host key is pinned on first contact.

**The experiments:**
- E1: an owner-uid VM falls back from vsock (systemd 255), and every ssh goes to `127.0.0.1:<port>`.
- E2: guest root cannot get traffic to host loopback through the user-mode network; the positive control was valid.
- E3: guest DNS goes to the gateway.
- E4: the D-11 probe library works against a real guest.

**Decision:** A, A′ and B need a patched Lima; C (a broad exception) is rejected; **C1 (v4.2)** is recommended.

## 3. The candidate (deliverables 3, 9)

| Part | File(s) |
|---|---|
| Runtime: `ssh-port` per boundary capsule; `control_port_check` before and after every start; `cd /` for installed releases | `scripts/capsule-runtime`, `scripts/capsule/lima-capsule.yaml` (only `localPort: @SSHPORT@`; owner capsules render 0 and stay current) |
| Rules v4.2 | `docs/gates/P6-U8B/files/com.lockstep.capsule` |
| Attestation: exactly the two pass forms (`anchor-pass-too-broad`); `user = UID` as a word; the helper's announcement only while it runs | `scripts/capsule/host-boundary-effective` |
| F-D11-2: pfctl stderr apart; exactly the two ALTQ notice lines benign; "Table does not exist" means an absent table | `scripts/capsule/pf-attest-helper` |
| Package manifest | `docs/gates/P6-U8B/package-manifest.md` (regenerate with `d6-sec-update8b-prepare --write-manifest`). The installer refuses until it is committed. |

## 4. D-11 harness (deliverables 4–6)

- `scripts/lib/bounded` — B2.
- `scripts/lib/d11-lib.sh` — B1 and B6: the dispositions PASS, FAIL, BLOCKED, NOT_RUN, INCONCLUSIVE, MEASURED,
  ACCEPTED_RESIDUAL and MANUAL; nonce probes; the verdict.
- `scripts/lib/check-d11-host` — B3, B5, B7:
  - eight stages; dependent work NOT_RUN by name;
  - the smoke test as stage 4;
  - guest probes through the product path (the runtime's `run`);
  - listener-verified, counter-corroborated denials;
  - delivery probes with nonce and eth0 egress;
  - new scenarios V7b, V8b, V9b, V9c, V11m, V18b, V19 and V20;
  - `--post-reboot` for V10.
- `scripts/capsule/capsule-control-smoke` — §5.4.

The run-1 receipts are unchanged. The run-1 harness is kept at
`.local/evals/phase-06-u8b/check-d11-host.run1-version`.

## 5. R5 (deliverable 7)

**One decision.** `bl_attestation_decision` and `bl_boundary_attest` in `scripts/capsule/boundary-lib.sh`:
- the same command, context and limits as the Supervisor's `attest`;
- bytes, not characters; stderr bounded; NUL and non-ASCII output unverified.

**Its users:**
- `scripts/capsule-preflight` (a v2 configuration FAILs without it, attended or not);
- the helper's per-run gate, `capsule_run_admission`, before every boundary-user run.

**Evidence:**
- Held equal to `parseAttestation` by `test/fixtures/host-boundary/attestation-decisions.txt` (24 rows, both sides).
- Held over the real attestation by `test/fixtures/host-boundary/r5-scenarios.txt` (18 scenarios). Shell side:
  `check-r5-admission`; Supervisor side: `R5AdmissionTest`, through the real engine.
- Positive admission: in fixtures only, through the real `attest`, `host-boundary-effective` and engine. Not yet
  against the real qualified environment, because v4.2 is not installed.
- Negative cases: absent, stale, disabled, flushed, altered, wrong uid, table, lo0 skipped, a too-broad pass,
  unreadable, no record, a v1 runtime, a LAN exception that must not bypass, unrunnable, too loud, NUL.
- Policy loss after admission: held, then resumed.
- The helper gate in the container fixture: U8B-R1–R3.

**Open (review R1):**
- The deployed Supervisor runs in `lockstep-service` (Linux) and never attests, because nothing configures unattended
  mode and the container cannot read the Mac's snapshot.
- Execution still fails closed at the helper, but the Supervisor records `capsule-boundary-refused`, not
  `host-boundary-lost`.
- The minimal design is in `review-findings.md` R1.

## 6. Operator tooling (deliverable 8)

| Command | What |
|---|---|
| `scripts/capsule/d6-sec-update8b-prepare [--full] [--write-manifest]` | unprivileged: repository and installed-state inspection, the manifest, `bash -n`, nine host checks, `next.txt`, SHA256SUMS |
| `sudo scripts/capsule/d6-sec-update8b-install [--plan]` | the one privileged step, staged and verified; refuses before any change; reverts on any stop; model-free check 43/43 |
| `scripts/capsule/d6-sec-update8b-qualify [--plan \| --post-reboot]` | D-11 with every argument from the live host (LAN address and gateway read now), a fresh helper state, the evidence with SHA256SUMS |
| `scripts/capsule/d6-sec-update8b-run [--plan \| --skip-install]` | the owner's one command: prepare, install, qualify, evidence index |

## 7. Reviews (deliverable 10)

- `docs/gates/P6-U8B/review-findings.md`: S, H and R, with each finding's disposition.
- `docs/gates/P6-U8B/review-rereview.md`: re-review of the corrections. No HIGH remains; S1 and S2 are FIXED.

## 8. Regression (deliverable 11)

**`scripts/check --integration`: ALL PASSED.**
- Format, lint and static checks (every new and amended check), build (`--pedantic`), unit (**1132**), the
  no-live-model guard, integration (**776**, including `R5AdmissionTest`'s two cases) and backup/restore.
- Log: `.local/evals/phase-06-u8b/check-9.log`. It records the tested tree as `e3f1d21` plus the uncommitted Update 8B
  changes, which are exactly the content committed in §11.
- Earlier runs 1–8 each stopped on a defect that was then fixed, and are kept as evidence:
  - an hlint hint;
  - the 8A invariant D1;
  - three root-uid fixtures;
  - the template comment that would have made every existing capsule stale (T6);
  - a squatter process that outlived its wrapper;
  - an out-of-scope `filter`.

**Model-free checks added or changed** (all in the lint step):

| Check | Result |
|---|---|
| `check-bounded` | 21/21 |
| `check-d11-lib` | 35/35 |
| `check-host-boundary-effective-u8b` | 16/16 |
| `check-r5-admission` | 54/54 |
| `check-d6-sec-update8b-install` | 43/43 |
| `check-pf-attest-helper` | 30/30 |
| `check-capsule-template` | 30/30 |
| `check-capsule-boundary` | 160/160 (container) |
| `check-state-dir-u8a` | 30/30 |
| `check-host-boundary` and `-review` | 0 failures |

**Amended earlier checks:**
- `check-host-boundary` B14 and `check-host-boundary-review` R3, for R5;
- `check-state-dir-u8a` D1: the release sources are now held to the 8B manifest.

**RED first:** B4 (6 cases), the u8b attestation (11), and the smoke test on v4.1 (S3 FAIL, exit 1).

## 9. Effective policy observed

The installed v4.1 policy attests PASS throughout, using the repository's updated attestation and a fresh helper
state (`.local/u8b-helper`). The rules digest `bbbc46f5…` and release `7ccdcdb0…` are unchanged.

## 10. Gate and blocker matrix (deliverable 12)

| ID | Requirement | Status |
|---|---|---|
| U8B-01 | F-D11-1 mechanism independently established | **PASS**: machine and source evidence; a reviewer verified it. The per-rule attribution of the v4.1 drop stays inferred. |
| U8B-02 | Non-TCP alternatives evaluated | **PASS** |
| U8B-03 | Remediation independently reviewed | **PASS**: S, then the re-review; no HIGH open |
| U8B-04 | Live policy preserved | **PASS**: nothing changed |
| U8B-05 | Smoke test implemented | **PASS** |
| U8B-06 | Genuine smoke PASS | **BLOCKED**: needs v4.2 installed (it FAILs correctly on v4.1) |
| U8B-07 | Expected-refusal defects | **PASS** (machine-verified, model-free) |
| U8B-08 | Portable bounded execution | **PASS** (macOS and the Linux container) |
| U8B-09 | Helper channel initialization | **implemented and reviewed**; first exercised in the real D-11 |
| U8B-10 | ALTQ defect | **PASS** (model-free); takes effect only when installed |
| U8B-11 | Working-directory defect | **implemented** (runtime `cd /`, harness `cd /`); real effect at installation |
| U8B-12 | False-positive outcomes eliminated | **PASS** (regression-covered; three review rounds) |
| U8B-13 | Prerequisite staging | **implemented and reviewed**; machine-verified only through the library (L14–L23). The harness runs only on the real host. |
| U8B-14 | Consistent decision logic | **PARTIAL**: preflight equals the helper gate equals `parseAttestation`; the deployed Supervisor does not attest (R1) |
| U8B-15 | Negative and policy-loss admission | **PASS** (model-free, both sides) |
| U8B-16 | Genuine positive product-path admission | **BLOCKED**: needs v4.2, then D-11 V15/V20 |
| U8B-17 | Consolidated operator scripts | **implemented and verified** (installer model-free 43/43; prepare run five times) |
| U8B-18 | Privileged candidate reviewed and integrity-bound | **PASS**, pending the owner's commit of the manifest |
| U8B-19 | Full model-free regression green | **PASS** (`check-9.log`: unit 1132, integration 776, backup/restore) |
| U8B-20 | D-11 qualification completed | **BLOCKED**: owner decision and install |
| U8B-21 | Evidence archive and retrospective | **PASS**: `retro-06_update8b.md`, `retro-06.md` appended, `.local/evals/phase-06-u8b/SHA256SUMS` |

**Blockers:**
1. The owner's v4.2 decision and `d6-sec-update8b-run`.
2. The attended reboot, then `--post-reboot`.
3. R5's Supervisor layer.
4. Gate D acceptance (owner).
5. Caesura, blocked behind all of the above.

## 11. Commits and the evidence archive

Commits on `phase-6`, local only (nothing is pushed):
1. `docs(update8)`: the D-11 run-1 record, which was left uncommitted by the Update 8 session.
2. `feat(update8b)`: everything in §3–§6, the tests and these documents. The package commit, `git log -1 --
   docs/gates/P6-U8B/package-manifest.md`, is this one.

The evidence archive is `.local/evals/phase-06-u8b/` with `SHA256SUMS`. It holds:
- every check log;
- the E1–E4 experiment outputs;
- the F-D11-1 socket and process evidence;
- both smoke baselines (the first marked SUPERSEDED);
- the preparation runs;
- the run-1 harness.

It holds no key or credential: no channel key, Lima key or token is copied there.

## 12. Recommended next action

1. Approve v4.2 (`decision-packet.md`).
2. Run `./lockstep stop`, then `scripts/capsule/d6-sec-update8b-run`.
3. Reboot, then run `scripts/capsule/d6-sec-update8b-qualify --post-reboot`.
4. Authorize the R5 Supervisor-attestation increment (R1's design).
