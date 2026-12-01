# Phase 06: second D-11 execution against v4.2 (`q-20261201t062936z-e1531c`)

Revision `07a3379` (Update 9C code `ebea50c`). Package `8ad26e5` (release `u8b-8ad26e5`): recognised, not
reinstalled, unchanged. Boot sessions `4E42D85C…` → `CCEA6A0E…` (one deliberate reboot by the owner).

**Final result: FAIL** (`post-reboot: FAIL:V10`). The final matrix is
`.local/evals/phase-06-u8c/q-20261201t062936z-e1531c/final-matrix.tsv`; the evidence is sealed and exported.
- Phase 06 and D-11 are **not accepted**. Caesura not started. No pfctl change, reinstall or rollback was made by
  the Implementer.
- The aggregate verdict is reported as the harness gave it.

## 1. Before the reboot: every executed check passed

`check-d11-host: VERDICT INCOMPLETE (pass 101, fail 0, blocked 0, not-run 0, inconclusive 0, measured 8,
accepted-residual 2, manual 4)`. INCOMPLETE was expected here: V10 runs after the reboot, the owner answered `y` for
V16 and V0d, and V17 is rollback-only. Run 1 (`q-20261201t020842z-cc2d86`) was FAIL 88/2/1/4.

| Run-1 failure | Run 2 |
|---|---|
| F-U9B-1, stage 7 (V11, V12, V12c) | PASS. The pre-fault gate found lo0 skipped (§3) and waited for a verified boundary. The fault was verified (anchor=empty, lo0=filtered). It was detected as `anchor-absent` after 11 s, corroborated by pf and root's snapshot. V12, V12b and V12c refused with `anchor-absent`. The attestation passed again 5 s after the daemon returned. V11e: the connection opened during the loss carried nothing afterwards. V11b: the re-skip was detected and restored |
| F-U9B-2, V3c | PASS: the control capsule provisioned on the short state, and its nonce arrived |
| F-U9B-3, V6b | PASS by topology: missing-route for the host's global IPv6 and for `fd00::1`; failed neighbour discovery for `fe80::1`; 0 other on-link IPv6 nodes |
| F-U9B-3, V19 | PASS, corroborated: 5 counted packets left eth0 per probe; the listener received nothing; the target sshd counted the owner's control line and nothing during the probe |
| F-U9B-4, V20 | PASS: the complete unattended preflight passes |

Stage-7 timing, for this one deliberate suspension: the daemon was out for 23 s. Detection came 11 s after the
fault, verified restoration 28 s after it, and restoration 5 s after the daemon returned.

## 2. After the reboot: V10 FAIL. pf was disabled at boot, and the design assumed otherwise

```
PASS V10 pf-enforce's boot marker is this boot's session
PASS V10 the daemon reset its boot-scoped state on this boot
FAIL V10 lockstep-pf-enforce --check after boot: pf disabled
FAIL V10 the attestation after boot: FAIL host-boundary-effective: policy-unreadable: ... DIOCGETRULES: Invalid argument
FAIL V10 the main filter ruleset differs from P0 after boot
PASS V10 lo0 is filtered after boot
PASS V10 the installed runtime release / sudoers file are the package's after boot
FAIL V10 capsule operability after boot (smoke BLOCKED at S1: the policy does not attest)
FAIL V10 guest networking after boot (not run: S1 blocked)
FAIL V10 after kickstart: (same policy-unreadable)
```

**Facts** (`post-reboot/work/s-boot/`, `post-reboot/v10-enforce-log.txt`, the process table):
- `pfctl -s info` reports `Status: Disabled`, with an empty state table and zero counters.
- Anchors: only `com.apple`, `com.apple/200.AirDrop` and `com.apple/250.ApplicationFirewall`. There is no
  `com.apple.internet-sharing` tree and no `com.apple/100.lockstep`. The main ruleset is Apple's bare `/etc/pf.conf`.
- P0 (`.local/evals/d6-sec-v4/P0/compare.txt`), the baseline the design was qualified against, had
  `Status: Enabled`, pfd as the only enable holder, and InternetSharing's anchors in the main ruleset.
- After the boot, no `InternetSharing`, `pfd`, Docker, OrbStack, Lima or vmnet process runs.
- The daemon ran at boot and reset its boot-scoped state (16:44:21Z). By design (`pf-enforce` rule 1;
  `d6-sec-v4.md` §B.56, §D "pf disabled"), it does nothing while pf is disabled and never runs `pfctl -E`, so it
  loaded neither the child nor the lo0 un-skip.

**Conclusion.**
- On this Mac, pf is not enabled by macOS at boot. It is enabled only through pfd, when InternetSharing starts. That
  happens when a VM or container network (Docker, OrbStack or vmnet) comes up.
- `d6-sec-v4.md` §D's reboot row ("pf is rebuilt from Apple's configuration: no child, lo0 skipped … the daemon
  loads the child, un-skips lo0") assumed an enabled pf at every boot. Every earlier observed boot evidently had
  InternetSharing up. That assumption is false.
- **This is a design defect, not a harness defect.** The post-reboot state never reached the state that V10
  qualifies.
