# Return: Phase 06 Update 9C — operational qualification completion (implementation)

**Basis:** `58ed7f1`. **Code:** `ebea50c` (tested; the preparation ran on it, clean). This return is the commit after it.

**Status:**
- The harness, lifecycle and preflight corrections are implemented and checked model-free.
- They are exercised live on disposable owner capsules wherever that needs no privilege.
- They are independently reviewed (`docs/gates/P6-U9C/review-update9c.md`).
- **Nothing here is operationally accepted.** D-11 remains FAILED from `q-20261201t020842z-cc2d86` (88/2/1/4), unchanged
  and not reinterpreted. Phase 06 and D-11 are not accepted. No reboot. Caesura not started.

**Installed package: unchanged (U9C-12).**
- D6-SEC v4.2, package `8ad26e5`, release `u8b-8ad26e5`.
- The two package files this increment would otherwise have touched, `scripts/lib/d11-lib.sh` and
  `scripts/capsule/boundary-lib.sh`, are byte-identical to the manifest (`d42cad32…`, `a6360b6d…`). The new decisions
  live in new, unpackaged files.
- The preparation's manifest step passes (below). Nothing was installed, reinstalled or rolled back.

**The remaining command (owner, real terminal):** `scripts/capsule/d6-sec-qualify start`

It recognises the installed v4.2, runs the corrected D-11, collects the evidence listed in operator-procedure §7, and
stops before any reboot.

## Dispositions

### F-U9B-1 — policy-loss qualification (U9C-01 to U9C-05)

**Cause of the masking: probable, not established.** Evidence: `docs/gates/P6-U9C/stage7-lo0-evidence.md`.
- macOS's unified log, readable without privilege, shows that 1 s after V21's Docker network was removed,
  InternetSharing asked `pfd` to refresh pf. That was 9 s **before** the deliberate bootout. The daemon's next run
  would have repaired lo0, but the bootout came first.
- So lo0 was most probably already skipped when the fault began.
- The daemon's own log, which would confirm it, is root's. The next run collects it itself. No owner command is asked
  for.

**Changes in `scripts/lib/check-d11-host` stage 7.** Decisions are in `scripts/lib/d11-evidence-lib.sh`.

| Requirement | Implementation |
|---|---|
| Verified pre-fault state | The loss begins only when `lockstep-pf-enforce --check` exits 0, pf shows the child loaded and lo0 filtered, and the attestation passes, all at once. The run waits ≤ ~75 s with the daemon running. The Supervisor must also proceed (new V12c line). Gate 1c then checks exposure, with no authentication between it and the bootout. |
| Fault introduced, verified (U9C-01) | The flush's exit status and output are kept. pf is read right after. The fault stands only if the flush exited 0 **and** the child is seen empty. Otherwise BLOCKED, and nothing dependent runs on an uncertain fault. |
| Classification (U9C-02) | Each attestation during the window is logged with pf's state and the root snapshot it decided from (`work/v11-observations`). `anchor-absent` needs the child seen empty. `interface-skipped` also needs lo0 seen skipped. Both pf and the snapshot must agree. Unrelated reasons, malformed lines and missing or contradicting observations are INCONCLUSIVE. A loss never reported is FAIL. |
| Specific anchor-loss obligation (U9C-03) | Either shown directly (`anchor-absent`), or, when a concurrent skip masks it, by a **controlled step**: lo0 is un-skipped with the daemon's own options method (the tool V11b re-skips with) while the child stays empty, and then `anchor-absent` is required. The attestation's check order is unchanged. Generic refusal never replaces this. |
| V12 and V12c (U9C-04) | Each accepts `anchor-absent` or `interface-skipped` only as pf supports it both before and after the decider ran. An admission during the loss is FAIL. `u8c-admission --expect` takes exact alternatives (`A\|B`). |
| Timing (U9C-05) | One MEASURED line separates: time suspended (daemon out); fault to first valid detection, with its reason; fault to verified restoration; daemon return to restoration. It states that daemon-managed recovery was not exercised and that this is no universal bound, and counts InternetSharing's pf refreshes in stages 6–7. |
| Restoration | Restored only when the attestation passes, `--check` exits 0 and pf shows the child loaded and lo0 filtered. Otherwise the run prints `RECOVERY REQUIRED` (the lifecycle stops: `recovery-required`), V12d is BLOCKED and V11b is not started. The same applies after V11b. |
| Evidence of the interval | The daemon's own log lines for stages 6–7 (`stage7-enforce-log.txt`) and the filtered pf events (`stage7-pf-events.log`). |
| Preserved | V11b (its re-skip is now also verified as introduced), V11e, V12b and V12d. |

