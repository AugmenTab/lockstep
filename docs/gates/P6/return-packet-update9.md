# Return packet: Phase 06 Update 9 — noninteractive operational qualification

## Bottom line

**D6-SEC v4.2 is NOT installed, and D-11 did not run. Nothing is qualified.**

**Why.** This Mac has no root authorization that works without a password:
- `sudo -n true` → "a password is required";
- the owner's rule is `(ALL) ALL`;
- the only passwordless rule is the narrow boundary-runtime rule.

The handoff forbids asking for, storing or entering the password, keeping sudo alive, or granting new privilege. So
every privileged stage is **BLOCKED**:
- the installation;
- D-11, and with it the smoke test, V21 and the policy-loss fault;
- the same-boot V10.

Each was blocked at once and recorded, with no prompt.

**What did run, and completed:**
- the noninteractive orchestration (implemented, reviewed twice, tested);
- the build, the preparation and every regression check;
- the read-only host baseline and its comparison;
- the automated V0d evidence;
- the complete scenario matrix;
- the credential-safe export.

**No reboot.** No owner workload was touched.

**A real defect was found and fixed: F-U9-1.** The owner's attended `start` would always have refused before D-11 (§3).

| Item | Value |
|---|---|
| Initial revision | `bba0072` |
| Final code revision | `0b13757` (`64cd474` implementation + `0b13757` review fixes); this packet is the commit after it |
| Privileged package | **unchanged**: package commit `8ad26e5`, runtime release `u8b-8ad26e5`. The preparation verifies every manifest digest (`PASS manifest`). |
| Haskell and runtime | **unchanged** (no change under `src`, `app`, `test`, the build configuration, `capsule-runtime`, `control-helper`, `service`). The full Haskell regression was not rerun (§11 of the handoff). |
| Qualification of record | `q-20261130t215448z-d0e1a8` (stage `blocked`; final `NOT QUALIFIED: BLOCKED (stages: d11 install same-boot)`) |
| Return archive | `.local/evals/phase-06-u8c/exports/q-20261130t215448z-d0e1a8-evidence.tar.gz` (0600), sha256 `ceb5abdd82c35ffb098487630baddf471f934b98bb62e632ba8451f1adc151ba` |
| Earlier run | `q-20261130t213431z-a87c89` at `64cd474`: the same disposition, before the review fixes |

## 1. What was built (handoff §4–§8)

### The interface

```sh
scripts/capsule/d6-sec-qualify start --noninteractive --no-reboot
```

It extends the existing lifecycle; it is not a second framework. Procedure: `docs/gates/P6-U8C/operator-procedure.md` §5.

### Never interactive
- Standard input is closed and no terminal is opened.
- `SUDO_ASKPASS` is unset, and every sudo call is `sudo -n`.
- "Root" means only `sudo -n -k`: a passwordless rule. A cached timestamp is ignored and never refreshed.
- Every host step has a deadline, except D-11 itself. Its own trap must not be killed from outside inside the fault
  window (review H1).

### Privilege preflight (§5)
- The verification and recovery commands (`launchctl`, `lockstep-pf-enforce`, `pfctl`) must be shown to run without a
  credential before any mutation. This uses read-only forms and `sudo -l` of the exact restoration lines.
- D-11's fault gate proves this again itself.

### Host baseline and V16 (§6, §7.2)
- `scripts/capsule/host-state-baseline` takes a read-only snapshot and a before/after comparison of:
  - containers (id, start time, restart count, IPs) and container networks;
  - VM processes (pid and start time) and boundary-user processes;
  - Lockstep activity;
  - listeners, as counts and the reserved range; the raw table stays out of the export;
  - InternetSharing and the Application Firewall;
  - pf with root;
  - host connectivity and the owner container's DNS, IP and HTTPS;
  - resources, which are measured only.

### Preserving active work
- Active Lockstep or boundary work blocks the privileged stages rather than being stopped.
- An idle helper is stopped the ordinary way only immediately before an installation that will run.

### V0d (§7.1)
- **Deterministic check:** the runtime's command-specific `Defaults` from sudo's own listing must hold `env_reset`,
  `!env_keep` and `!setenv`, and nothing may be kept again after them.
- **Controlled fixture:** it runs through the real boundary transition with `sudo -n -k` and a fixture
  `SSH_AUTH_SOCK`.
