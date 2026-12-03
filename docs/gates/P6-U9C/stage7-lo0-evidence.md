# Update 9C — F-U9B-1 §3.2: what the available evidence says about lo0's re-skip

**Question.** In the first D-11 execution (`q-20261201t020842z-cc2d86`), lo0 was skipped during V11's deliberate loss.
What skipped it?

**Answer.** The available evidence makes one cause probable. It does not establish it.

## The evidence

This is macOS's unified log for the stage-7 window, read without privilege on 2026-11-30. Local time is UTC−6, so
20:29:51 local is 02:29:51Z. Full excerpts: `.local/evals/phase-06-update9c/stage7-unified-log.txt` and
`stage6-v21-unified-log.txt`.

| Local time | Event | Source |
|---|---|---|
| 20:25:45 | V21 starts. `u8c-admission` creates its internal Docker network. | `d11/work/preflight.out` mtime; V21's own code |
| 20:25:46 | `InternetSharing[80160]` opens three connections to `com.apple.pfd` | unified log |
| 20:25:53 | the enforcement daemon's interval run takes **1.1 s**; its idle runs take 0.55–0.59 s | launchd spawn and exit lines |
| 20:29:28 | the daemon's last interval run before the fault (0.56 s) | launchd |
| 20:29:41 | V21 ends, and its exit trap removes the Docker network | `d11/admission/*` mtimes; V21's own code |
| 20:29:42 | `InternetSharing`: `mis_client_release: mis_pf_refresh_port_forwarding_rules, err 0`, served by `pfd`. In the same second the network interface list loses `bridge102` | unified log |
| 20:29:50 | gate 1b; the root helper writes its snapshot | `fault-gate-1b-*` mtime; launchd |
| 20:29:51 | `removing service: com.lockstep.pf-enforce`: the deliberate bootout, followed by the flush | launchd |
| 20:30:05 | the first snapshot written after the fault | launchd (`com.lockstep.pf-attest` spawned) |
| by ~20:30:31, 20:30:51, 20:30:53 | the attestation reports `interface-skipped`: at the end of V11's 40 s detection window, and at V12 and V12c. The intermediate attestations were not recorded (the first execution kept only the last line) | V11 FAIL line; `d11/work/v12`; `d11/v12c/check.txt` |
| 20:30:56 | the daemon is bootstrapped again (`speculative`) and runs for 3 s | launchd |
| 20:31:08 | the attestation passes again | V11 PASS line (14 s after the daemon's return) |

## Reading

- **What pf did.** The skip came from the pf refresh InternetSharing asked `pfd` for at 20:29:42. That was nine
  seconds **before** the bootout, and the daemon had last run at 20:29:28. Its next run would have been about 20:29:58,
  but the bootout came first. So lo0 was most probably already skipped when the fault began.
- **What triggered the refresh.** The refresh followed V21's own Docker network removal by one second, and coincided
  with `bridge102` disappearing. OrbStack mirrors Docker networks to the host, so the removal plausibly took that bridge
  down. V21's network creation four minutes earlier produced the same `InternetSharing` → `pfd` pattern. The
  daemon run seven seconds after it took twice as long as an idle run, which is what re-applying lo0's options costs.
- **What this does not show.** It does not show that `pfd`'s refresh rewrote lo0's skip flag. That needs the daemon's
  own log (`/var/log/lockstep-pf-enforce.log`, root's), which would show an `applied: … lo0` line at 20:25:53 and a
  re-skip recovered at 20:30:56. The next attended run collects that log itself (§3.2).
- **What is not to blame.** The daemon itself: it re-skips lo0 only in `--remove` or a latched options restore, and
  neither happened. Nothing here is blamed on macOS, OrbStack or InternetSharing as a defect. The observed sequence is
  recorded, nothing more.

## Consequences in Update 9C

1. **A verified pre-fault state.** V11's loss now begins only after `lockstep-pf-enforce --check`, pf itself (child
   loaded, lo0 filtered) and the attestation all show the boundary in force, waited for up to ~75 s with the daemon
   running. This removes the likely cause of the first execution's masking: a loss begun from an already-skipped lo0.
2. **A concurrent skip is still possible.** If lo0 is skipped during the window anyway, the run classifies it
   (`interface-skipped`, corroborated), and makes the specific anchor-loss check by the controlled step.
3. **The interval's evidence is collected in the run.** Both the daemon's log (stages 6–7) and the pf events are kept.
4. **R2 and R7: owner decision needed if confirmed.** If the collected log confirms that VM or Docker network changes
   re-skip lo0, then R2's "recurring re-skipper" exists. R2 had recorded none seen in 579 s. That would be a materially
   greater exposure than the approved envelope, and it needs an owner decision before unattended engineering
   (`enforcement-loss-residual.md`).
