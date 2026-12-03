# E-U6A-1 — stage B runbook and record

Authority: `.local/plans/phase-06_update6b.md` (§2–§5). The owner runs every privileged command in their own terminal;
Claude reads, diffs and runs the unprivileged checks. Evidence: `.local/evals/phase-06-u6a-e1/` (S1, S1-opts, SB*),
copied to `docs/gates/P6-U6A/evidence/e-u6a-1/` when done. Not authorized here: the production Lockstep firewall, D-11,
any VM start/stop/reconfiguration, any command not listed below.

## Procedure

Paths are relative to `/Users/tab/personal/lockstep`; `E=.local/evals/phase-06-u6a-e1`, `SNAP=docs/gates/P6-U6A/files/e-u6a-1-snapshot.sh`.

| Step | Who | Command | Pass condition |
|---|---|---|---|
| S1 | owner | `sudo SNAP E/S1` | limits from `-s memory` (6 lines); `lo0 (skip)` in the skip section; InternetSharing `shared_v4/v6`, the isolation tables and the empty `com.apple/100.lockstep-probe` recorded (§2 of the disposition) |
| L0 | owner | `sudo pfctl -s Interfaces -i lo0 -vv` | baseline lo0 flag and counters |
| W0 | Claude | `curl` `127.0.0.1:8080` and `:8082` (the owner's nginx containers, over lo0); `docker exec personal-site-preview-1 wget --spider https://www.apple.com` | all succeed (workload baseline) |
| B0 | Claude | `docs/gates/P6-U6A/files/e-u6a-1-options.sh E/S1 E/S1-opts` (unprivileged) | both files written; every S1 value restated |
| B0p | owner | `sudo pfctl -n -O -f E/S1-opts/lo0-reskip.pf`, then `… lo0-unskip.pf` | both parse (no load: `-n`) |
| — | owner | **fresh confirmation before any active change** (disposition §4), after inspecting both files | |
| B1 | owner | `sudo pfctl -O -f E/S1-opts/lo0-reskip.pf`, then `sudo SNAP E/SB1` | **diff S1 → SB1 empty**; W0 checks still pass. Otherwise stop; no B2 |
| B2 | owner | `sudo pfctl -O -f E/S1-opts/lo0-unskip.pf`, then `sudo SNAP E/SB2a` | the only diff S1 → SB2a is the removal of `lo0 (skip)` |
| B2w | owner + Claude | owner: `sudo pfctl -s Interfaces -i lo0 -vv` about every 30 s; Claude: the W0 checks; at most 10 min from B2 | lo0 stays un-skipped (or a re-skip is recorded with its time); lo0 counters rise (pf now sees loopback); workload unaffected |
| R | owner | `sudo pfctl -O -f E/S1-opts/lo0-reskip.pf`, then `sudo SNAP E/SB-restored` | **diff S1 → SB-restored empty** |

**B2, B2w and R run as one attended script** (owner's request; same privileged operations, nothing added):
`sudo docs/gates/P6-U6A/files/e-u6a-1-b2.sh E 10`. The script:

- runs a pre-flight that changes nothing: lo0 skipped, the live state equal to S1 (SB2pre), pfd the sole holder, the
  workload answering, and the counter baseline taken;
- requires the owner to type `UNSKIP`, then un-skips lo0 and checks SB2a;
- every 30 s, checks the lo0 flag and counters, the holders, all anchors, the isolation tables and the workload;
- restores with the B1-qualified file at the deadline, on any stop condition, on Ctrl-C or on any exit, then checks
  SB-restored against S1;
- logs to `E/b2.log`.

Offline-tested against a fake pfctl (`scratchpad b2t/run.sh`): clean window, blocked-packet stop, refused
confirmation, drift refusal and Ctrl-C all restore or refuse as specified. The test found one bug before the real run
(the counter baseline was taken after the change) and it was fixed. Deviation from §E element 8 ("no script loop"),
recorded: the loop runs in the foreground of the owner's terminal, under the owner's sudo, with the owner watching.

**Independent restoration path** (disposition §4): the restore is one local command typed in the owner's Terminal. It
uses neither loopback networking nor this Claude session, and sudo authenticates locally. The command stays printed in
the owner's terminal for the whole of B2. If the Terminal itself became unusable, a reboot rebuilds pf from its boot
configuration, which had `lo0` skipped at every observed boot (I0, U6A).

**Stop and restore at once** (disposition §5) on: any change to InternetSharing's anchors or tables after S1; any change
to the enablement holders (pfd only); loss of networking in the owner's VMs or containers; a failed W0 check (loopback);
a diff wider than the documented one; a failed restore; a password or other prompt not expected; any operation not in
this table. No waiver; a new deviation needs a fresh disposition before any retry.

Preconditions confirmed by the owner before B1: at the local terminal; no VM to be started or stopped; no active Lockstep
engineering transaction (Lockstep's service container makes no host-network call that this changes; nothing of
Claude's is running).

## Record (2026-11-24, CST; UTC in the snapshots)

**Planner disposition 6C: this first B2 is PARTIALLY QUALIFIED (not a fully observed success). One observed repeat is
authorized; see "Repeat (6C)" below.**

**Outcome: B2 ran for about 9 minutes and was restored exactly (SB-restored == S1, same digest). But B2 was NOT
observed during its window: the 30-second lo0 checks did not happen. The re-skip question is therefore unanswered.
Returned for a fresh disposition (plan §5: a new deviation needs one before any retry). B2 was not retried.**

### What happened (deviation, item 7)

At 00:24 the owner ran the manual B2 commands as first given (un-skip, SB2a). The owner then asked about the manual
30-second reads, and Claude replaced them with the watch script `e-u6a-1-b2.sh`. Claude did not first ask whether B2
had already started; that was Claude's error. For the next 9 minutes, while the script was written and tested offline,
lo0 was un-skipped and nobody was watching it. The script's first real run refused at 00:33 because SB2a already
existed. Claude read SB2a, saw lo0 un-skipped, and had the owner restore at once (about 00:33:50), inside the
10-minute limit. The watch script never ran for real; it remains offline-tested only.

### The 10 return items

1. **S1 baseline.** `S1/compare.txt` sha256 `8eeb31c7cbcf448e04356e0ac4352a136731c862c288c9ce644bbe8ef9e8778d`, taken
   00:19 and identical to SA-restored:
   - limits from `-s memory` (6 values);
   - `lo0 (skip)` recorded;
   - InternetSharing's `shared_v4/v6` and both isolation tables;
   - the empty `com.apple/100.lockstep-probe`.

   L0 (lo0 `-vv`): skipped, all packet counters 0.
2. **B0.** `S1-opts/lo0-reskip.pf` restates every S1 value: 25 timeouts, 6 limits, `set hostid 0x816b9305`,
   `set debug urgent` and `set skip on lo0`. `lo0-unskip.pf` is the same without the skip line. Both parsed with
   `pfctl -n -O -f`, showing only Apple's generic `-f` warning. SB0 (after the parse checks) == S1: nothing was loaded.
3. **B1.** `pfctl -O -f lo0-reskip.pf` → SB1 == S1. Only live counters moved in `info -v`: the state table was not
   flushed (90 → 94 entries, inserts continuing). The loopback workload (127.0.0.1:8080, :8082) returned 200 and the
   container reached the internet. **The restore file was shown to be a no-op before B2.**
4. **B2 loopback filtering.**
   - **Shown:**
     - SB2a (06:24:51Z) differs from S1 **only** by the removal of `lo0 (skip)`. Apple's `-O` does reconcile skips,
       which rules out the B− "leaves lo0 skipped" case.
     - pf processed loopback traffic: L0 → L1 lo0 counters, 0 → 3 660 in / 3 630 out IPv4 and 30 in IPv6 packets
       passed. **0 blocked** (no blocking rule, as designed).
   - **Not shown:** whether lo0 stayed un-skipped for the whole window. There are no observations between 06:24:51Z
     and the restore. Counters accumulate, and a re-skip would only stop them, so L1 cannot date one.
5. **Connectivity.** During the window, Claude's offline test runs fetched 127.0.0.1:8080 and :8082 about once a second
   between 06:27:56Z and 06:30:49Z (about 270 fetches), all 200. That is incidental loopback-workload evidence under the
   un-skipped lo0, if it was still un-skipped then (see 4). After the restore: both 200, and the container reached
   the internet. The owner's VMs' networking was not checked during the window; it was after.
6. **InternetSharing / pfd.** No change in SB0, SB1, SB2a or SB-restored. Holders: pfd alone throughout.
7. **Restoration.** `sudo /sbin/pfctl -O -f …/S1-opts/lo0-reskip.pf` printed Apple's `-f` warning and the ALTQ lines.
   L1 shows `lo0 (skip)`. **SB-restored == S1** (diff empty; sha256 identical). The B1-qualified restore works.
8. **Final effective state.** Equal to S1: Apple's main ruleset and children, InternetSharing's anchors (including
   the D1 residue), both isolation tables, the empty probe anchor (D2), `lo0 (skip)`, every option unchanged.
   `/etc/pf.conf` was never written. No Lockstep rule is loaded.
9. **A′ viability.** Viable, with one fact still missing.
   - **Shown:** a `com.apple/*` child is placed, reached and left alone (stage A). lo0 can be un-skipped by a
     full-restating options load that changes nothing else, and restored exactly. pf then sees loopback traffic.
     Loopback services kept working.
   - **Missing:** persistence. Does anything (pfd, InternetSharing, the unknown owner of the skip) re-skip lo0 within
     minutes? This needs one *observed* B2 window. Across a reboot, D-11 V10 answers it by design.
10. **Revised installation and rollback requirements.** See `d6-sec-v3.md` §E2: full-restating generated options files,
    a B1-style no-op proof of the restore file before installation relies on it, D1 lifecycle handling, D2 residue.
    D-11: V16 amended, V17 added, V11b still open.

## Repeat (6C), 2026-11-24 00:39–00:58 CST

**Planner disposition (Update 7 §1): `STOP_CONDITION_OCCURRED — FEASIBILITY_EVIDENCE_ACCEPTED`** (not an unconditional
PASS). The evidence is sufficient to develop D6-SEC v4 around A′; no further B2 repeat is required.

Authority: `.local/plans/phase-06_update6c.md`. Evidence: `.local/evals/phase-06-u6a-e1b/` (its `S1` is **S1b**), copied
to `docs/gates/P6-U6A/evidence/e-u6a-1-repeat/` together with `b2.log` and `dns-diagnosis.txt`.

**Outcome: the observed window ran 579 s with lo0 un-skipped at every check. At the final check before the deadline
(t+579 s of 600) the representative-VM check failed on DNS, a stop condition. The script restored at once and
exactly (SB-restored == S1b). The failure is shown to be external (below), but per 6C §5 and §7 this run is recorded as
"stop condition occurred", not as observed stability. No further repeat was run.**

1. **Script verification (6C §2).** Script changed for 6C (a representative VM check every tick and after the restore),
   offline suite passed: clean, block, vmfail, Ctrl-C, refuse, drift. Committed. sha256: `e-u6a-1-b2.sh`
   `ee041a3b…a9789`, `e-u6a-1-snapshot.sh` `a41c54a4…ab3e`; the owner verified both before running with sudo. No
   manual B2 command was run.
2. **S1b (6C §3).** Identical to S1 (sha256 `8eeb31c7…8778d`): `lo0 (skip)`, pfd the sole holder, InternetSharing's
   anchors and tables recorded. Workload and container network ok. Restore/unskip files regenerated from S1b; they
   differ from the B1-qualified files only in the comment header.
3. **B1 repeat (6C §4).** Parse ok; `pfctl -O -f lo0-reskip.pf` → SB1 == S1b (only live counters moved). The owner had
   the independent restore command ready in a second terminal.
4. **Observed window (6C §5)** (`b2.log`).
   - **Before the change:** pre-flight SB2pre == S1b; the lo0 counter baseline was pass 7 320 (from the first B2),
     block 0. The owner typed UNSKIP; un-skip at 00:47:52, and SB2a differs from S1b **only** by `lo0 (skip)`.
   - **Checks t+30 s to t+579 s (19, every ~30 s):** lo0 **un-skipped at every one**. pf passed 1 402 loopback packets
     and blocked 0. Holders, the anchor set and InternetSharing's isolation tables were unchanged. The loopback
     workload returned 200 and the container network check passed through t+548 s.
5. **Stop at t+579 s (00:57:31).** `wget: bad address 'www.apple.com'` from the container, then an automatic restore:
   lo0 skipped again, SB-restored == S1b. The post-restore check failed the same way.
6. **Diagnosis** (`dns-diagnosis.txt`). The failure is the AT&T gateway's DNS (192.168.1.254, on **en0**) returning an
   AT&T-specific Akamai chain (`user-att-…akamaiedge.net`) without a usable address for this one name:
   - it persisted with lo0 skipped;
   - the Mac itself (not only the container) failed to resolve it;
   - google.com worked from the Mac and the container;
   - 1.1.1.1 resolved www.apple.com normally;
   - the loopback workload stayed at 200.

   lo0 carried no blocked packet at any time.
7. **Final state (6C §6).** Equal to S1b: `lo0 (skip)`; no anchor or table change; loopback services ok; the VM network
   ok except DNS for www.apple.com (external); no Lockstep firewall installed.

**Interpretation (6C §7).** Formally a stop condition occurred. On the evidence: lo0 stayed un-skipped and filtered,
with nothing blocked, for 579 s of a 10-minute window with every other check passing, and the stop was caused
upstream of pf. **Claude's recommendation:** treat short-term persistence as observed for 579 s and proceed to
D6-SEC v4, stating that the run ended on an external DNS failure. Future VM checks should use two independent targets
(a name and an IP address) so that one upstream DNS fault cannot stand in for a network failure. That decision is the
planner's; it is not taken here.

### Requested disposition (first run; answered by 6C)

Authorize **one observed repeat of B2**, using the offline-tested `e-u6a-1-b2.sh` (about 12 min), with S1 retaken as
**S1b** under the same rules, as the only way to close item 9's persistence question before D6-SEC v4. Alternatively,
accept the persistence question as D-11 V11b's to answer, relying on the attestation's fail-closed `interface-skipped`
refusal.
