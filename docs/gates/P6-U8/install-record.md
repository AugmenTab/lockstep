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
committed on the owner's word as `e3f1d21` (manifest digests re-verified just before the commit).

Part 1 was re-verified unchanged (state-relocation.md §6). Part 2's command becomes
`sudo scripts/capsule/d6-sec-install-part2 --part1 .local/evals/d6-sec-v4/part1-20261125T034619Z`.

### Part 2 — installed and verified (owner, 2026-11-25 15:16Z)

The owner ran `./lockstep stop`, then Part 2.

The first attempt was split over two lines by the terminal, so the script got `--part1` without its folder. It exited
64 at argument parsing, before any check or change, and printed nothing.

The second attempt (`--part1 .local/evals/d6-sec-v4/part1-20261125T034619Z`) completed with this result:

```
RESULT: Part 2 installed and verified. rules-sha256 bbbc46f5bef42a29b6376c1dafe80a3da7fa9ce6e5aa00171ae1c5e6eaa5b1ff
```

Evidence is in `.local/evals/d6-sec-v4/part2-20261125T151621Z/` (part2.log, P1, P2, the diffs, child-rules.txt,
child-table.txt, pf-enforce.conf, host-boundary).

- **Package:** manifest digests match, and the files match commit `e3f1d21` byte for byte.
- **Part 1 matches its record:**
  - uid/gid 401;
  - runtime release `sha256:7ccdcdb0…` (every file);
  - sudoers drop-in;
  - shared tree.
- **P1 vs P0:** `P1-vs-P0.diff` is empty (InternetSharing aside).
- **Network before:**
  - the host reaches https://www.apple.com (200);
  - the VM network (`personal-site-preview-1`) does too.
- **Child `com.apple/100.lockstep`:**
  - rules-sha256 `bbbc46f5…`, 4 rules, all `user = 401`;
  - table-sha256 `ccf9aef7…`, 16 entries.
- **pf-enforce:**
  - `--check` exit 3 (lo0 skipped);
  - `--apply` exit 0;
  - `--check` exit 0 (lo0 filtered).
- **P2:**
  - `P2-unexpected.diff` is empty;
  - `P2-vs-P1.diff` is exactly the child's anchor line, its 4 rules and 16-entry table, and `lo0 (skip)` removed (I
    read it).
- **Record:** `.local/d11-helper/capsule/host-boundary` (0600) names the anchor, `_lockstep_capsule` and the rules
  digest above.
- **Daemons:**
  - `com.lockstep.pf-enforce` and `com.lockstep.pf-attest` are bootstrapped;
  - `host-boundary-effective --unattended` gave PASS.
- **Network after:** both reach the site again.

**Independent re-check (me, unprivileged, ~15:17Z):**
- `host-boundary-effective --unattended` again gave PASS.
- `/var/db/lockstep` holds `pf-attestation`, `pf-enforce.boot` and `pf-enforce.status`, all root:wheel 0644, with no
  ACLs (`ls -le`).
- The boot session is `4E42D85C-EFA9-4057-A8A5-20749C922A01`.

**Follow-up for the next package revision (not fixed; editing the package changes its digest):**
- With a flag missing its value (`--part1`, `--out`, `--test-root`), Part 2 exits 64 silently.
- It should print the usage line, as the other usage errors do.

## 4. D-11 and policy-loss measurements

### D-11 run 1 — FAILED (42 failures): refusal, returned to the Planner

The owner ran D-11 attended at 2026-11-25 ~15:18Z. It finished at ~17:35Z with `check-d11-host: 42 failure(s)`.
Evidence:
- the output, condensed and with the repeated getcwd lines elided: `.local/evals/phase-06-u8/d11-run-1.txt`;
- the boundary runtime journal.

The first attempt was refused at argument parsing, because I gave `--release` with a `sha256:` prefix. Nothing ran.

**What D-11 did establish (PASS):**
- **Installation:**
  - the installed release is the reported one;
  - the shared tree and the sudoers file are exact;
  - pf is enabled;
  - the child's rules match uid 401;
  - the main ruleset is the pre-install one;
  - the child is com.apple's first child;
  - `pf-enforce --check` passes, and lo0 is not skipped;
  - the policy attestation passes, and the helper snapshot matches `pfctl -s rules`.
