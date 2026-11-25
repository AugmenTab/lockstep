# Phase 06 Update 8 — D6-SEC v4 attended installation record

Handoff: `.local/plans/phase-06_update8.md`. Runbook: `docs/gates/P6-U7/d6-sec-v4.md` §C (rollback §F).
Evidence directory: `.local/evals/d6-sec-v4/` (P0, P2, R snapshots) and `.local/evals/phase-06-u8/`.

## 1. Pre-install verification (§2.1), 2026-11-24, read-only, no privilege

| Check | Result |
|---|---|
| Branch / tree | `phase-6`, clean, HEAD `9f17d9de662362a984c3c4891cfb038041911893` (= `git log -1 -- package-manifest.md`) |
| Package digests | all 15 files equal `package-manifest.md` (shasum -a 256) — PASS |
| Package fixtures on this commit | `check-pf-enforce` 43/43, `check-host-boundary-effective-u7` 17/17, `check-pf-attest-helper` 22/22 — PASS |
| Full regression evidence | `.local/evals/phase-06-u7/u7-check-1.log`: all six steps PASSED (unit 1131, integration 774, backup/restore). Note: it records `e704f15` + DIRTY tree, i.e. the uncommitted content later committed as `9f17d9d`; `e704f15..9f17d9d` touches only scripts/ and docs/ (no Haskell). Not re-run on the commit itself |
| Runtime release | not installed yet; `install-runtime --release 9f17d9d` will print its digest (Part 1) |
| Prior install residue | none: no `_lockstep_capsule` record, no `/Users/Shared/lockstep`, `/usr/local/libexec/lockstep`, `/etc/lockstep`, `/var/run/lockstep`, enforcement log, `/etc/sudoers.d/*`; `/etc/pf.anchors` holds Apple's `com.apple` only |
| Owner groups | `_lockstep_capsule` not among them (expected before Part 1) |
| Network | en0 `192.168.1.236`, default gateway `192.168.1.254` (en0) — gateway matches the plan; LAN address is current, not historical |
| Lockstep service | `lockstep-service` running (installed `d00e26c`, clean), stopped by §C's first step |
| Owner containers | `personal-site-preview-1`, `personal-site-fixture-preview-1`, `personal-site-screenshots-run-…` (personal-site_default), `lockstep-postgres` (lockstep-net) up |
| Owner-UID capsules (`.local/cvm/capsules/lima`) | `lockstep-brigid1`, `lockstep-brigidv`, `lockstep-vmq1`, `lockstep-vmv1` all **Running** (12+12+4+4 GiB; host 64 GiB, 10 CPUs). Not touched by this update; no VM network is to be started or stopped during D-11 (V16) |
| Default Lima home | no instances |
| Disk | 1.2 TiB free |
| Engineering transaction | none known in flight; the service is stopped before any privileged step |
| pf state | not readable without privilege; captured as P0 by the owner |

## 2. Observations before installation (reported, not changed)

1. **V12 is vacuous until R5.** D-11 V12 expects `capsule-preflight --unattended` to refuse during V11. Before R5 the
   preflight refuses on this Mac anyway (`pf-unreadable`, R5), so its PASS proves nothing. The R5 correction re-runs
   V12's question against the corrected preflight.
2. **§4.7 measurements beyond the script.** `check-d11-host` V11/V11b observe detection after a fixed 20 s and
   restoration after another 20 s. Update 8 §4.7 also asks for detection/restore times, whether an established
   protected connection survives, whether new protected traffic succeeds during the gap, and whether the guest stays
   active. These need an additional attended measurement after D-11 (§4 below), not an edit of the qualified script.
3. **No GUI logout (owner decision, 2026-11-24).** The runbook's "LOG OUT AND IN" after `dseditgroup`
   (`P6-U5/d6-sec-decisions.md:115`) only serves the owner's processes reaching the group's 0750 state and exchange.
   Replaced by a test: `scripts/capsule/d6-sec-install-part1 --session-check` (no privilege) checks whether this
   already-open session reaches them (macOS may resolve the new membership dynamically). If it does not, the owner's
   Lockstep work (helper, D-11) runs from a fresh login shell in one terminal tab (`sudo login -f tab`); the GUI
   session is untouched. Recorded as a deviation from §C.
