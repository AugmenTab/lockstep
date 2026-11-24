# D6-SEC — version 3: decisions applied in Update 6A, the revised package, and the experiment that must come first

> **Superseded by D6-SEC v4 (Update 7): `docs/gates/P6-U7/d6-sec-v4.md`.** It contains Part 2, the attestation
> extension (§D here, now built) and the reboot and policy-loss recovery. v3 is kept as the record of 6A, 6B and 6C.

- Status: **NOT INSTALLATION-READY.** The account, shared-tree, runtime-release and sudoers parts are qualified
  model-free and ready; the network-enforcement part is **not**, because on this Mac `lo0` is skipped by pf and the only
  non-reload insertion point (a `com.apple/*` child) is undemonstrated (`pf-investigation.md`). Installing the ready
  parts alone would change the host and enable nothing (unattended capsule execution stays refused: `interface-skipped`,
  `anchor-unreachable`), so it is **not recommended** before E-U6A-1.
- **Nothing here was installed, created, loaded or run with privilege on this Mac.**
- Supersedes `P6-U5/d6-sec-decisions.md` where it differs. D6-SEC-2 (b), -3, -4, -5, -6 keep their questions and
  recommendations; D6-SEC-1 is replaced by the decision in §H.

## A. U6-D1 — boundary state relocation (applied)

