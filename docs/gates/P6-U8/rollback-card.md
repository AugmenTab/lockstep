# D6-SEC v4 rollback (Update 8)

You don't need Claude to run this. Everything here works locally: it needs no network and no working loopback.

## The command

```sh
cd /Users/tab/personal/lockstep
sudo scripts/capsule/d6-sec-rollback                    # network rollback (the usual case)
sudo scripts/capsule/d6-sec-rollback --uninstall        # also remove Part 2's files
sudo scripts/capsule/d6-sec-rollback --uninstall-all --destroy-boundary-capsules   # also Part 1
```

The network rollback does these steps in order:

1. Stops the Lockstep service.
2. Stops every boundary capsule. A boundary VM that won't stop gets `pkill -u _lockstep_capsule`, which kills that user's processes only.
3. Disables and boots out both Lockstep daemons, and checks that they are gone. Disabling keeps them out after a reboot; `bootout` alone would not. If a daemon can't be booted out, the script stops and touches nothing in pf. To use D6-SEC again later, run `sudo launchctl enable system/<label>` for each daemon first.
4. Runs `lockstep-pf-enforce --remove`. It then verifies the result itself rather than trusting the exit code.
5. If step 4 failed or the enforcement script is missing, it uses the fallback. The fallback does not depend on the Lockstep script. It flushes only Lockstep's child and loads an options file made fresh from P0. It refuses to load that file if another interface is skipped now, because the file would un-skip it.
6. Checks that pf is still enabled, that lo0 is skipped and that the child is empty.
7. Takes a snapshot R and compares it with P0. Two differences are allowed and printed: the empty child listing, which disappears at the next reboot, and InternetSharing changes.

Exit codes:

| Exit | Meaning |
|---|---|
| 0 | Restored and verified |
| 1 | NOT complete. Read the log it names |
| 2 | Restored, but R differs from P0 in some other way. Nothing is uninstalled. Stop and report |
| 65 | Refused before changing anything |

Everything is written to `.local/evals/d6-sec-v4/rollback-<time>/` (`rollback.log`, `R/`, the diffs).

The script never runs:
- `pfctl -E`, `-d` or `-F all`;
- a main-ruleset load;
- a write to `/etc/pf.conf`.

It never touches InternetSharing, `.local/cvm` (your Brigid and vm* capsules run as you), or the Lockstep database.

It is tested offline in `scripts/lib/check-d6-sec-rollback` (42 cases) and has had an independent review, whose findings are fixed.

## Only if the script itself cannot run

```sh
sudo launchctl disable system/com.lockstep.pf-attest
sudo launchctl disable system/com.lockstep.pf-enforce
sudo launchctl bootout system/com.lockstep.pf-attest
sudo launchctl bootout system/com.lockstep.pf-enforce
sudo pfctl -a com.apple/100.lockstep -F rules
sudo pfctl -a com.apple/100.lockstep -F Tables
sudo pfctl -n -O -f .local/evals/d6-sec-v4/P0-options/lo0-reskip.pf
sudo pfctl -O -f .local/evals/d6-sec-v4/P0-options/lo0-reskip.pf
sudo pfctl -s Interfaces -i lo0 -v        # expect: lo0 (skip)
```