**Inventory** (`scripts/lib/d11-inventory.tsv`): V11 PASS 3→6 (pre-fault, introduced, detected, anchor-specific,
reloaded, restored); V12c PASS 1→2 (positive pre-fault admission).

### F-U9B-2 — V3c control capsule (U9C-06, U9C-07)

**Confirmed, not only inferred.** `limactl create` with the failed run's own state path refuses:
`…/lockstep-d11c/ssh.sock.1234567890123456 must be less than UNIX_PATH_MAX=104 characters, but is 154`. It writes
nothing (`.local/evals/phase-06-update9c/v3c-socket-confirmation.txt`).

**The fix is in the lifecycle only** (`scripts/lib/qualification-lib.sh`):
- `q_control_alloc` makes `~/.lockstep-q/XXXXXX`: 0700, the owner's, a unique mktemp name, and never a link or a
  group-writable or ACL'd base. A marker binds it to the qualification ID. The socket path is 83 bytes, 20 below the
  limit. The function refuses anything within 16 bytes of the limit.
- `q_control_release` removes the directory only if it sits directly under the base, is private, is marked for this ID,
  and no process names it. It decides from the captured process table, never from a pipeline status.
- `d6-sec-qualify` allocates the state, passes it, and releases it on **both** the attended and the noninteractive
  paths. `abandon` releases it, or names a control capsule that remains.
- `d6-sec-update8b-qualify` checks the socket path before D-11.
- The state is never under the evidence or `.local/qualification-state`.

**In the harness:**
- V3c refuses a too-long path explicitly.
- It copies Lima's create and start logs, the runtime journal and `ha.stderr.log` to `work/v3c-diagnostics/` **before**
  the destroy, and names Lima's fatal line in a BLOCKED result.
- PASS now also needs the listener to receive the control capsule's own nonce. The same live listener, the one the
  boundary capsule could not reach, must be shown live before and after.

**Live:** seven disposable control capsules (live-1 … live-7, one per directory) provisioned in 38–42 s from the
short state. Each reached the host's live LAN listener, was destroyed, and its state was released.

### F-U9B-3 — V6b and V19 (U9C-08, U9C-09)

**The rule is unchanged:** an uncorroborated timeout stays INCONCLUSIVE. Corroboration is now obtained.

**V6b.**
- **What the live guest showed:**
  - IPv6 stack working: `::1` answers, and eth0 has a link-local address.
  - Only route: `fe80::/64 dev eth0`. No default route.
  - All-nodes multicast on eth0: no IPv6 node answers except the guest itself.
  - `fe80::1`: neighbour state `INCOMPLETE` after the probe.
  - `fd00::1`: `ip -6 route get` says the network is unreachable.
- **Classification.** `d11_v6_class` classifies each probe from these facts: missing route, unreachable destination,
  failed neighbour discovery (only with **no** other IPv6 node on the link), explicit refusal, open, or unexplained
  timeout. The guest's own stack is the positive control.
- **Why `fe80::1` stays a valid target.** Its timeout is now explained (failed neighbour discovery on a link with no
  other IPv6 node), not assumed.
