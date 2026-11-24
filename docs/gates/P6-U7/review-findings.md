# Independent security review: Phase 6 Update 7 (D6-SEC v4 Part 2, pf enforcement)

Reviewer: Claude (subagent). Review only; no repository file was edited. Model-free fixtures were run as they stand:
check-pf-enforce (0 failures), check-host-boundary-effective-u7 (0 failures), check-pf-attest-helper (0 failures).
pfctl, sudo and launchctl were not run.

Overall: no finding where pf-enforce changes pf state beyond the child, lo0's skip flag and the documented state kill
(apart from the restore-path and partial-load hazards below). The attestation's child-placement logic fails closed on
every case I tried. The main problem is functional. The table comparison will very likely never match on the real
Mac, so --apply dies every 30 s and never un-skips lo0 (F1). There are also two check-d11-host defects: V11 always
reports a false FAIL, and an interruption between bootout and bootstrap leaves nothing enforcing.

---

## High

### F1. The child's table can never compare equal on macOS (`::ffff:0:0/96` is printed as `::ffff:0.0.0.0/96`)
- pf-enforce:170-179 (`table_members`, `child_ok`); files/com.lockstep.capsule:6
- `table_members` turns the file's entries into text and compares them literally with `pfctl -T show`. pfctl prints
  table entries with `inet_ntop`. BSD/macOS `inet_ntop` prints an IPv4-mapped address in mixed notation, so
  `::ffff:0:0/96` comes back as `::ffff:0.0.0.0/96`. The child's table was never loaded on the real Mac (stage A
  loaded probes only), so no evidence covers this. The stand-in pfctl echoes the file's spelling back
  (check-pf-enforce:91), so the fixture cannot catch it.
- Failure on the real Mac: `child_ok` is always false. `--apply` reloads the child every 30 s, then fails `child_ok`
  and exits 5 (line 225), before the lo0 step. lo0 is never un-skipped and the boundary is never enforced.
  `--check` always exits 3, so install step 130/132 and D-11 V1b fail. This fails closed: the attestation refuses
  `interface-skipped`. It still blocks the whole package, and the child is reloaded about 2,880 times a day.
- Fix: do not re-derive pfctl's printing by hand. Record the table as pfctl prints it at install (for example a
  `table-sha256` line in pf-enforce.conf, taken right after install step 123 like rules-sha256) and compare digests.
  Another option is to check membership with `pfctl -a A -t lockstep_private -T test <addr>` for one address in
  each range. Also make the stand-in print mapped addresses the way inet_ntop does.

## Medium

### F2. Restoring the options is never verified, and the restore/exit-4 path repeats every 30 s with no backoff
- pf-enforce:234-241
- After `load_options restore.pf` returns 0, the script logs "options restored from V0" and exits with
  "(restored)", but it never takes another view and compares it with V0. F7 in the fixture does not check this
  either: in that mode the stand-in changes the hostid on every `-O` load, the restore included, and F7 only asserts
  exit 4. A restore that does not actually restore is therefore reported as success.
- If whatever makes V1 differ persists (an option pfctl does not round-trip, or another actor changing options
  between V0 and V1), each 30 s run does: options load (all skip flags briefly cleared), detect, a second options
  load to restore, exit 4. That repeats indefinitely while lo0 stays skipped. The restore also reverts any legitimate
  option change another actor made during the run.
- Fix: after the restore, take V2 and compare optpart(V2) with optpart(V0), and log/status "restore FAILED" when they
  differ. Write a latch file in the state directory on exit 4. While the latch exists, `--apply` does only read-only
  checks until the owner clears it. This turns a destructive loop into one event.

### F3. The state kill is host-wide, does little for this policy, and is repeated on every recovery with no rate limit
- pf-enforce:246-252; d6-sec-v4.md residual R2
- The child's rules are only `block return out quick ... user`, so they create no state. On a skipped lo0 no state
  is created at all. After an lo0 recovery, the capsule's existing loopback connections are already blocked packet by
  packet. The kill matters only for uid flows that rode a `keep state` rule in another anchor.
- The measured network_isolation anchor (S0b compare.txt:38-43) has `pass quick on bridge10x ... keep state` for VM
  subnets in 192.168/16 and fd00::/8. `-k 0.0.0.0/0 -k 192.168.0.0/16` and `-k ::/0 -k fc00::/7` kill every
  VM-to-VM state of the owner's other VMs, plus every LAN state. This happens at boot, after every child loss and
  after every lo0 re-skip. If a re-skipper turns up (R2), it happens up to every 30 s.