- **The rule acts on lo0:**
  - V1c: lo0 Block counters rose;
  - V1b: the child is evaluated, and its block rules matched V3's attempt;
  - V3u: the boundary guest's UDP to the host's LAN address was blocked, while the host's own datagram arrived;
  - V3c: an unconfined capsule (the owner's uid) reaches the same service.
- **Drift:**
  - V11b: a re-skipped lo0 is detected (`interface-skipped`);
  - V12: the unattended preflight refuses;
  - V11: the daemon reloaded the child and killed the states.
- **Unchanged:**
  - V16: InternetSharing's controls and pf's options;
  - V18: the owner's container keeps IP, DNS and HTTPS;
  - V18: the host keeps DNS and HTTPS.

**The failures fall into five causes.**

1. **The boundary capsules never became usable (finding F-D11-1, design level).** This is about 30 FAILs:
   provision, snapshot and start, and every guest-side check (V3, V4–V9, V6b, V7, V8, V13, V18 guest).
   - **What happened:** `provision d11a` and `provision d11b` each ran ~10 minutes, then failed with
     `vm-start-failed`. The VMs did start: V2b found d11a's host agent running as uid 401. But every guest command
     failed with `ssh: connect to host 127.0.0.1 port 60809: Operation timed out`.
   - **Diagnosis:** the policy blocks the boundary user's own control path to its VM. Lima's host agent and
     `limactl shell` run as uid 401 and reach the guest over TCP to a forwarded port on 127.0.0.1. The child's rules
     block exactly that:
     - `block return out quick proto tcp from any to (self) user = 401`;
     - `… to <lockstep_private> user = 401`, where the table contains 127.0.0.0/8 and ::1.

     While lo0 was skipped (every run before v4), loopback was never filtered, so this path always worked. The v4
     change that un-skips lo0 (needed to stop the guest reaching host services over loopback) also cuts the runtime's
     SSH control channel.

     The owner-uid capsule (V3c) works in the same conditions. No stage of E-U6A-1 ran a boundary capsule with lo0
     un-skipped.
   - **Confidence:** high, but inferred. Confirming it directly needs privileged reads: pf's block counters for uid
     401 to 127.0.0.1, or the host agent's log in the 401-only Lima home. I did not do those.
   - **Not a breach:** the guest-side FAILs are "could not run the probe", not "the probe got through".
   - **Planner decision needed.** The uid cannot tell guest traffic from control traffic, because Lima's user-mode
     network and its SSH both live in the uid-401 host agent. Options to evaluate:
     - (a) move the runtime's guest control off TCP loopback, for example SSH over a Unix socket or vsock, if the
       installed Lima and its VM type support it, and keep the rules as they are;
     - (b) a narrow loopback pass for uid 401. This is weaker: the port is dynamic, and anything else listening on
       that port would be reachable.

     Either one changes the package, so it needs a new review and approval.
2. **V0c ×4: the harness's `pipefail` (false negatives).** `check-d11-host` sets `-o pipefail` (line 35). The four
   checks pipe a command that is meant to fail (a refusal) into `grep -q`, so a correct refusal reports FAIL. I re-ran
   two of them by hand:
   - the installed runtime answered `capsule-runtime 1 inspect refused reason=capsule-unknown` (exit 65) with no
     password;
   - sudo refused the repository's runtime with `sudo: a password is required`.

   Both are the expected outputs.
3. **V3 control, V18 host IP and V18 host LOOPBACK: macOS has no `timeout` (harness).** These are the host-side checks
   that call `timeout 5 bash -c …`, and `command -v timeout gtimeout` finds nothing on this Mac. The host checks that
   use `curl -m` passed.
4. **V15 and V0 (chain), and V11/V11b "restored" (harness setup):**
   - the control helper exited at once: `helper/channel.key is missing or invalid`;
   - D-11 creates `helper/`, but not the channel key the helper requires (`scripts/control-helper:161`);
   - with no helper, the full attestation reports `runtime-binding-stale`, so V11 and V11b's "attestation passes
     again" fail even though the pf part was restored (V11's daemon log line passed).
5. **V11's reason (F-D11-2, `pf-attest-helper`):**
   - a flushed child was refused, but for `policy-unreadable: … could not read table: No ALTQ support in kernel`
     rather than the expected `anchor-absent`;
   - it still fails closed;
   - the helper's table read takes pfctl's ALTQ notice as an error when the child is empty.

Also observed:
- the boundary user cannot enter the repository, so every runtime call printed getcwd warnings;
- the runtime and D-11 should run from `/` (harness or runtime);
- D-11 took ~2 h 15 min, mostly four ~10-minute provision timeouts and ~30 SSH timeouts of ~75 s each.

**Host state after the run (me, unprivileged, 22:48Z):**
- no process as uid 401 except macOS's per-user `distnoted` and `lsd`;
- the journal shows d11a and d11b destroyed;
- `com.lockstep.pf-enforce` is loaded, with last exit 0;
- V16 found InternetSharing's controls and pf's options unchanged.

The D-11 helper state now holds `capsule/config` (and the record). A re-run needs a fresh dedicated helper state with
the record copied in.

**Not done:**
- V10 (reboot), the §4.7 measurements, R5 and the remaining Update 8 steps all wait on the Planner's decision on
  F-D11-1;
- I changed no package file;
- the policy stays installed and fail-closed; the rollback (`scripts/capsule/d6-sec-rollback`) is the owner's call.
