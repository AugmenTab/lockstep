# Phase 06 Update 8A — privileged state relocation (D6-SEC v4.1)

Handoff: `.local/plans/phase-06_update8a.md` (owner disposition: Option B).

**Scope:** code, package, documentation and model-free tests only. Nothing was installed or loaded:
- no firewall rule was loaded;
- lo0 was not touched;
- no LaunchDaemon was installed;
- no privileged command was run.

Package manifest: `docs/gates/P6-U8A/package-manifest.md`.

## 1. The defect and its reproduction

- `scripts/capsule/pf-enforce` (v4, `9f17d9d`, `bf43b434…`) keeps its state in `/var/run/lockstep`.
- Its trust rule (`ancestors_ok`) requires every directory above that to be root's (or its own), without an ACL, and
  not group/other-writable unless sticky.
- On this Mac `/private/var/run` is `root:daemon drwxrwxr-x` (0775), not sticky. This is macOS's stock mode, observed
  2026-11-25 with `ls -ld`.
- So `--check`, `--apply`, `--remove` and every daemon run would exit 70.
- The Update 8 review reproduced it unprivileged with the real script: exit 70 under a 0775 parent, and past the check
  under a 0755 parent (`.local/evals/phase-06-u8/review-part2.md` H1).
- The same rule now has fixtures:
  - `scripts/lib/check-pf-enforce` F19 (a 0775 non-sticky parent, and grandparent, refused);
  - `scripts/lib/check-state-dir-u8a` A2 and B2 (the attestation's consumer and producer).
- The fixtures could not catch the defect before, because they kept the state in a temporary directory.

## 2. The selected state directory and the host's ancestry

**`/var/db/lockstep`.** `ancestors_ok` is not relaxed, and macOS's `/private/var/run` is not changed.

Observed with `ls -ldeO` on 2026-11-25. None of them has an ACL, and `/var/db/lockstep` itself does not exist yet.

| Path | Owner | Mode | Flags |
|---|---|---|---|
| `/` | root:wheel | 0755 | sunlnk |
| `/private` | root:wheel | 0755 | sunlnk, hidden |
| `/private/var` | root:wheel | 0755 | sunlnk |
| `/private/var/db` | root:wheel | 0755 | sunlnk |
| `/var` | root:wheel | symlink to `private/var` | restricted, hidden |

- Every check resolves the physical path (`cd -P`), so `/var` is followed, never trusted as a link.
- `/var/db/lockstep` is made by the first daemon run (`mkdir -m 755`) as root:wheel 0755.

## 3. What changed, and why

Every component now uses the one path `/var/db/lockstep`:
- `pf-enforce` keeps its state there;
- `pf-attest-helper` writes `/var/db/lockstep/pf-attestation` there;
- `host-boundary-effective` reads that snapshot by default;
- the rest are D-11 (`check-d11-host`), the Part 2 installer and the rollback.

Neither plist passes a path. There is no environment-based path override: the only paths are each script's fixed
default, and the tests' existing `--state-dir`, `--output` and `--snapshot` options, which the root-owned plists never
set. `check-state-dir-u8a` C1–C5 check this.

**Why boot scoping.** `/var/db` survives a reboot and `/var/run` did not, so v4's "a reboot clears the latch" (§A.1)
would have silently stopped being true. Worse, after every reboot:
- a pending options marker from the previous boot would have been compared with pf's rebuilt options (a new hostid);
- that comparison would have latched;
- enforcement would never have resumed, which defeats D-11 V10.

**How it is boot-scoped (`pf-enforce`).** The state belongs to a boot session:
- `pf-enforce.boot` holds `kern.bootsessionuuid` (Linux: `boot_id`). It is a session id, not a time, so a clock step
  cannot make an old latch look like another boot's.
- The first `--apply` or `--remove` of a new session runs under the lock. It discards the previous session's latch,
  pending marker, status and work directories, and logs what it discarded.
- `--check` reports a latch of this session only, and writes no state.
- A lock of another session is stale whatever its age. This also closes v4 review F11's residual: a pid reused after
  a reboot.
- The status line names its session. It is a log, never evidence: `--check` and the attestation read pf
  (F22: a persisted "enforced" status does not make `--check` pass).

**The attestation.**
- The helper:
  - writes `boot-session <id>` into each snapshot;
  - checks its output directory's ancestors with `pf-enforce`'s rule;
  - refuses a non-regular file in the snapshot's place;
  - clears temporary files of killed runs after 5 minutes.
- The consumer (`host-boundary-effective`):
  - checks the snapshot directory and every ancestor: root's, no ACL, not group/other-writable unless sticky (and the
    directory holding the snapshot writable by nobody else, sticky or not);
  - refuses a linked snapshot directory;
  - refuses a snapshot of another boot in two independent ways:
    - its `boot-session` line must equal this boot's;
    - and `written-at` must not precede `now − uptime`. A new `--uptime` option exists for fixtures; by default the
      host's value is used, from `/usr/sbin/sysctl kern.boottime` or `/proc/uptime`.
  - Freshness (60 s), integrity, root ownership and the refusal of malformed snapshots are unchanged.