- Fix: kill states only after a child recovery, not after an lo0-only recovery, where no stateful path existed.
  Rate-limit kills (for example at most one per 10 minutes, logged when suppressed). State in the documentation
  that the kill does not cover `(self)` addresses outside the table, such as a global IPv6 address.

### F4. check-d11-host V11 always FAILs: the log string it greps is never written
- check-d11-host (new V11 block): `grep -q 'applied: child; states to private ranges killed'`
- pf-enforce:253 writes `say "applied:$recovered; ..."` with `recovered="child"`. The line is
  `applied:child; states ...` with no space, and `applied:child lo0; ...` when both were recovered. The grep never
  matches. If the string is corrected, the grep reads the whole log, so an older line (for example from install
  step 131 or a boot) would make it pass without saying anything about this recovery.
- Fix: record the log's line count (or byte offset) before bootstrap, grep only the new part, and match
  `applied:child` (or change `say` to print `recovered=child`). Also check the status file's timestamp.

### F5. check-d11-host: an interruption between `launchctl bootout` and `bootstrap` leaves no enforcement daemon
- check-d11-host V11/V11b blocks; `cleanup` trap (lines 96-102)
- The trap stops the capsules and the helper but does not bootstrap com.lockstep.pf-enforce again. A Ctrl-C (or a
  `set -u` abort) during the `sleep 20` windows leaves the child flushed or lo0 skipped, with nothing restoring
  either until the next reboot. The attestation still fails closed, but the host stays in that state silently.
  The script also does not check that bootout succeeded before it flushes. If bootout failed, the daemon may restore
  the child within 20 s and V11 reports a false FAIL.
- Fix: set a flag when booting out, and have `cleanup` bootstrap the plist and run `lockstep-pf-enforce --apply`
  when the flag is set. Before the flush, check that `launchctl print system/com.lockstep.pf-enforce` fails.

### F6. check-d11-host V11b loads options from the pre-install snapshot, not the current state
- check-d11-host V11b: `"$options_tool" "$s0" ...` then `pfctl -O -f lo0-reskip.pf`
- s0 (P0) can be from another boot or from before another actor changed an option. The comment says "Run in the
  installation's boot", but nothing enforces it. The load sets s0's hostid and timeouts/limits. The daemon's next
  V0 then contains those values, so it restates them and never reverts. D-11 itself ends up changing pf options
  beyond lo0, which is what Part 2 promises never to do.
- Fix: generate the re-skip file from `$d11run/s-start` (taken in this run), or refuse when s0's Hostid differs
  from `pfctl -v -s info`. Either way, compare the options of s-start and s-end in V16.

## Low

### F7. A missing or empty timeouts/limits read would silently reset them to defaults
- pf-enforce:137-152, 119-120
- `options` restates whatever lines are present. If `-s timeouts` or `-s memory` returned nothing (rd keeps
  stderr, so a pfctl error becomes non-numeric text and fails safely, but empty output does not), the options load
  resets every timeout or limit to its default. V1 would notice and "restore" from a V0 that also has none, which
  leads to F2's loop. The same applies to a failed interface read in V0: other interfaces' skips are dropped and
  cannot be restored. On this Mac only lo0 is skipped, so that part has no effect here.
- Fix: refuse (exit 6) unless V0 has the full measured set of names: the 25 timeouts and 6 limits in S0b
  compare.txt:445-476, including tcp.first, adaptive.start/end, states, table-entries and the rest.

### F8. The view does not capture loginterface, which an options load would also reset
- pf-enforce:105-121, 131
- In pfctl's lineage, `pfctl_load_options` also reloads loginterface when no merge is in effect. A file without
  `set loginterface` clears it. Neither `view` nor `optpart` records it ("Interface Stats for X" in `-s info`), so
  a cleared loginterface would not be detected. None is set on this Mac today (S0b info-v.txt).
- Fix: put the `Interface Stats for` line in the status section and restate it, or refuse when one is set.

### F9. `lo0_skipped` fails open on a read error (enforcer status and --check only)
- pf-enforce:180, 188, 218, 245
- If `pfctl -s Interfaces -i lo0 -v` fails, the grep finds no `lo0 (skip)`, so lo0 counts as filtered. `--apply`
  then writes `enforced` or `applied`, and `--check` exits 0. The attestation does not depend on this, but the
  status file, the install steps and D-11 V1b do.
- Fix: require a positive `^lo0$` or `^lo0 (skip)$` line, and treat anything else as an error (exit 6).