5. **Part 1 as one command:** `sudo scripts/capsule/d6-sec-install-part1 --id 401` (Update 8 addition, not part of the
   v4 package). It runs §C Part 1's lines unchanged (dscl, dseditgroup, the package's `install-boundary-dirs` and
   `install-runtime`, the package's sudoers file) after refusing on any digest, git, id, account or sudoers mismatch, and
   verifies each step; then the sudo-boundary tests as the owner (positive, two negatives, and a control that root is
   not reachable without a password). Writes nothing to pf or launchd. Model-free check
   `scripts/lib/check-d6-sec-install-part1` 38/38, registered in the lint step. Independent read-only review
   (`.local/evals/phase-06-u8/review-part1.md`): **H1** real dscl prints `dsAttrTypeNative:IsHidden:`, so the account
   check could never pass (a first run would have made the account and stopped; confirmed on `_mbsetupuser`) — fixed,
   and the stand-in now prints it so (C1, C3, C26); **M2** the other-`--state` negative passed if the runtime, not sudo,
   refused — now sudo's own refusal is required (C31); **M3** running helper, the root control and `visudo` were
   checked only after changes — now in step 0 (C21, C24, C35); **M4** pre-existing `/Users/Shared/lockstep` or
   runtime releases (which `--uninstall-all` deletes) are refused (C33, C34); **M5** the manifest itself and every used
   file are compared byte for byte with the package commit (`rev-parse` vs `hash-object --no-filters`, fsmonitor off;
   C38); **M6** stand-ins made faithful (dscl format, argument-checking git, install-runtime refusal C32); L7 wording,
   L8 session check decides on the state dir only, L10 `dscacheutil` id check (C36, C37), L13 other members refused at
   step 0 (C25). Not changed: L11 (the undo is `--uninstall-all`, heavier than a partial Part 1 needs; it refuses
   nothing here), L12 (the two Update 8 scripts are outside the v4 manifest; they are reviewed here instead).
   Pre-check on the real host (unprivileged): package manifest blob equals the commit's; uid 401 unresolved in any
   node; **a control helper is running** (pid 90993, since 2026-11-13, `--runner`): the script, and `install-runtime`
   itself, refuse until `./lockstep stop` stops it.
4. **Independent restoration path:** `sudo scripts/capsule/d6-sec-rollback` (Update 8 addition, not part of the v4
   package and never installed; implements §F with verification and an automatic fallback; model-free check
   `scripts/lib/check-d6-sec-rollback` 42/42, registered in the lint step). Independent read-only review: no forbidden
   operation, no wrong-target deletion; findings fixed and each given a check case: **H1** a network rollback was
   undone at the next reboot (bootout does not persist; now `launchctl disable` too, R18/R21); **M1** a failed VM
   listing read as "none running" (now an unconditional `pkill -u _lockstep_capsule` + `pgrep` check, R19); **M2** the
   fallback options file could un-skip another interface / drop a loginterface / be stale (now refused, and made fresh
   from P0 every time, R22); **M3** `--uninstall` went on after an unexplained P0 difference (now stops, R25); L1–L6
   (stdin in loops R20, probe residue after reboot R23, InternetSharing diff printed, `--test-root` refused under sudo
   R16, evidence chowned to the owner, failed child read not "empty" R24). Card: `docs/gates/P6-U8/rollback-card.md`.
   Container lint (shellcheck) not yet run on it.
   `lockstep-pf-enforce --remove` is the runbook's rollback. A second path that
   needs neither this session nor the enforcement script: P0's own options file, generated (unprivileged) right after
   P0 with `docs/gates/P6-U6A/files/e-u6a-1-options.sh .local/evals/d6-sec-v4/P0 .local/evals/d6-sec-v4/P0-options`;
   `sudo pfctl -O -f .local/evals/d6-sec-v4/P0-options/lo0-reskip.pf` restores P0's options including `lo0 (skip)`,
   and `sudo pfctl -a com.apple/100.lockstep -F rules` then `sudo pfctl -a com.apple/100.lockstep -F Tables` empty the
   child (exactly what `--remove` does; never `-F all`, which also flushes pf's global states). Both are the E-U6A-1 /
   v4 qualified operations.

## 3. Installation log

### Stage 0 — P0 (owner, 2026-11-24 10:39 local)

- `scripts/service stop`: `lockstep-service: not running` afterwards (installed `d00e26c` stays installed).
- `sudo e-u6a-1-snapshot.sh .local/evals/d6-sec-v4/P0`: done.
- **P0 `compare.txt` is byte-identical to E-U6A-1 repeat `SB-restored`** (the last characterized state): pf Enabled
  (up 22 days), holder `pfd` only, `lo0 (skip)` only, no `com.apple/100.lockstep`, the empty
  `com.apple/100.lockstep-probe` (D2) listed, InternetSharing's anchors/rules/tables unchanged, hostid `0x816b9305`,
  debug Urgent, no loginterface. → matches the characterized host; no stop condition.
- Hand fallback file: `.local/evals/d6-sec-v4/P0-options/lo0-reskip.pf` (generated unprivileged from P0).
- Boundary id: UniqueIDs and PrimaryGroupIDs 401–499 in use: only 441 (`_oahd`). **UID/GID 401** chosen (free as both).

### Part 1 (owner, 2026-11-25 03:46Z)

- `./lockstep stop` (the control helper, pid 90993), then `sudo scripts/capsule/d6-sec-install-part1 --id 401`:
  **exit 0**, evidence `.local/evals/d6-sec-v4/part1-20261125T034619Z/`.
- Account `_lockstep_capsule` uid/gid 401, shell `/usr/bin/false`, home `/Users/Shared/lockstep/cvm-boundary-home`,
  hidden; group members: `tab` only. Shared tree made and checked.
- **Runtime release `9f17d9d`: `runtime-release sha256:7ccdcdb01af6ef4638929c0b9a363641536c28abd528aa4d97a219c35d2c38cd`**
  (D-11 `--release`).
- Sudoers drop-in root:wheel 0440, parses. Control: tab cannot reach root without a password. Positive: the rule
  reaches the runtime as `_lockstep_capsule` (`capsule-runtime 1 inspect refused reason=capsule-unknown`). Negatives:
  another command, and another `--state`, refused by sudo.
- No logout: `--session-check` exit 0 from the owner's terminal and from this Claude session (`_lockstep_capsule`
  listed in `id -Gn`; the 0750 state listable). Deviation from §C's "LOG OUT AND IN": not needed on this Mac.

