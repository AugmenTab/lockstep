# Update 7 independent review: dispositions

The review was read-only, by one reviewer given the code, not the conclusions. It ran only model-free fixtures.
Findings are in `review-findings.md`: 1 High, 5 Medium, 8 Low. **All are fixed, except F11's race, which is mitigated
(see below).** Nothing is left open.

| # | Sev | Finding | Disposition | Evidence |
|---|---|---|---|---|
| F1 | High | The table was compared as text; pf prints `::ffff:0:0/96` as `::ffff:0.0.0.0/96`, so the child would never match and enforcement would never start | **Fixed.** The installation records `table-sha256` from pf's own output, beside `rules-sha256`. The stand-in now prints pf's spelling | `check-pf-enforce` F1, F4b, F18 |
| F2 | Med | The options restore was not verified and could repeat every 30 s | **Fixed.** The restore is verified against V0, and every anomaly **latches**: nothing more changes until the owner removes the latch | F7, F7b, F7c |
| F3 | Med | The state kill was host-wide, ran after every recovery and also cut VM-to-VM flows | **Fixed.** It runs after a **child** recovery only. It kills only states **from the host's own addresses** to private ranges, same family; VM-to-VM flows are spared | F1 (37 pairs, none "from anywhere"), F3 (lo0 only: none) |
| F4 | Med | D-11 V11 grepped a string the script never writes, and would have matched old lines | **Fixed.** It matches only lines written after the bootstrap | `check-d11-host` V11 |
| F5 | Med | Interrupting D-11 during V11/V11b left no enforcement daemon | **Fixed.** The trap bootstraps the daemon and runs `--apply`; a failed bootout skips the test as FAIL | `enforce_off`/`enforce_in`/`cleanup` |
| F6 | Med | V11b re-skipped with the pre-install snapshot's options | **Fixed.** It uses a snapshot of the current state; V16 also compares pf's options at the start and end of D-11 | V11b, V16 |
| F7 | Low | An empty options read would reset everything to defaults | **Fixed.** It refuses to restate fewer than 20 timeouts or 5 limits (this Mac has 25 and 6) | F1 (the stand-in models all 25 and 6) |
| F8 | Low | loginterface was not captured | **Fixed.** It is in the view and restated if set (none is set on this Mac) | `options()` |
| F9 | Low | An lo0 read error counted as filtered | **Fixed.** The states are filtered, skipped or unknown; unknown is never in force (exit 7; `--check` exits 3) | F17 |
| F10 | Low | A partial options load on SIGTERM | **Fixed.** INT/TERM are ignored during writes. V0 is kept as `pf-enforce.pending` until the run completes; an interrupted load that changed options latches | F16 |
| F11 | Low | Lock takeover race; a reused pid blocked enforcement silently | **Mitigated.** A recent lock with no pid yet is busy. A lock older than 5 min is stale whatever its pid. A busy exit is logged. launchd never overlaps one job's runs; the remaining race needs two manual runs at once | F13 (three cases) |
| F12 | Low | Unbounded log growth | **Fixed.** Nothing is logged when in force, the latch stops repeats, and a newsyslog entry is packaged | `files/lockstep-pf-enforce.newsyslog.conf` |
| F13 | Low | Weak checks (P2; D-11 evaluations; `--check` versus the lock) | **Fixed.** P2 is labelled a premise. V1b also requires the block rules' **Packets** to rise during V3. `--check` retries on exit 75 | u7 P2, D-11 V1b |
| F14 | Low | Trust looked at the immediate parent only and ignored ACLs | **Fixed.** Every ancestor of the physical path must be ours or root's, not writable unless sticky, without an ACL | F9 |

Confirmed sound by the review (no action):
- pf-enforce cannot touch the main ruleset, run `-E`/`-d`, or flush outside the child.
- The options restatement matches the measured format.
- It is compatible with bash 3.2.
- The attestation fails closed on every child-placement variant tried.
- "First in the listing" is the right ordering condition.