| | |
|---|---|
| Decision (owner, U6) | state, private home and exchange under `/Users/Shared/lockstep`; no ACL or traversal grant on `/Users/tab` |
| Layout | `/Users/Shared` (Apple: root:wheel **1777**, sticky) → `lockstep/` root:wheel 0755 → `cvm-boundary/` `_lockstep_capsule:_lockstep_capsule` 0750 · `cvm-boundary-home/` same, 0700 · `cvm-exchange/` `tab:_lockstep_capsule` 0750 (per-project subdirectory `cvm-exchange/PROJECT/`, made by the helper, owner's, 0750) |
| Installer | `scripts/capsule/install-boundary-dirs --user _lockstep_capsule --owner tab` (root): checks every ancestor (root-owned; not group/other-writable unless sticky), creates each level `0700` first and only then gives it its owner and mode, **refuses** an existing file, link or level with other owners/modes (never adjusts), idempotent on an exact tree; `--check` verifies as an ordinary user |
| Runtime (installed mode) | **before creating anything**: the state path is plain (no space, `.`/`..`, empty component — sudo's `*` joins arguments with spaces) and every directory above it root-owned, not a link, not group/other-writable unless sticky (`runtime-state-path-untrusted`); the boundary user's `HOME` its own and 0700 (`boundary-home-unusable`); push/pull/exec take a run only at `EXCHANGE/PROJECT/RUN` where PROJECT and EXCHANGE are real directories the boundary user neither owns nor can write and the path has no link or `.`/`..` (`run-dir-invalid`, `run-dir-of-another-project`); `export` likewise (`run-dir-outside-exchange`) |
| Helper / attestation | the same ancestor rule for the state and the exchange (`bl_ancestors_ok`); the exchange's per-project level verified owner/group/0750 before any run directory is made in it |
| Qualified | `check-capsule-boundary` **133/133** (real uids, setuid sudo stand-in, real installer/runtime/helper; container-local `/Users/Shared` sticky): P1–P16, D8, plus the U5 set at the new paths |
| Installer limits | refuses a boundary user whose primary group is shared (0, 20, the owner's); a failure after a level's `mkdir` leaves a root-owned 0700 level that a rerun refuses — recovery: `sudo rmdir` that one empty level, then rerun |
| Owner home | the boundary user needs **no** access to `/Users/tab` (P7: `ls` of the owner's home refused; everything works) |

## B. U6-D3 — command-scoped sudo environment (applied)

`docs/gates/P6-U6A/files/lockstep-capsule.sudoers`:
```
Defaults!/usr/local/libexec/lockstep/scripts/capsule-runtime env_reset, !env_keep, !setenv, secure_path="/usr/bin:/bin:/usr/sbin:/sbin"
tab ALL=(_lockstep_capsule) NOPASSWD: /usr/local/libexec/lockstep/scripts/capsule-runtime --state /Users/Shared/lockstep/cvm-boundary *
```
Global `/etc/sudoers` is not changed. Qualified with **real sudo 1.9.13p3 and visudo** (Debian, disposable container,
the Mac's global Defaults reproduced verbatim from I0) by `scripts/lib/check-sudoers-env`: **25/25** —
S1 visudo accepts it, refuses a malformed line, whole policy parses; S2 the helper's exact call runs as the boundary uid
without a password with `HOME`, `USER`, `LOGNAME`, `MAIL` the target's, `PATH` the fixed path, and **no**
`SSH_AUTH_SOCK`, `DISPLAY`, `EDITOR`, `XAUTHORITY`, `BASH_ENV` (measured: `LC_ALL` is carried by sudo itself; the runtime
sets `LC_ALL=C` first); S3 refused by sudo: `VAR=value`, `-E`, the repository copy, another state, no state, another
command, target root, another target, another invoker, a shell (`-i`); S4 control: **without** the `Defaults!` line the
macOS defaults pass `SSH_AUTH_SOCK` and the caller's `PATH` (what the line prevents). On the Mac (unprivileged):
`/usr/sbin/visudo -cf` → `parsed OK` with macOS sudo **1.9.17p2**. The macOS run of the rule itself is D-11 V0c/V0d.

## C. The revised installation (v3) — two parts

**Part 1 — ready (qualified model-free).** Same as v2 §C steps 0–2 and 8–10, with the changes below. **Part 2 —
network enforcement — BLOCKED** until E-U6A-1 returns its outcome A′-OK (§E decision rule); its shape is given so the
owner sees what would follow.

```sh
# Part 1 (changes from v2 only)
# 1. NFSHomeDirectory is the shared tree's home:
sudo dscl . -create /Users/_lockstep_capsule NFSHomeDirectory /Users/Shared/lockstep/cvm-boundary-home
# 7. replaces v2's three install -d lines:
sudo scripts/capsule/install-boundary-dirs --user _lockstep_capsule --owner tab
scripts/capsule/install-boundary-dirs --user _lockstep_capsule --owner tab --check
# 9. the v3 sudoers file:
sudo install -o root -g wheel -m 0440 docs/gates/P6-U6A/files/lockstep-capsule.sudoers /etc/sudoers.d/lockstep-capsule
sudo visudo -cf /etc/sudoers.d/lockstep-capsule
# 10. sudo -n -H -u _lockstep_capsule -- /usr/local/libexec/lockstep/scripts/capsule-runtime --state /Users/Shared/lockstep/cvm-boundary inspect none-yet d11-qual
#     expect: capsule-runtime 1 inspect refused reason=capsule-unknown
# Removed from v2: step 0's `cp /etc/pf.conf …` is kept only as a record; steps 3–6 are replaced by Part 2.

# Part 2 (shape only; NOT to be run until E-U6A-1 says A′-OK and the attestation extension (§D) is built and qualified)
#  - NO edit of /etc/pf.conf, NO `pfctl -f` of a main ruleset, NO `pfctl -E` (v2's com.lockstep.pf LaunchDaemon ran
#    `pfctl -E -f /etc/pf.conf` at every boot: a main reload that would drop InternetSharing's references and a second
#    enable token — WITHDRAWN).
#  - the anchor's four rules (unchanged text) loaded as the child:  pfctl -a com.apple/100.lockstep -f /etc/pf.anchors/com.lockstep.capsule
#  - lo0 un-skipped by the options-only file E-U6A-1 qualified (pfctl -O -f …), if stage B showed it isolated
#  - a root LaunchDaemon that re-applies exactly those two, after boot, idempotently, never anything else
#  - the snapshot helper (D6-SEC-5) extended to flatten com.apple's children in order
```

## D. Attestation extension for the child placement — designed, not built

Recognised placement: the main ruleset calls `anchor "com.apple/*" all` (unconditioned, not quick-bypassed by anything
before it); `com.apple`'s children, in alphabetical order, have `100.lockstep` **first** and no child before it; the child's
rules are the recorded digest and uid; every check of R-U3-2 still applies to anything evaluated before it (main rules,
translation `pass` anywhere, earlier children); `lo0` and all interfaces not skipped. Not built in 6A on purpose: a
check that accepts a placement before this Mac has shown that pf reaches it would weaken R-U3-2. Today the child
placement is refused (`anchor-unreachable`, fixture M4).

## E. E-U6A-1 — attended characterization (the 10 required elements). **Do not run under Update 6A.**

> **Superseded in part (Update 6B).** Stage A ran on 2026-11-24 (`e-u6a-1-stage-a.md`; A+ with D1/D2). Stage B's
> baseline is **S1**, not S0, and the generator now writes to a separate directory
> (`e-u6a-1-options.sh S1-DIR OUT-DIR`). The stage B procedure and stop rules are in `e-u6a-1-stage-b.md`.

| # | Element | Content |
|---|---|---|
| 1 | Exact privileged operations | **Stage A:** `sudo pfctl -a com.apple/100.lockstep-probe -f docs/gates/P6-U6A/files/lockstep-probe.pf` (one never-matching rule). **Stage B:** B0 `docs/gates/P6-U6A/files/e-u6a-1-options.sh S0` (unprivileged) writes `S0/lo0-reskip.pf` and `S0/lo0-unskip.pf` restating **every** S0 timeout, limit, the hostid and debug level (an options load resets what a file omits); each parse-checked with `sudo pfctl -n -O -f`; then `sudo pfctl -O -f S0/lo0-reskip.pf` (B1, must change nothing) and `sudo pfctl -O -f S0/lo0-unskip.pf` (B2, no skip). Reads: `sudo docs/gates/P6-U6A/files/e-u6a-1-snapshot.sh DIR` (pfctl `-s` / `-T show` only). Nothing else. |
| 2 | Prerequisites | the I0 state still holds: pf Enabled, one reference (`pfd`), main ruleset = §1 of `pf-investigation.md`, only `lo0` skipped, no `com.apple/1*` child; no Lockstep install; the owner's VMs running as normal; a terminal with an admin session; `.local/evals/phase-06-u6a-e1/` empty |
| 3 | What could be affected | Stage A: nothing by design (rule cannot match); the risk is an unknown reaction of `pfd`/InternetSharing to a foreign child. Stage B: **all loopback traffic on the Mac** passes through pf while lo0 is un-skipped (Apple's scrub `fragment reassemble` and empty anchors; no blocking rule) — local services, Docker Desktop's port forwards, the owner's VMs' host-forwarded ports; the other VMs' bridge rules are not involved |
| 4 | Independent backups of the effective state | `S0` = snapshot before anything (compare.txt: status, enable holders, hostid/checksum, main translation and filter rules, **every anchor recursively** with its rules, NAT and **table contents**, dummynet, OS fingerprints, skips, timeouts, limits — counters and ages excluded); copy `/etc/pf.conf` and `/etc/pf.anchors/com.apple` (unchanged by the experiment; kept as reference); the pf.conf file is never written |
| 5 | Restoration (and its demonstration) | Stage A: `sudo pfctl -a com.apple/100.lockstep-probe -F rules` → snapshot `SA'`; **`diff S0/compare.txt SA'/compare.txt` must be empty** (the probe child listing gone). Stage B: `sudo pfctl -O -f S0/lo0-reskip.pf` → `SB'`; diff with S0 empty. B1 is itself the demonstration that the restore file changes nothing before B2 relies on it. No restart of InternetSharing or `pfd` is part of any restore. |
| 6 | Bounded observation | Stage A: 15 min, snapshot every 5 min (A2–A4); A5: start **and destroy** one throwaway Lima VM of the owner (`limactl start --network=vzNAT`, a new InternetSharing network; the existing VMs untouched), snapshot after each; A6: 5 more min. Stage B: B2 held **at most 10 min**, lo0 checked every 30 s (`pfctl -s Interfaces -i lo0`), with an ordinary local workload (a web page on localhost, `ssh` into an owner VM) |
| 7 | Stop conditions (restore at once) | B0 cannot restate a value, or a generated file fails `pfctl -n -O -f` (stage B not started); B1 changes anything (stage B ends; B1 restored by its own content is then unproven → record and return); any difference in compare.txt other than the probe child (A) or lo0's flag (B); a second `pfctl -s References` holder or a missing one; any loss of networking in the owner's VMs; any local-service failure in B; a password prompt in a step marked read-only; the owner's call at any time |
| 8 | Owner presence | the owner runs every command and stays for the whole session (~45 min); nothing runs from a LaunchDaemon or a script loop |
| 9 | Expected observations | **A+:** the child is listed under `com.apple`; its rule's *Evaluations* counter rises with ordinary outbound traffic (it is reached), *Packets* stays 0 (it never matches); compare.txt otherwise identical through A2–A6, including after the VM network was added and removed; after `-F` the diff with S0 is empty. **A−:** the load is refused, the child disappears by itself, its counter never rises, or anything else in compare.txt changes. **B+:** after B1 compare.txt is identical; after B2 `lo0` is not `(skip)`, nothing else changed, local workload unaffected, lo0 stays un-skipped for the 10 min (or **is re-skipped by something** — recorded with the time, the actor is then known); after the restore the diff is empty. **B−:** B2 leaves lo0 skipped (Apple's `-O` does not reconcile skips) or changes other options/rules. |
| 10 | Decision rule | **A+ and B+ (stays un-skipped)** → A′-OK: build §D, the Part 2 LaunchDaemon, the D-11 additions (§G), return a D6-SEC v4 installation for decision. **A+ and B+ but re-skipped** → A′ only with a fail-closed re-check (the attestation already refuses `interface-skipped`): returned to the owner with the measured re-skip frequency, since unattended work would stop whenever the actor re-skips. **A+ and B−** → no supported way to filter host-self traffic in pf here: architecture amendment for C2 (user-mode network egress policy; new software authorization). **A−** → no non-reload insertion point: A′ and B both fall; C2 amendment. Any stop condition → restore, record, return; no retry in the same session. |

## E2. Update 6B amendments (inputs to D6-SEC v4)

- **D1, InternetSharing lifecycle.** InternetSharing can keep `shared_v4/v6` anchors, their en0 rules and isolation-table
  entries after the VM network that caused them is gone. Its tables are never pruned: S0 held 22 subnets for 3 live
  bridges. Qualification separates this from Lockstep-caused change by comparing each Lockstep step with a snapshot
  taken just before it, while no VM network changes. Inside that window any unexplained change is still a refusal.
  Across InternetSharing's own events, growth is accepted and removal or weakening is not (D-11 V16, amended).
- **D2, flush residue.** `pfctl -a ANCHOR -F rules` leaves an empty anchor listed. Part 2's rollback (§F) is therefore
  "empty the child", documented as restoration residue, not removal. Any removal procedure needs its own
  qualification (D-11 V17).
- **Options loads (stage B).** On this Mac, `pfctl -O -f FILE` applies only options. A file restating every measured
  option (generated from a snapshot) changed nothing (B1). The same file without `set skip on lo0` changed exactly the
  skip flag (B2). Part 2 must use the same generated, full-restating form. Its restore file is generated from the
  pre-install snapshot and proven by a B1-style no-op load before installation relies on it.
- **Statefulness.** Uid block rules in the child see the first packet of a connection. While InternetSharing's residue
  `pass … keep state` rules exist, later packets on en0 match states and skip the ruleset. Blocking is unaffected.

## F. Rollback (installation, once Part 2 exists)

Part 1: as v2 §D for the account, sudoers, release; the shared tree: `sudo rm -rf /Users/Shared/lockstep` only after
every boundary capsule is destroyed. Part 2: `pfctl -a com.apple/100.lockstep -F rules`, re-skip with the file E-U6A-1
qualified, boot out the LaunchDaemon — each step's effect demonstrated by E-U6A-1's restores, verified by a snapshot
diff against the pre-install snapshot. Migration (review L7): the pre-6A owner-home paths
(`.local/cvm-boundary*`, `.local/cvm-exchange`) were never created on this Mac (nothing was installed), so nothing
migrates; run directories in the old flat exchange layout are not cleaned by the 6A helper. **`/etc/pf.conf` is never written, so the v2 rollback line `pfctl -f /etc/pf.conf`
is removed** (it was itself a main reload).

## G. Expected effects on other VMs (item 17)

Part 1: none (accounts, directories, a release, a sudoers line). E-U6A-1 stage A: none expected; A5 adds and removes
one throwaway VM network of the owner's own choosing. Stage B / Part 2: no rule affects any uid but the boundary uid;
lo0 traffic is filtered (scrub + empty anchors) — the owner's VMs' host-forwarded ports use lo0 and are observed in B.
InternetSharing's references and `network_isolation` are never reloaded or replaced.

## H. Remaining privileged operations (item 16) and the owner decision (item 20)

Privileged operations still required, in order: (1) **E-U6A-1** stage A load/flush and stage B two options loads, plus
pfctl reads — attended; (2) after A′-OK: Part 1 (account, group, `install-boundary-dirs`, `install-runtime`, sudoers);
(3) Part 2 (child load, lo0 options, LaunchDaemon, snapshot helper); (4) D-11 attended.

**Owner decision requested: authorize E-U6A-1 (§E) as one attended session, no installation.** Nothing else is asked.