### Part 2 — BLOCKED before any pf change (package defect; Planner decision)

`scripts/capsule/d6-sec-install-part2` (Update 8 addition; check `scripts/lib/check-d6-sec-install-part2` 37/37,
registered in lint) was reviewed independently (`.local/evals/phase-06-u8/review-part2.md`) before it was run. The
review found that **the packaged `lockstep-pf-enforce` (`scripts/capsule/pf-enforce`, 9f17d9d, digest `bf43b434…`)
cannot run on this Mac**:

- `pf-enforce:98-99` requires every ancestor of its state directory `/var/run/lockstep` to be root's (or its own),
  ACL-free, and not group/other-writable unless sticky (`ancestors_ok`, lines 86-96).
- This Mac's `/private/var/run` is `root:daemon drwxrwxr-x` (0775), not sticky (observed 2026-11-25, `ls -ld`; the
  stock macOS mode).
- So `--check`, `--apply`, `--remove` and the daemon's every run exit 70. The reviewer reproduced it unprivileged
  with the real script and a 0775 parent; with a 0755 parent it gets past this check.
- Had Part 2 been run as packaged, it would have loaded the child, then stopped at step 4 and rolled back. That is
  fail-safe, since lo0 was never un-skipped, but it is a pointless pf change. The Part 2 script now refuses this
  before step 1 (R19).
- Not caught by `check-pf-enforce` (its state dir is a temporary directory) nor by any earlier qualification. E-U6A-1
  never ran pf-enforce; its scripts kept no state under /var/run.

Possible corrections, which are a package amendment and so not this update's to make:
- (a) `ancestors_ok` accepts a root-owned ancestor that is writable only by a system group (wheel, daemon);
- (b) move the state directory (for example to `/var/db/lockstep`, root:wheel 0755 ancestors). This also touches the
  attestation's `/var/run/lockstep/pf-attestation`, which `pf-attest-helper` writes and `host-boundary-effective` reads
  by default, both plists' arguments, and §C/§F's paths.

Either way the change is to digest-pinned privileged files. Per the handoff ("Do not install a locally edited
privileged script without rebuilding and independently reviewing the affected qualification"), it needs a rebuilt
package, new fixtures for the real macOS `/var/run` mode, and an independent review. Chmodding Apple's `/var/run` is
not authorized.

State left on the host: Part 1 only (account, group, shared tree, runtime release, sudoers drop-in). There is no pf or
launchd change; P0 still holds.

Review-part2 findings fixed in the Part 2 script meanwhile:
- H1 pre-check (R19);
- M2: both helper-state levels 0700, which `mkdir -m 700 -p` did not give; also an existing non-0700 helper state is
  refused (R20);
- M3: INT/TERM/HUP is a stop condition and rolls back.

Open:
- M4: the network checks do not cross lo0, nor reach the owner's Lima VMs (D-11 V16 does);
- L5–L13: listed in the review.

### Update 8A — the package corrected (no host change)

Owner disposition Option B (`.local/plans/phase-06_update8a.md`):
- the state moved to `/var/db/lockstep` (root:wheel 0755 ancestors, verified), boot-scoped;
- `ancestors_ok` is not relaxed.

Record and return packet: `docs/gates/P6-U8A/state-relocation.md`. Package: `docs/gates/P6-U8A/package-manifest.md`,
awaiting the owner's commit and approval.

Part 1 was re-verified unchanged (state-relocation.md §6). Part 2's command becomes
`sudo scripts/capsule/d6-sec-install-part2 --part1 .local/evals/d6-sec-v4/part1-20261125T034619Z`.

## 4. D-11 and policy-loss measurements

(pending)
