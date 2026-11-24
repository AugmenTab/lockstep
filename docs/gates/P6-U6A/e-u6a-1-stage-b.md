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

## Record

(filled in as the steps run)
