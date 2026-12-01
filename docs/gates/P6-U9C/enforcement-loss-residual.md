# Update 9C — F-U9B-5 (U9C-11): running workloads during enforcement loss

**R7 stays an explicit, outstanding limitation.** This record states what was measured and how it compares with the
approved residual envelope. It goes into the security disposition and into the eventual Caesura authorization packet.
It is not a redesign of loss containment.

## What the first real D-11 execution measured

Source: `q-20261201t020842z-cc2d86`, sealed D-11 evidence.

- **A running capsule reached a protected host service during the deliberate loss.** With the child flushed and the
  daemon booted out, the guest of the running disposable capsule d11a opened a **new** TCP connection to the host's
  LAN test service (`V11m … was open`). The guest stayed `Running` throughout (`V11m`).
- **A connection opened during the loss carried data until the restore, then nothing.** V11e saw 2 lines arrive
  during the loss and none after the restore, when the daemon killed the host-to-private states.
- **New work was refused throughout.** The helper refused a run (`V12b`), the preflight refused, and the Supervisor
  held (`V12`, `V12c`). The refusal reason was `interface-skipped` rather than the expected `anchor-absent`;
  `stage7-lo0-evidence.md` explains why.
- **Timing of this one deliberate suspension.**
  - The daemon was out from 20:29:51 to 20:30:56 local: 65 s.
  - The attestation passed again 14 s after the daemon returned, about 80 s after the bootout.
  - lo0 was probably already skipped from 20:29:42 (`stage7-lo0-evidence.md`), so the guest's exposure to host-self
    services probably ran about 9 s longer than the deliberate suspension.

These figures describe one **deliberate** suspension. They are not a bound on exposure in general.

## The approved envelope, and how the measurement compares

The approved residuals are D6-SEC v4 §H and Update 8C `residuals.md` items 4 and 10.

| Item | Approved | Measured or newly evidenced | Within the envelope? |
|---|---|---|---|
| R7: the guest runs before and outside admission | Admission bounds new work only. A running guest's exposure during a loss is "the measured V11/V11m exposure (about 30 s plus 15 s)". Disposable capsules are mandatory for the first unattended qualification. | **A running guest can reach a protected host service while the policy is lost.** The time it can do so equals the loss window. | The **kind** of exposure is the approved R7. The 30 s + 15 s figure is the daemon-managed recovery bound; the first execution did not exercise it, so nothing measured contradicts it. |
| R2: a recurring lo0 re-skipper | "None observed in 579 s. If one appears, each re-skip means up to 30 s refused (no state kill)." | **Probable but unconfirmed:** InternetSharing's `pfd` refresh after Docker or VM network changes. It was seen twice during one D-11, each time right after V21's Docker network was made or removed. | **Not yet decided.** If the next run's daemon log confirms it, every network change on this Mac (for example OrbStack Docker networks) may open a window of up to ~30 s (the daemon's interval) plus up to 15 s (the snapshot) in ordinary operation. In that window lo0 is unfiltered, and a **running** capsule can reach host services. R2 assumed such windows would be rare. With Docker in daily use they would be frequent. |

## Disposition

- **R7 remains open.** Disposal policy does not prevent exposure during an active capsule's lifetime. A disposable
  capsule limits what persists **after** it, not what a running guest can do during a loss window.
- **The R2 finding is reported for an owner decision.** If the next attended run's enforcement log and pf-events log
  confirm network-change re-skips, the frequency of loss windows is materially greater than R2 assumed. Per Update 9C
  §7, unattended engineering must not begin before an explicit owner decision on that risk. Mitigations are for that
  decision; none is implemented here:
  - a shorter daemon interval;
  - an event-driven re-apply;
  - holding Docker network changes during unattended runs;
  - accepting the residual with its measured frequency.
- **What the next run measures.**
  - The stage 6–7 enforcement log (`stage7-enforce-log.txt`). Every daemon `apply` line that recovers lo0 marks one
    re-skip and when it was repaired.
  - The pf events (`stage7-pf-events.log`). These give the refresh count and times.
  - V11's MEASURED line, which reports the count of InternetSharing-requested `pfd` refreshes in stages 6–7.
- **Nothing is claimed beyond that.** No universal exposure bound, no "disposal prevents exposure", no change to the
  approved residuals without the owner.