- The same evidence settles Update 6A's open question, "pf skips lo0 (source unknown; not pf.conf)". The skip comes
  with pfd's load for InternetSharing: no pfd, no InternetSharing anchors and no lo0 skip at this boot. §3 shows the
  same mechanism mid-run.

**The fail-closed property held.**
- With pf disabled, the attestation refused. The smoke test's S1 refused to start a capsule, so no Lockstep work
  could run unconfined.
- The refusal reason is `policy-unreadable` rather than the specified `pf-disabled`. `host-boundary-effective`
  checks readability (line 154) before enablement (line 165), and reading the missing child fails with
  `DIOCGETRULES: Invalid argument`. The outcome is fail-closed, but the diagnosis is wrong. That file belongs to the
  frozen package and was not touched.
- **Owner-relevant consequence.** Until a VM or container network starts InternetSharing, Lockstep cannot run
  capsules after a reboot. Once one does, pfd enables pf with lo0 skipped, and the daemon is expected to load the
  child and un-skip lo0 within its 30 s interval. That recovery path was not exercised after this boot, and the
  Implementer did not exercise it: starting VMs or containers is the owner's.

## 3. F-U9B-5 / R2: confirmed. The owner's decision is required

The pre-reboot run captured two unplanned lo0 re-skips (`work/stage7-enforce-log.txt`,
`work/stage7-pf-events.log`). The daemon repaired both with its lo0-only un-skip:

| InternetSharing → pfd | Daemon un-skip | lo0 skipped | Coincides with |
|---|---|---|---|
| 06:45:31Z | 06:45:40–41Z | ≈ 10 s | V21 starts (1 s after `preflight.out`) |
| 06:49:32Z (`mis_pf_refresh_port_forwarding_rules`) | 06:49:46Z | ≈ 14 s | V21's admission ends (1 s after its last file) |

- The trigger is Docker network churn during V21's setup and teardown. InternetSharing asks pfd to refresh port
  forwarding, and pf comes back with lo0 skipped. Run 1 showed the same pattern at teardown.
- Each event leaves lo0 unfiltered until the daemon's next pass: at most its 30 s interval, observed 10–14 s.
- The first event happened while V21's admitted runs were starting in the capsules. During such a window the boundary
  uid's loopback traffic is unfiltered, admission only gates new work, and the attestation can take up to its 15 s
  snapshot to notice.
- R2 assumed loss windows were rare. That does not hold on a host where Docker or VM networks change, and Lockstep's
  own Docker tooling changes them.
- **The pre-fault gate worked.** At 06:49:43Z it saw `--check exit 3`, `lo0=skipped` and `interface-skipped`, and
  held until the attestation passed at 06:49:59Z. After the un-skip, the attestation stayed FAIL for about 13 s
  longer, which errs fail-closed.

## 4. Harness defects found (no effect on the verdict; not fixed: the Planner decides the next revision)

| Id | Defect |
|---|---|
| H-R2-1 | V11's MEASURED line counts only `mis_pf_refresh` log lines, so it reports "pfd refreshes … 1". There were 2: the 06:45:31Z burst has no such line, but the daemon's un-skip proves it. Counting the daemon's lo0 un-skips is more faithful |
| H-R2-2 | V10 "lo0 is filtered after boot" PASSes while pf is disabled. pf's skip list is empty because pfd never loaded, but with pf disabled nothing is filtered on any interface, so the check is vacuous. It should be NOT_RUN or FAIL when pf is disabled |
| H-R2-3 | V10's guest-networking line reports a NOT_RUN smoke S7 (`not run: S1 blocked`) as FAIL. The code expects the text `did not run`, so its BLOCKED branch never matches the smoke's `not run:` wording |
| P-R2-1 (package) | `host-boundary-effective` reports `policy-unreadable` instead of `pf-disabled` when pf is disabled and the child is absent (§2). The outcome is fail-closed, but it contradicts `d6-sec-v4.md` §D. A frozen package file |

## 5. For the Planner and the owner

1. **The boot design (§2).** pf's enablement at boot depends on InternetSharing. These are options, not
   recommendations, and each needs a Planner decision and probably a package change:
   - Lockstep holds its own pf enable reference (`pfctl -E` with the token kept, which the current design forbids).
   - The daemon waits until something else enables pf (current behaviour: capsules unavailable until then).
   - Qualify V10 with InternetSharing up and record pf-disabled as a fail-closed residual.
2. **R2 (§3).** Recurring lo0 loss windows of 10–30 s on every Docker or VM network change. This needs the owner's
   decision before any unattended engineering.
3. **H-R2-1 to H-R2-3** for the next harness revision. **P-R2-1** goes with any package change.

## Evidence

- `.local/evals/phase-06-u8c/q-20261201t062936z-e1531c/`: `d11/` (pre-reboot, sealed), `post-reboot/` (sealed),
  `final-matrix.tsv`.
- The credential-safe export, regenerated by `resume`:
  `.local/evals/phase-06-u8c/exports/q-20261201t062936z-e1531c-evidence.tar.gz`.
- The Planner packet: `.local/handoff/phase-06-d11-run2-handoff.zip`.