- **Root's `sudo -V`:** captured when root is available, and kept out of the export.
- **Disposition:** stays `DEFERRED-owner-observation`. It is never answered automatically.

### V10 (§8)
- `scripts/capsule/d6-sec-same-boot` writes `V10S` lines into `same-boot/` only.
- They never reach the inventory's V10 rows, `q_resume_refusal` or `q_final`, and no boot identity is written.
- V10 stays `DEFERRED-actual-reboot`.

### Disposition (§10)
- `scenario-matrix.tsv` has every inventory row, whatever ran, with these statuses:
  - PASS n/m;
  - MISSING;
  - BLOCKED: reason;
  - DEFERRED_OWNER_OBSERVATION;
  - DEFERRED_ACTUAL_REBOOT;
  - NOT_APPLICABLE.
- `q_interim` gives **ALL AVAILABLE AUTOMATED CHECKS PASSED — FINAL QUALIFICATION PENDING** (stage `pending-owner`)
  only when all of these hold:
  - the attended D-11 is the complete pre-reboot disposition;
  - the same-boot verification passed;
  - V16 is unchanged;
  - nothing is blocked.
- Otherwise it gives BLOCKED, FAILED or RECOVERY_REQUIRED.
- `q_d11_disposition`, `q_final` and the inventory are **unchanged**.

### `observe` (new)
- It asks the owner's two questions at their terminal, in the same boot session, shown beside the automated evidence.
- It is the only way from `pending-owner` to `awaiting-reboot`.
- After that, `resume` is unchanged.

### check-d11-host (`D11_NONINTERACTIVE=1` only; attended unchanged)
- Every authentication is `sudo -n -k`.
- The V0c passwordless proof uses sudo's per-command `-k` instead of invalidating the owner's timestamp. The real
  macOS sudo accepted this form with the boundary rule (`observations/v0d.txt`, method 2).
- The fault runs only after `restore_auth`.
- Signals exit through the cleanup, and a second signal cannot interrupt it.

## 2. Execution results (§9), qualification `q-20261130t215448z-d0e1a8`

