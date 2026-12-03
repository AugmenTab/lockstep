# Phase 6 — return packet for update 4 (§10)

**Summary.** Both correctness blockers are fixed and qualified, the image pin is applied without touching existing
capsules, and the D6-SEC, D-11 and Caesura packages are ready for your decisions. **Nothing is self-accepted**; this is
not Gate D acceptance.

- **DG-08:** a human gate now holds **every** unit of its phase (A-U3-1). Against `788234f`, 9 of 15 DG-08 tests are RED; GREEN 15/15.
- **R-U3-2 is closed.** Earlier anchors and translation rules are inspected (A-U3-2). Independent security review: no High.
- **New capsules boot the signature-verified pinned image.** `brigid1`, `brigidv` and the `brigidv` snapshot are byte-identical.
- **Final full check at `1a07d81`: all passed.** Unit 1124, integration 768, backup/restore.
- **D6-SEC:** six decisions, each with a recommendation, the exact install files and commands, and a rollback. Nothing installed.
- **D-11:** BLOCKED (the boundary is not installed).
- **Caesura:** inputs still missing; the import contract and the D6-GATE request are ready.

**One new engineering gap (E-U4-1):** the Supervisor's capsule helper still runs the Capsule Runtime as your user.
Unattended boundary runs need it to go through the boundary user. It fails closed today. Not built in Update 4.

## Engineering

| # | Item | Result / record |
|---|---|---|
| 1 | Commits | Initial `50e4d46` (last source `788234f`, verified: the packet commit changed only the packet). Engineering `1a07d81`; then this records commit. Not pushed. |
| 2 | A-U3-1 | `PhaseGateTest.hs` `4d353841…a4bf0a` → `f4a3df68…2967d`. Only `gateHolds`: admissions before signoff 2 → 1, accepted 2 → 1 (f3 is in the gated phase). Plus the title and comments. Exact diff in `P6-U4/contract.md`. |
| 3 | DG-08 qualification | All nine original scenarios, the three former gaps (now registered), six new U4 cases and unit negative controls: **pass**. The representation (edge + phase-wide hold; readiness, never basis) is **qualified**, with **DG08-U4-1 open** (below). |
| 4 | A-U3-2 | `check-host-boundary-effective` `ab300606…458dba` → `d5b373a4…58ba5`. E1's snapshot gains `anchor-contents com.apple/*`; E10 cases appended; no existing assertion changed. RED 8 (bypasses PASSed); GREEN 45/45. |
| 5 | Effective-policy attestation | §3.5 Q1–Q10 (`check-host-boundary-effective-u4`): 25/25. RED against U3: 11, including a snapshot with no interfaces section that would hide a `lo0` skip. Root helper ↔ attestation: 15/15. Detection window: one execution boundary. Not continuous monitoring. |
| 6 | Independent review | `P6-U4/review.md`: R-U4-1..19. Fixed: R-U4-2..8 (scheduler plan reads, gate-cycle at approval and complexity, root-helper directory trust, atomic and size-checked writes, ruleset-change detection, no disk made from an unpinned image at start). Owner: R-U4-1. D-11 measurements: R-U4-9, -11. Residuals: R-U4-10, -12, -13 and lows. |
| 7 | Regression | Final full check `1a07d81` **all passed** (`.local/evals/phase-06-u4/full-check-1.log`): format; lint (no hints, all host-boundary/helper/template checks); build `--pedantic`; unit **1124**; guard; integration **768** (D-01–D-10, Chromium D-10, Gate D recovery, BoundaryHold, all DG-08); backup/restore round trip. The run's summary says "DIRTY": the untracked `docs/gates/P6-U4/` records written during the run. No source changed after the commit (verified). |

## Capsule security

