# E-U6A-1 — stage A record and stage B decision request

Session: 2026-11-23 23:34 – 2026-11-24 00:10 CST, attended by the owner, who ran every privileged command in their own
terminal; Claude read the snapshots and checked networking. Evidence: `.local/evals/phase-06-u6a-e1/` (snapshots S0,
S0b, SA1–SA4, SA5a, SA5b, SA6, SA-restored; `pf.conf.copy`, `com.apple.copy`, `a5-throwaway.yaml`).

**Status: stage A complete and its probe rules flushed. Planner disposition (`.local/plans/phase-06_update6b.md`):
A+ accepted with D1 and D2 recorded. This does not assert that the host returned to S0b. Stage B continues from a new
baseline S1 (`e-u6a-1-stage-b.md`).** Committed evidence (immutable): `docs/gates/P6-U6A/evidence/e-u6a-1/`. Host now: `lo0` still `(skip)`, `/etc/pf.conf` unchanged (diff with the copy empty), no
Lockstep rule loaded, the Lockstep service and helper untouched.

## 1. Changes to the procedure during the session

1. **Snapshot script fixed before any change** (`docs/gates/P6-U6A/files/e-u6a-1-snapshot.sh`). S0 showed
   two read-side bugs: Apple's pfctl has no `-s limits` (its name is `-s memory`), so `limits.txt` held a usage error and
   the stage B generator would have refused; and `-s Interfaces` prints `(skip)` only with `-v`, so compare.txt
   recorded no skipped interface. Both reads were fixed and the baseline retaken as **S0b** (diff S0→S0b = exactly those
   two sections). S0 is kept as the record of the bug. The offline sample in `.local/u6a/s0-sample` had hidden both.
2. **Stop condition reached at SA5b and set aside by the owner** (§3, D1). The owner chose to finish A6 and the stage A
   restore rather than stop at SA5b; both are in the design and changed nothing further.
3. VM networking was checked by Claude from the Mac (no VM login): an outbound HTTPS request from an existing OrbStack
   container (`personal-site-preview-1`; the Lockstep containers not touched) after every step, and from inside the A5
   VM. The owner's VMs here are four Virtualization.framework VMs; three own bridge100/101/103 (no Lima instances).

## 2. Stage A observations

