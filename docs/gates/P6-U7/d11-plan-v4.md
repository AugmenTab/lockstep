# D-11 — plan for D6-SEC v4. Status: **BLOCKED** until the owner approves and installs D6-SEC v4

Script: `scripts/lib/check-d11-host` (attended only; never run by `scripts/check`). It builds on `P6-U6A/d11-plan.md`
(itself built on U5's V0–V15); Update 7's additions are below. Nothing here has run on the host. Verified now:
`bash -n` is clean, and the script refuses before any `sudo` without `--attended`, `--release` or
`--pre-install-snapshot` (exit 64).

## Mandatory tests (preserved) and what Update 7 changes in them

| Requirement | Test | Update 7 |
|---|---|---|
| Trusted execution as the boundary identity | V0c, V0d, V2b, V15 | unchanged |
| Effective-policy attestation | V0, V0b | the helper and the record name `com.apple/100.lockstep` |
| Host/private TCP/UDP negative controls | V3–V6b, V8, V9 (+ control V3c) | **V3u UDP** explicitly; V2 reads the child |
| Listener after guest launch, guest root | V4, V5 | unchanged |
| Two-capsule isolation | V9 (D6-SEC-6) | unchanged |
| Development functionality | V7 | unchanged; connectivity now also in V18 |
| Policy loss | V11, V12 | the child flushed, then restored **by the enforcement daemon** (no pf.conf reload); the daemon's log must show the reload and the state kill |
| Reboot | V10 (by hand) | the daemon's log after boot, `--check`, the attestation, V1b again |
| DNS, ICMP | V13, V14 | against the approved residuals: DNS (a), `--icmp-policy residual` |

## Added for A′ (built in the script)

| Test | What it shows |
|---|---|
| V1b placement | The main translation and filter rules equal the pre-install snapshot P0 (no reload happened). `com.apple/100.lockstep` is com.apple's first child. `lockstep-pf-enforce --check` exits 0 (retried while the daemon holds its lock). The child is reached, and **its block rules' matches (Packets) rise during V3**. |
| V1c loopback | lo0 is not skipped, **and V3's refused connection raised lo0's Block counters** (the path M1 measured as unprotected). |
| V11 / V11b recovery | The enforcement daemon is booted out (checked) for the observation and bootstrapped for the restore. The trap always puts it back. V11 requires a **new** daemon log line with the child reload and the state kill. V11b re-skips lo0 with a file generated from the **current** state; it must be refused (`interface-skipped`) and then restored by the daemon. |
| V16 preservation | InternetSharing's references, `network_isolation` rules and both tables are the same at the start and end of D-11, and so are **pf's options** (hostid, timeouts, limits). The owner starts or stops no VM network during D-11, so any change is a failure. MANUAL: the owner's VM checklist. |
| V17 rollback residue | MANUAL at rollback: the child is listed but empty (D2). |
| V18 connectivity (Update 7 §3) | Each category is on its own line: **IP** (TCP to 1.1.1.1:443 by address), **DNS** (an address through the configured resolver), **HTTPS** (pypi.org), **LOOPBACK** (a 127.0.0.1 service on the host, with lo0 filtered). They are reported from the boundary guest, the host and, with `--owner-container`, one existing container of the owner's. A DNS failure stays a DNS FAIL; the IP and HTTPS lines beside it are the evidence for classifying it. |

## Run order on the day

D6-SEC v4 §C, including P0 and the P2 diff. Then `check-d11-host … --pre-install-snapshot P0 --owner-container …`,
which runs: V0c, V0d, V1, V2, V1b, V1c, V0, V0b, the capsules, V15, V2b, V3, V1c lo0, V3u, V3c, V4, V5, V6, V6b, V13,
V14, V7, V18, V8, V9, V11, V12, V11b, V16. Then the hand measurements. Then a reboot and V10 by hand. Record results
against N1–N8, with ICMP and DNS separately.

## Model-free evidence (not D-11)

| Fixture | Result |
|---|---|
| `check-host-boundary-effective-u7` (child placement over the measured S1b state) | 17/17 |
| `check-pf-enforce` (the Part 2 script over a stateful stand-in modelled on S1b, with pf's own table spelling) | 43/43 |
| `check-pf-attest-helper` (H7 child mode added) | 22/22 |
| earlier attestation fixtures (U3, U4, U6A, reviews, host-boundary) | unchanged, passing |