| Step | Result |
|---|---|
| 1 initial host state | baseline taken and sealed (pf: UNAVAILABLE, root only) |
| 2 package identity | PASS (manifest digests; package commit `8ad26e5`) |
| 3 build | PASS: Supervisor `3ba2650a…`, admission suite `4f6d6ae5…` (digests in the record) |
| 4 preparation and regression | PASS, 13/13 checks, clean tree, including `check-qualify-noninteractive` |
| 5 install v4.2 | **BLOCKED**: no root without a password |
| 6 installed runtime and policy | BLOCKED (not installed). The installed v4.1 still attests: `PASS host-boundary-effective` (`prepare/installed-state.txt`) |
| 7 capsule-control smoke | BLOCKED (part of D-11, needs v4.2) |
| 8 D-11 scenarios | **BLOCKED**: every mandatory row is in `scenario-matrix.tsv` with the reason |
| 9 V21 | BLOCKED |
| 10 V11/V12 fault and recovery | BLOCKED and deferred. It would also need a restoration authorization that cannot lapse, which does not exist here. |
| 11 V0d and V16 automated | V0d automated **PASS** (sudo's listing and the fixture), root `sudo -V` not captured. V16 automated: **SAME** for boot, containers, networks, VMs, boundary processes, Lockstep activity, listeners, InternetSharing, the Application Firewall, host and owner-container connectivity; **UNAVAILABLE** for pf. Both stay DEFERRED pending owner observation. |
| 12 same-boot V10 | BLOCKED (v4.2 not installed) |
| 13 reconciliation | stage `blocked` (exit 4) |
| 14 cleanup and enforcement | nothing was changed, so there was nothing to restore. The v4.1 enforcement is as before. |
| 15 export | made automatically. The raw `sudo -l` and listener tables are excluded (`EXPORT-EXCLUDED.txt`). |

**No reboot.** The boot session `4E42D85C-…` and the boot time are unchanged (`SAME boot`; record
`reboot-occurred no`).

**Workloads.** These were not touched, as far as the evidence shows:
- the four owner containers: same ids, start times and restart counts;
- the four Lockstep-owned VMs, including the Brigid capsules: same pids and start times;
- InternetSharing and the firewall.

The only probe in a container was the established DNS, IP and HTTPS check in `personal-site-preview-1`. This
preservation is shown only for what the facets cover. It is not a claim that every application behaves as before.

## 3. F-U9-1: the attended start would always have refused (fixed)

**The defect.** `host_quiet_refusal` refused on any process of `_lockstep_capsule`. On this Mac, launchd keeps three
per-user agents of uid 401 running since D-11 run 1 (2026-11-25):
- `/usr/sbin/distnoted agent`;
- `/usr/libexec/lsd`;
- `/usr/sbin/cfprefsd agent`.

The installer's own smoke test starts them again. So the attended `start` refused either at step 2, or after the
installation at the pre-D-11 check.

**The fix.** These exact three (executable and arguments) no longer count. Every other process still refuses:
- a host agent;
- a look-alike with other arguments or another path (tests L4).

**Residual (review L1).** Argument spoofing needs a process already running as the boundary user.

**Owner action.** Please ratify this narrowing. If you reject it, revert the `q_boundary_workloads` use in
`host_quiet_refusal`. Then, before each `start`, you would need to remove the agents yourself
(`sudo launchctl bootout user/401`), and they come back after the smoke test.

## 4. Independent review

Details: `docs/gates/P6-U9/review.md`.

- **First review:**
  - 1 HIGH, fixed: an outer deadline could kill D-11's restoration in the fault window.
  - 3 MEDIUM, fixed: listing-based "persistent" authorization; a deferred fault reported as FAILED; mutations on a
    cached timestamp.
  - 7 LOW: 4 fixed, 3 recorded.
- **Re-review:** no HIGH or MEDIUM. Three LOW: two fixed, one recorded (D-11 has no outer time limit, by design).

## 5. Regression (§11)

**`scripts/lib/check-qualify-noninteractive`: 134 checks, 0 failures** on macOS, bash 3.2. It runs in the preparation
and in `scripts/check`; as root, only its library and structure parts run.

It covers every §11 item:
- closed standard input and no controlling terminal;
- missing root;
- authentication lapsing before the mutation;
- a restoration authorization that is unavailable or only cached;
- an active Lockstep service preserved;
- a failed preparation;
- an interruption, then refusal, `abandon`, and a new start;
- deferred observations, and `observe` refusing without a terminal or after a reboot;
- same-boot lines that never satisfy V10;
- refusal to resume or pass without a boot-session change;
- every inventory row present in the matrix;
- the credential-safe automatic export;
- a legitimate resume after `observe` and a reboot.

`check-qualification-lib` and `check-d11-lib` are unchanged and pass.

## 6. Remaining obligations (all mandatory; Phase 06 and D-11 are NOT accepted)

| Obligation | Status |
|---|---|
| Installation of v4.2 | pending the owner's password |
| D-11 pre-reboot: all 47 attended criteria, including SMOKE, V21 and the V11/V12 fault | not run |
| V16 and V0d owner observations | DEFERRED pending owner observation (automated evidence ready) |
| V10 actual reboot | DEFERRED pending actual reboot (the owner's scheduling decision) |
| V17 | not applicable (rollback only) |

## 7. Owner actions, in order

1. **Ratify or reject F-U9-1** (§3).
2. **When at the desk** (about 1.5–2 h, a few sudo prompts), the single reviewed command:

   ```sh
   scripts/capsule/d6-sec-qualify start
   ```

   It installs `8ad26e5` and runs the attended D-11, including V21 and the fault on disposable capsules. It then asks
   V16 and V0d. Its `NEXT:` line says whether to reboot.
3. **Only if it says so:** reboot when convenient, log in, then run the eventual post-reboot command:

   ```sh
   scripts/capsule/d6-sec-qualify resume <ID>
   ```

   This gives the final verdict and the return archive.

**Optional instead of step 2 (your decision, not recommended by me).** A root-only passwordless sudoers rule would let
`start --noninteractive --no-reboot` install and run D-11 unattended. It would still leave the two observations
(`observe <ID>`) and the reboot to you. This would be new privileged infrastructure, which the handoff forbade me to
establish.
- `(ALL) NOPASSWD: ALL` does not fit: it would make D-11's V0c negative tests fail.

Not started: Caesura, unattended engineering.