| Step (UTC) | Action | compare.txt vs previous | Probe evaluations / packets | Networking |
|---|---|---|---|---|
| S0b 05:39 | baseline | matches I0 (pfd sole holder, only Apple's children, `lo0 (skip)`) | — | ok |
| SA1 05:46 | `sudo pfctl -a com.apple/100.lockstep-probe -f …/lockstep-probe.pf` | **only** the child and its rule added | 2 357 / 0 | ok |
| SA2 05:52 | wait | none | 11 312 / 0 | ok |
| SA3 05:57 | wait | none | 27 933 / 0 | ok |
| SA4 06:02 | wait | none | 48 876 / 0 | ok |
| SA5a 06:02 | `limactl start` throwaway vzNAT VM | InternetSharing added `shared_v4`/`shared_v6` (references + NAT on en0), bridge102 `pass quick`, the new subnet in both isolation tables; **no main reload; probe child untouched** | 48 876 / 0 | ok; VM HTTP 200 |
| SA5b 06:03 | `limactl delete --force` | bridge102 rules and the NAT removed; **`shared_v4`/`shared_v6` anchors, their en0 rules and the two table entries remain** (D1) | 49 249 / 0 | ok |
| SA6 06:09 | 5 min wait (A6) | none: the residue did not clear | 49 507 / 0 | ok |
| SA-restored 06:09 | `sudo pfctl -a com.apple/100.lockstep-probe -F rules` | the rule removed; **the empty child anchor is still listed** (D2) | — | ok |

The pfctl load printed Apple's generic `-f` warning ("could result in flushing of rules present in the main ruleset");
the snapshots show nothing outside the anchor was touched.

**Expected-observation verdict (§E element 9):** the A+ facts the decision rule depends on all held. The child loaded,
was reached by ordinary traffic (49 507 evaluations), never matched (0 packets), and was left alone by `pfd` and
InternetSharing for 23 minutes, including while InternetSharing added and removed a network. Two literal A+
conditions did not hold:

- **D1, InternetSharing residue (not caused by the probe).** After the VM was removed, InternetSharing kept
  `com.apple.internet-sharing/shared_v4`/`shared_v6` (references in its anchor, `scrub on en0`, `pass on en0 … keep
  state`, no NAT) and the subnet entries in `network_isolation_table_v4/v6`. Evidence that this is ordinary
  InternetSharing behaviour: S0 already held 22 isolation-table subnets for only 3 live bridges (it never prunes the
  tables). The `shared_*` anchors were absent in S0, so something removes them later (reboot or an InternetSharing
  restart, not measured). The design's expectation "compare.txt identical after the VM network was added and removed"
  was wrong about InternetSharing; the probe flush cannot undo another service's state.
- **D2, empty child after `-F rules` (caused by the probe).** Apple's pf kept `com.apple/100.lockstep-probe` listed as an
  empty anchor (no rules, NAT or tables). It is inert: an empty anchor matches nothing. But "the probe child listing gone"
  did not hold, and no design-approved command removes it. Expected to vanish at reboot (unmeasured).

**Side observation.** The evaluation rate fell from about 3 000/min to about 50/min once `shared_v4`'s
`pass on en0 inet all flags any keep state` appeared. Likely cause: en0 connections now create states, and later
packets skip the ruleset. For A′ this means uid block rules see only the first packet of a stateful connection, which
is sufficient for blocking. But whether the host is stateful on en0 depends on InternetSharing's current residue.

## 3. Stop-condition accounting

| Condition (§E element 7) | Hit? |
|---|---|
| any compare.txt difference other than the probe child (A) | **yes, at SA5b (D1) and after the restore (D1, D2)** |
| a second or missing `References` holder | no (pfd sole holder throughout) |
| loss of networking in the owner's VMs | no |
| password prompt in a read-only step | no |

Per §E, a stop condition means restore, record, return, and no retry in the same session. The restore was done, this
is the record, and stage B was not started.

## 4. Decisions requested from the planner (all dispositioned in `phase-06_update6b.md` as recommended)

1. **Stage A verdict.** Accept as **A+ with D1/D2 recorded** (Claude's recommendation: the facts the decision rule uses
   held; D1 is InternetSharing's own and D2 is inert). The alternative is A−, which under §E element 10 sends the design
   to a C2 amendment.
2. **Stage B baseline.** S0b can no longer be the restore target (D1, D2 are now part of the host). Recommended: B
   begins with a fresh snapshot **S1** taken immediately before B0; the options files are generated from S1; every B
   comparison and the B restore are against S1. Any InternetSharing change during B (no VM starts or stops during the
   10 min) remains a stop condition.
3. **Stage B stop rule for D2.** Recommended: the empty `com.apple/100.lockstep-probe` listing is part of S1 and is not
   a difference.
4. **Design corrections for D6-SEC v4 / D-11** (if A+ is accepted):
   - Rollback (§F): `-F rules` leaves an empty child. Either accept it as inert until reboot, or find and qualify a
     removal method in a later attended session.
   - V16 (preservation of other services' anchors): it must tolerate InternetSharing's own growth (residue `shared_*`
     anchors, never-pruned table entries) and still detect removal.
   - The snapshot script fix (§1.1) is to be committed with this record.
5. **When.** Stage B (B0 generate and parse-check, B1 no-op load, B2 un-skip ≤ 10 min with a local workload, restore)
   needs about 25 attended minutes. It is the riskier half because all loopback traffic passes through pf while lo0
   is un-skipped. It is not to run until items 1–3 are decided.