- **ACL detection** (review M1, all five scripts): macOS `ls -ld` shows `@`, not `+`, when a directory has extended
  attributes too, so ACLs are read from `ls -lde`. Any entry line counts. Other systems use `+`. An unreadable listing
  counts as an ACL.

**Part 2's installer** now takes `--part1 DIR` (Part 1's evidence directory). It refuses unless the installed Part 1 is
exactly what that run recorded:
- the account and group with the recorded id, shell, home, hidden flag and sole member;
- the release manifest with the recorded digest, and every file it names (digest, root's, not writable by others);
- the sudoers drop-in: the package's file, root:wheel 0440;
- the shared tree's owners and modes;
- no boundary process.

Its own manifest is the new one, and it includes the rollback and the sudoers file.

**Unchanged:**
- `ancestors_ok` and every existing refusal;
- the rules file, the configuration template, both plists, newsyslog;
- the snapshot and options tools;
- `host-boundary`, `install-runtime`, `install-boundary-dirs`, the sudoers file and the Capsule Runtime (D1).

## 4. Regression qualification (Update 8A §4)

| §4 item | Where | Result |
|---|---|---|
| 1 the Mac's `/private/var/run` mode refused | check-pf-enforce F19; check-state-dir-u8a A2, B2 | PASS |
| 2 a protected state directory accepted | F19 (0755 parent, made 0755), A1, B1 | PASS |
| 3 group-writable non-sticky ancestors refused | F19 (grandparent), A2, B2 | PASS |
| 4 linked or substituted directories refused | F20 (link, file in place, other owner), F20b and A13/B7 (ACL + xattr), A4, B4, A14 (third uid, root run) | PASS |
| 5 wrong state-directory owner or mode refused | F20 (0775; owned by another uid), A3, A11 | PASS |
| 6 one approved path everywhere | C1–C5, F23, check-d6-sec-install-part2 E4 | PASS |
| 7 pre-existing incompatible files refused | F20 (a file in the directory's place; a linked boot marker), B3, Part 2 R6 (`/var/db/lockstep` exists) | PASS |
| 8 old snapshots cannot authorize after a restart | A6, A10 (consumer); F21 (`pf-enforce`'s previous-boot latch, pending marker and lock; `--check` read-only) | PASS |
| 9 missing or stale snapshot refused unattended | A8 (`snapshot-missing`, `snapshot-stale`) — see the note below | PASS |
| 10 runtime and sudoers boundaries unchanged | D1 (vs `9f17d9d`); Part 2 R21–R29 against the installed Part 1 | PASS |

Note on item 9: `scripts/capsule-preflight` does not read the snapshot. It still runs `host-boundary`, which reads
pfctl directly; that is Update 8's open R5 correction, not part of this update. The refusal is shown for the
attestation the Supervisor runs before unattended work (`src/Lockstep/Effects/HostBoundary.hs`, default snapshot path).

Focused results, on macOS:

| Check | Result |
|---|---|
| check-pf-enforce | 0 failures (F19–F23 new) |
| check-state-dir-u8a | 30/30 (A14 not run unprivileged) |
| check-pf-attest-helper | 0 failures |
| check-host-boundary-effective | 0 failures (also -u4, -u6a, -u7, -review) |
| check-d6-sec-install-part2 | 47/47 |
| check-d6-sec-rollback | 0 failures |

In the Linux check container: the same checks (A14 runs there; F20b, A13 and B7 need `setfacl`, which the container
may lack, and say NOT RUN rather than PASS).

Full repository qualification: `scripts/check --integration` → see §8 (`.local/evals/phase-06-u8a/check-2.log`).

`check-1.log` failed in lint on a Linux-only bug in the Part 2 pre-check: `stat -f` before `stat -c`, and GNU's
`stat -f` reports the file system. It was fixed; every other script already tries `stat -c` first.

## 5. Independent review

Read-only review of the changed privileged files and their consumers: `.local/evals/phase-06-u8a/review-8a.md`.
It found 0 High, 1 Medium, 10 Low and 1 Info.

| Finding | Disposition |
|---|---|
| M1 ACL check blind when the directory also has xattrs (reproduced) | **fixed** in all five scripts; F20b, A13, B7 |
| L2 "before last boot" was clock-only | **fixed**: `boot-session` in the snapshot, compared by the consumer; A10 |
| L3 `--now` without `--uptime` mixes fixture and host time | accepted: the fixtures only; production uses one clock |
| L4 F21 could not see `--check` resetting state | **fixed**: F21 asserts marker and latch unchanged after `--check` |
| L5 test gaps | **fixed**: ACL (F20b, A13, B7), third-uid ancestor (A14, root run), empty test owner (A12). Not fixed: "uptime unreadable" (no override exists, by design), and D1 needs a clone with history (the canonical one has it) |
| L6 stale `/var/run` in d6-sec-v4.md §A.1 and §F | **fixed** |
| L7 the installed service (`d00e26c`) has an older consumer that reads `/var/run` | reported: unattended runs from that service refuse (`snapshot-missing`), which fails closed, until the service is reinstalled from the package commit. D-11 uses the repository's copy |
| L8 helper temp files survive reboots | **fixed**: cleared after 5 min; B6 |
| L9 a previous-boot lock without a `boot` file is judged by age | accepted: only a microsecond crash window; at most 5 min delay, fail-closed |
| L10 an empty owner lookup matched an empty test variable | **fixed** (`trusted_uid`); A12 |
| L11 release files' mode not checked | **fixed** (not group/other-writable) |
| Info 12 a sticky world-writable directory directly holding the snapshot | **fixed** (refused; A11) |

## 6. Part 1, preserved

Verified 2026-11-25, unprivileged and read-only, against the Part 1 record (`docs/gates/P6-U8/install-record.md`,
evidence `.local/evals/d6-sec-v4/part1-20261125T034619Z/`). Nothing differs.

| Item | Observed |
|---|---|
| Account | `_lockstep_capsule` UniqueID 401, PrimaryGroupID 401, shell `/usr/bin/false`, home `/Users/Shared/lockstep/cvm-boundary-home`, `dsAttrTypeNative:IsHidden: 1` |
| Group | PrimaryGroupID 401, GroupMembership `tab` |
| Runtime release | `/usr/local/libexec/lockstep/release-manifest` sha256 `7ccdcdb01af6ef4638929c0b9a363641536c28abd528aa4d97a219c35d2c38cd` (root 0444, release `9f17d9d`, execution-user `_lockstep_capsule`); its four files match their manifest digests |
| Sudoers | `/etc/sudoers.d/lockstep-capsule` root:wheel 0440, 1821 bytes, the size of the package's file. Its content is readable by root only; Part 2 compares it (R24) |
| Shared tree | `/Users/Shared/lockstep` 0:0 0755; `cvm-boundary` 401:401 0750; `cvm-boundary-home` 401:401 0700; `cvm-exchange` 501:401 0750 |
| Boundary operations | none: no process of `_lockstep_capsule` (`pgrep -u`); no Lockstep helper |
| Part 2 | absent: no `/etc/lockstep`, `/var/db/lockstep`, `/var/run/lockstep`, rules file or plists |

## 7. Updated Part 2 installation and rollback (for the owner's approval; not run)

After the package commit exists and the owner has approved it:

```sh
cd /Users/tab/personal/lockstep
git status --porcelain                                   # clean
git log -1 --format=%H -- docs/gates/P6-U8A/package-manifest.md      # the package commit
shasum -a 256 <the files in package-manifest.md>         # every digest as listed
./lockstep stop                                          # the control helper (Part 2 refuses while it runs)
sudo scripts/capsule/d6-sec-install-part2 --part1 .local/evals/d6-sec-v4/part1-20261125T034619Z
```

Changes from v4 §C Part 2:
- the state is `/var/db/lockstep`;
- Part 2 checks the installed Part 1 against its evidence;
- the rest is the same sequence (child load, digests, configuration, `--check` / `--apply` / `--check`, P2, record,
  helper, plists, bootstrap, attestation).

Any stop after pf changed runs `scripts/capsule/d6-sec-rollback` at once.

Rollback, unchanged in use (`docs/gates/P6-U8/rollback-card.md`): `sudo scripts/capsule/d6-sec-rollback`, then
`--uninstall`, which now removes `/var/db/lockstep`. The manual last resort on the card needs no state path.

## 8. Full qualification

`scripts/check --integration`, run on the working tree in the dev container (`.local/evals/phase-06-u8a/check-3.log`):
- format, lint and static checks, build, unit (**1131 passed**), the no-live-model guard, integration (**774 passed**)
  and the backup/restore round trip: **all PASSED**.
- Lint ran every focused check above, in Linux. F20b, A13 and B7 said NOT RUN there (no `setfacl`); they pass on macOS.
- Earlier runs:
  - `check-1.log` failed on the Part 2 `stat` order, then fixed;
  - `check-2.log` failed because A12 was vacuous as root (the container): its snapshot was root's, which is trusted.
    Fixed by making the snapshot a third uid's. A test change only; no packaged file changed.
- It qualifies the uncommitted tree whose packaged files have exactly the digests in `package-manifest.md`.

## 9. The next attended authorization request

The owner is asked to approve, in this order:

1. **The package**: commit the working tree (D6-SEC v4.1, `docs/gates/P6-U8A/package-manifest.md`) on `phase-6`.
   - That commit is the package identity: Part 2 refuses until it exists.
   - Commit only on the owner's word; no push.
2. **Part 2, attended**, from `/Users/tab/personal/lockstep`, by the owner at the terminal:
   - check the package: a clean tree, `git log -1 -- docs/gates/P6-U8A/package-manifest.md`, and the manifest's
     `shasum` line;
   - `./lockstep stop`;
   - `sudo scripts/capsule/d6-sec-install-part2 --part1 .local/evals/d6-sec-v4/part1-20261125T034619Z`.
   - It changes pf only by the child load and `lockstep-pf-enforce --apply` (the options-only lo0 un-skip).
   - It installs `/etc/pf.anchors/com.lockstep.capsule`, `/etc/lockstep/pf-enforce.conf`, the two
     `/usr/local/libexec/lockstep-pf-*` scripts, newsyslog, and both LaunchDaemons (bootstrapped). `/var/db/lockstep`
     is made by the daemons.
   - Any stop after pf changed rolls back at once.
3. **Then D-11**, immediately after, with `--release 7ccdcdb01af6ef4638929c0b9a363641536c28abd528aa4d97a219c35d2c38cd`
   as in d6-sec-v4.md §C. V10 is the attended reboot; it now also checks the boot-session reset.

Not requested here:
- reinstalling the Lockstep service from the package commit (L7; until then its unattended runs fail closed);
- the R5 preflight correction;
- Gate D.