- **New: the host's own global IPv6 address.** The lifecycle now passes en0's global IPv6 address
  (`--lan6-address`), so the most relevant protected IPv6 destination is probed too. No IPv6 path is fabricated.

**V19, the capsules' actual control listeners.** Every V19 scenario is retained.
- **Identity.** `netstat -anv` gives the listener's pid, and that process must be the target capsule's own host agent
  (`--pidfile …/lockstep-<capsule>/ha.pid`, uid 401).
- **Receive side.** The target guest's sshd logs one `banner exchange: … invalid format` line for every connection
  that does not speak SSH. Lima's own connections speak SSH and add none (shown live). The probe's line adds one if
  delivered.
- **Positive control.** The owner sends a line to the same listener (the owner's uid is not filtered), and that count
  must rise. Live: 0 → 1, and a Lima SSH command added nothing.
- **The FAIL path.** A non-SSH line the guest sends to its own sshd raised the count 1 → 2, so a delivery is seen.
- **The probe.** The guest-root attempt is counted by a one-off iptables rule for exactly that destination and port.
  The count must not rise across it.
- **Two limits, stated plainly.** Attribution is by exclusivity: no other non-SSH client is in the window. And Ubuntu's
  sshd 9.6 does not log the offending line's text, so a nonce cannot be read back. The live checks also found that a
  `sudo grep NONCE` matches its own sudo log line. Nothing puts a nonce on a command line.
- **Timing.** While guest root has rerouted 127/8, the guest's own `sudo` takes about 2 minutes (live: 125 s, past the
  runtime's 120 s run limit). So the counters and the sshd counts are taken before the rerouting or after the routes
  are back; only the unprivileged attempts run in between.
- **The delivery probes (V8b, V19's 47431).** They now count their **own** packets instead of eth0's whole transmit
  counter, which also counted the control channel's replies. They require the listener alive and accepting after the
  probe, and its capture readable. A missing, unreadable or malformed piece never passes (`d11_delivery`).

### F-U9B-4 — the complete unattended preflight (U9C-10)

**What the check is.** `host-network-exposure` (`scripts/capsule-preflight`) is Phase 5's listener-inventory
**heuristic** (VM-1 update 1 §4). It treats every listener beyond loopback as reachable, because in version 1 (the
runtime as the owner) nothing stops the guest from reaching the Mac's other addresses. It demonstrates no
reachability.

**Why it is superseded, and only where.**
- In boundary-user execution (version 2), every guest connection leaves as uid 401 (the attestation checks each host
  agent).
- v4.2 blocks that uid's TCP and UDP to every address of the Mac (`to (self)`) and every private range, which D-11
  demonstrates (V3, V3u, V4, V8, V8b).
- **Decision** (`scripts/capsule/exposure-decision.sh`): the attested boundary decides **only** for version 2 with the
  attestation passing **now**.
- **The listeners are still listed** (a NOTE line), never suppressed, and nothing is approved for anyone else.
- **Otherwise the heuristic decides, unchanged:** version 1, or an attestation that is absent, stale, failed or
  unverified. An incomplete inventory always fails. The owner's LAN exception is unchanged.

**Regression** (`scripts/lib/check-preflight-exposure`, 23 checks):
- the decision table;
- this Mac's real inventory (84 listeners beyond loopback) through the real `lan-exposure`, combined with real
  attestations over the R5 snapshots: `valid` passes by the boundary; `stale`, `anchor-flushed`, `lo0-skipped` and
  `unrunnable` fail; version 1 fails throughout;
- the wiring.

**D-11.** V20 gains a decisive line: the **complete** unattended preflight must pass (0 failures). The former
MEASURED line is replaced; inventory V20 PASS 1→2, MEASURED row removed.

### F-U9B-5 — running workloads during policy loss (U9C-11)

R7 stays open and documented: `docs/gates/P6-U9C/enforcement-loss-residual.md`.
- **Measured.** A running capsule reached a protected host service during the deliberate loss, and new work was
  refused throughout.
- **New, and needs an owner decision if confirmed.** The evidence points to a **recurring lo0 re-skipper**:
  InternetSharing's pf refresh after Docker or VM network changes, seen twice in one D-11.
  - R2 had assumed none, since none was seen in 579 s.
  - If the next run's daemon log confirms it, ordinary operation has loss windows of up to ~30 s + 15 s at every such
    network change, and running capsules can reach host services in them.
  - That is materially more than R2 assumed. Per §7, unattended engineering must not begin before the owner decides.

### §8 — the lifecycle's failure guidance

The `NEXT:` line no longer says every failed D-11 needs a new package and rollback. `q_failure_next` names, from the
run's own results:
- recovery first;
- an exposure or policy-identity FAIL: a possible runtime or firewall defect, for a separate decision, never an
  automatic rollback;
- other FAILs: diagnose; a harness defect needs a revision, and the package stays;
- BLOCKED or NOT_RUN: a missing prerequisite;
- INCONCLUSIVE: incomplete evidence;
- no results: the record.

It applies to the attended run, the noninteractive run and the post-reboot run. Installed-package recognition is
unchanged.

## Evidence (this increment)

| What | Where | Result |
|---|---|---|
| Preparation (manifest, `bash -n`, 14 model-free checks) at `ebea50c`, clean tree | `.local/evals/phase-06-update9c/prepare-final` | **all PASS** (manifest PASS: package `8ad26e5` unchanged) |
| `check-d11-lib` (new sections F, V, D, E, S) | prepare logs | all PASS |
| `check-preflight-exposure` (new) | prepare logs | 23 PASS |
| `check-qualification-lib` (new C, N, X) | prepare logs | all PASS |
| `check-qualify-noninteractive` (S2/S2a updated to the new stage 7) | prepare logs | PASS |
| The cause of the lo0 skip (unified log, no privilege) | `.local/evals/phase-06-update9c/stage7-unified-log.txt`, `stage6-v21-unified-log.txt` | `stage7-lo0-evidence.md` |
| Lima's socket limit, reproduced | `.local/evals/phase-06-update9c/v3c-socket-confirmation.txt` | refused at 154 bytes |
| Live, disposable owner capsules (no sudo, no pf) | `.local/evals/phase-06-update9c/live-1` … `live-7` | short state, V3c control, IPv6 topology, listener identity, receive-side control and FAIL path, counted probes |

The Haskell suites were not rerun: no Haskell, product admission or Supervisor code changed (§9). The preflight change
is shell-level, and its product-level checks are `check-preflight-exposure`, `check-r5-admission` and
`check-host-boundary`, all in the preparation.

## Acceptance criteria

| ID | Implementation | Operationally verified |
|---|---|---|
| U9C-01 fault introduction verified | ready | at the next attended run |
| U9C-02 concurrent loss classified | ready | at the next attended run |
| U9C-03 anchor-specific obligation kept | ready (direct or controlled step) | at the next attended run |
| U9C-04 V12/V12c corroborated | ready | at the next attended run |
| U9C-05 timing truthful | ready | at the next attended run |
| U9C-06 V3c short state | ready | **live**: owner control capsules (no pf) |
| U9C-07 V3c diagnostics kept | ready | at the next attended run |
| U9C-08 V6b evidence | ready | **live**: topology and classes on an owner capsule |
| U9C-09 V19 corroborated | ready | **live**: identity, control and FAIL path on an owner capsule; boundary capsules at the next run |
| U9C-10 preflight reconciled | ready | at the next attended run (V20's complete-preflight line) |
| U9C-11 residual documented | done | R2 confirmation at the next run |
| U9C-12 package preserved | done | manifest PASS |
| U9C-13 regression and review | done | see the review record |
| U9C-14 consolidated procedure | done | operator-procedure §7; one command |