| # | Item | Result |
|---|---|---|
| 8 | IMG-U3-1 identity and provenance | Ubuntu 24.04 arm64, `release-20261017`, `sha256:50e24e1f…0348e`. Re-verified offline from the retained evidence: `gpgv` good signature, RSA `D2EB4462…7DB87C81`. Guest reports `serial: 20261017`. Your check of the key fingerprint against Ubuntu's published one is still open. |
| 9 | Pin results | Versioned templates (`v1` legacy, `v2` pinned; unknown versions refused). `check-capsule-template` 30/30 (RED 15). Real disposable `u4img1`: boots; apt, Docker and Compose OK. Fresh-identity `check-capsule-vm` 77/77, then 76/76 and `check-capsule-recovery` 19/19 (`P6-U4/image-pin.md`). |
| 10 | Existing capsules preserved | `brigid1`/`brigidv` records, configurations and `verify.disk` unchanged (digests in `image-pin.md`). Copies read `audit=ok template=current` under the new runtime. `.local/cvm` not written. `vmq1` not touched or deleted. |
| 11 | D6-SEC-1..6 | `P6-U4/d6-sec-decisions.md`. Recommendations: **1** install (attended). **2 (b)** root-owned runtime copy, plus E-U4-1. **3 (b)** ICMP as an explicit residual (smallest alternative (a)). **4 (a)** DNS residual now, (b) `hostResolver` off as the next template version. **5** yes. **6** yes. |
| 12 | ICMP, DNS | ICMP reaches the host, LAN and internet (M2b): N4 is **not** fully met for ICMP. DNS resolves through the host resolver (name disclosure, low-rate exfiltration); there is no connection to private results. |
| 13 | Firewall and interface path | Guest→host-LAN traffic goes over `lo0` (M1). Lockstep's anchor goes first. Any skipped interface refuses. Earlier and translation anchors are inspected. Existing states are killed on restore (V11). IPv6 is covered by `(self)` and the table; the guest has no IPv6 route. Measured only at D-11. |
| 14 | Installation and rollback package | `d6-sec-decisions.md` §C/§D. Install files in `P6-U4/files/` (anchor, two LaunchDaemons, sudoers). Root helper: `scripts/capsule/pf-attest-helper`. **Widening for your acceptance:** the boundary user's home moves from `/var/empty` to a 0700 directory under `.local/cvm-boundary`, because Lima keeps its cache under `$HOME`. |
| 15 | D-11 fixtures | All pass (`P6-U4/d11-qualification.md`). They **do not** pass D-11. |
| 16 | D-11 real host | **BLOCKED.** `check-d11-host` extended with V0b, V2b, V3c (unconfined control), V6b (IPv6), V13 (DNS), V14 (ICMP) and V11 state kill. It refuses without `--attended` or `--icmp-policy` (verified). |
| 17 | Outstanding host requirements | D6-SEC decisions and the attended install; E-U4-1; D-11 V0–V14; one reboot (V10). Two hand measurements: a NAT control (R-U4-11) and a missing-anchor read exit status. |

## Caesura (`P6-U4/caesura-launch.md`)

| # | |
|---|---|
| 18 | Available: the greenfield Profile, phase-wide gates (now qualified), the pinned image, the workflow. |
| 19 | Missing: the PRD, the architecture, the repository and Git basis, the first milestone. Not fabricated. |
| 20 | Proposed boundary: 3–6 genuinely dependent units, one writer, one capsule pair, local commits only. The milestone itself comes from the PRD. |
| 21 | D6-GATE: 4M tokens (≤1M per unit), an 8 h stop, the subscription session, no push or deploy; G-2 usage counter; DG08-U4-1. An attended rehearsal cannot be the Gate D run (criterion 12). |
| 22 | Operator launch and monitoring checklist: written. |
| 23 | Minimum steps: inputs → D6-GATE + DG08-U4-1 → D6-SEC install + E-U4-1 + D-11 (with reboot) → Gate D D-01–D-10 accepted → preflight PASS → fresh sign-in → approve the plan once. |

## Integrity

| # | |
|---|---|
| 24 | **Host operations performed.** Docker containers (builds, tests, offline `gpgv`). The Capsule Runtime, as your user, on disposable capsules only: `u4img1` (`.local/u4-img`), and `vmq1` in the copied trees `.local/u4-cvm` (create failed on Lima's socket-path limit, cleaned with `destroy`) and `.local/q`. All destroyed. Read-only listing and hashing of `brigid*` records under `.local/cvm`. **No** `sudo`, `pfctl`, pf change, user, sudoers, LaunchDaemon, installation or reboot. |
| 25 | **Provider calls and model usage:** zero. (Two read-only review subagents of this session; no Lockstep provider.) |
| 26 | **Remote effects:** none. Not pushed. External network: inside guests only (the image download from cloud-images.ubuntu.com, Ubuntu archive, Docker Hub pulls). |
| 27 | **Unqualified or skipped:** D-11 (BLOCKED); M5 / N5 (pending V9); R-U4-11 NAT measurement; the root helper never ran against real pfctl; E-U4-1 not built; the stale-signoff case DG08-U4-1; ff00::/8 and the other extra table ranges are not required by the attestation (R-U4-10). |
| 28 | **Remaining owner decisions:** Gate D; DG08-U4-1; D6-SEC-1..6 (and the home-directory widening); D6-GATE G-1/G-2; the Caesura inputs; the image key fingerprint check; deleting `u3m1` (below). |
| 29 | **Acceptance recommendation:** accept Update 4's authorized engineering scope (A-U3-1, A-U3-2, IMG-U3-1, review remediation) as qualified at `1a07d81`, with DG08-U4-1 and E-U4-1 open. Do **not** accept D-11, P6.10c, P6.12 or Gate D yet. |

**`u3m1` cleanup request.** `.local/u3-measure` holds capsule `u3m1` (project `u3-measure`, `small`, `disposable no`,
created 1794889333). The runtime refuses `destroy` for a non-disposable capsule, and it has no nondestructive
cleanup, so it was left as it was. The narrow request: allow `LIMA_HOME=/Users/tab/personal/lockstep/.local/u3-measure/capsules/lima limactl delete --force lockstep-u3m1`,
then removal of `.local/u3-measure`. It touches no other capsule.

**The previous High (R-U3-2)** is recorded as closed only on the U4 fixture and review evidence above. Real
enforcement is still unproven until D-11.