### F10. A partial options load when launchd stops the job mid-run
- pf-enforce:164-167, 90
- A bootout (D-11 V11/V11b, rollback) or shutdown sends SIGTERM to the job's process group, pfctl included. If pfctl
  is killed between DIOCCLRIFFLAG and the `set skip` ioctls, or between the limit and timeout ioctls, the options
  are left partly loaded. V0 exists only in `$work`, which the EXIT trap deletes, so no later run can compare or
  restore.
- Fix: ignore TERM/INT (`trap '' TERM INT`) around `load_options`. Keep the last V0 optpart in the state directory
  until a run finishes, so the next run can compare against it.

### F11. Lock takeover races, and a reused pid blocks enforcement
- pf-enforce:83-88
- The pid is written after `mkdir`. A second run that sees the directory with no pid yet treats the lock as stale,
  `rm -rf`s it and takes it while the first run is still working, so both run. Separately, a stale pid reused by an
  unrelated long-lived process (after a SIGKILL plus a reboot, if /var/run/lockstep survives) makes every run exit
  75 with no status or log line. Enforcement then stops silently; it fails closed only through the attestation.
- Fix: treat an empty pid as busy. Store pid plus process start time (`ps -o lstart= -p PID`) and compare both. On
  exit 75, write status `busy` and log it.

### F12. Unbounded log growth during a persistent failure
- pf-enforce:54; packaged files
- In a loop such as F1 or F2, the script appends 3-5 lines every 30 s to /var/log/lockstep-pf-enforce.log, and no
  rotation is packaged.
- Fix: add a newsyslog.d entry to the package, or log a repeated identical error only once with a counter.

### F13. Weak or vacuous checks in the fixtures and in D-11
- check-host-boundary-effective-u7:99 (P2) only sorts a list inside the fixture. It does not exercise the
  attestation or pf, and the claim that pfctl lists children in evaluation (strcmp) order is untested offline. P1
  covers the residue's position anyway.
- check-pf-enforce F7: see F2. It never checks that the restore worked. The stand-in does not model inet_ntop table
  printing (F1), pfctl read failures (F7, F9), or empty output.
- check-d11-host V1b `child_evals`: `Evaluations` on the child's rules rises for every packet on every interface, so
  "the child's rules were evaluated during V3" always passes. Use the per-rule `Packets:` counter of the
  `<lockstep_private>` or `(self)` block rule instead (it rises only on a match). V1c's lo0 Block counter is the
  meaningful evidence.
- check-d11-host V1b runs `lockstep-pf-enforce --check` while the daemon may hold the lock. It then gets exit 75
  ("busy") and reports a false FAIL. Retry on 75.

### F14. Trust checks look only at the immediate parent directory and ignore ACLs
- pf-enforce:60-67, 70, 79
- `owner_ok` checks the file and its dirname, but not higher ancestors or macOS ACLs (`ls -le`). The defaults
  (/etc/lockstep, /etc/pf.anchors) are safe. A root-owned configuration naming a rules file under a user-owned
  ancestor, or an ACL granting write, would be trusted. The root-owned configuration limits this to owner error.
- Fix: walk every ancestor up to `/` (root-owned, not group/other-writable) and refuse when `ls -led` shows an ACL.

---

## Checked and found sound (no action)
- Apple pfctl syntax: `set skip on { ... }` passes the `-n` parse check, and the B2 file with no skip line matches
  what stage B qualified. The timeout and limit restatement matches e-u6a-1-options.sh on the real S0b format,
  including `adaptive.* N states` and the `grev1.estblished`/`esp.estblished` spellings, because the names are
  printed from the same table the parser uses.
- Child loads (`-a ... -f`) and `-a ... -F rules|Tables` are anchor-scoped. `-n` loads change nothing. No `-E`, `-d`,
  main load or main flush exists in the code (the F14 static check holds).
- bash 3.2: nothing incompatible found (no associative arrays, mapfile, `${x,,}` or `|&`; process substitution and
  `local` are fine).
- Attestation: the record/snapshot anchor mismatch, the missing apple-children section, a child that is not first,
  an interface-conditioned or missing `com.apple/*` call, an earlier pass quick, a child nat pass (inspected via
  `nat-contents com.apple/*`), lo0 skipped or unlisted, and any other skipped interface all refuse. The optional
  `anchor-name` only allows legacy main-placement snapshots, and the child placement still requires apple-children,
  which only an `--anchor` helper writes. pf evaluates `anchor "x/*"` children in RB/strcmp path order, the same
  order as the DIOCGETRULESETS listing, so "first in the listing" is the right condition.
- host-boundary: the record now accepts exactly the two placements.
