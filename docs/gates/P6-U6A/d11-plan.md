# D-11 — revised plan (Update 6A §6.3). Status: **BLOCKED** (no installation, no packet-level qualification authorized)

Basis: `P6-U5/d11-qualification.md` (V0–V15) and `scripts/lib/check-d11-host`. Update 6A changes the paths, adds V0d,
and specifies what the recommended mechanism (A′, if E-U6A-1 says A′-OK) adds. Nothing here was run on the host.

## Preserved mandatory tests (unchanged)

| Requirement (plan §6.3) | Test |
|---|---|
| Actual trusted execution under the boundary identity | V0c (installed release, sudo rule, no password, refusals by sudo), V2b (host agent uid), V15 (Supervisor → helper → sudo → installed runtime) |
| Host/private TCP/UDP negative controls | V3–V6 (host LAN address, gateway, private ranges, IPv6), V3c (an unconfined control capsule *does* reach: the rule is what blocks) |
| Listener appearing after guest launch | V7 |
| Guest-root resistance | V8 (guest root changes its routes/firewall; still blocked) |
| Two-capsule isolation | V9 (D6-SEC-6) |
| Development functionality | V12 (apt, Docker pull, Compose) |
| Effective enforcement attestation | V0, V0b (snapshot agrees with pfctl) |
| Policy-loss refusal | V11 (drift fault → refusal; states killed on restore) |
| Reboot persistence | V10 (by hand) |
| DNS / ICMP measured against D6-SEC-3/-4 | V13, V14 |

## Update 6A changes (built in `check-d11-host`)

- Arguments: `--boundary-state /Users/Shared/lockstep/cvm-boundary --exchange /Users/Shared/lockstep/cvm-exchange`.
- **V0d** the state and exchange are the shared tree's; `install-boundary-dirs --check` exact as the owner; the rule's
  command-scoped `Defaults!` line is installed (read with the owner's sudo; the file is 0440).

## Additions required for A′ (specified; built only after A′-OK)

| New | What it must show |
|---|---|
| V1b placement | the main ruleset is byte-identical to the pre-install snapshot (no reload happened); `com.apple`'s children list `100.lockstep` first; the child's rule *Evaluations* rise during V3 |
| V1c loopback | `lo0` is not `(skip)`; V3 (host's own LAN address) is blocked **on lo0** — the case M1 measured as unprotected |
| V16 preservation | InternetSharing's `com.apple.internet-sharing` references and `network_isolation` rules/tables equal the pre-install snapshot (after Part 2 and again after V10); the owner's other VMs reach each other/host exactly as before (owner's check list) |
| V10 reboot | after reboot, before the LaunchDaemon re-applies: the attestation refuses (`anchor-unreachable` or `interface-skipped`) — fail-closed; after: V1b, V1c, V16 again |
| V11b re-skip | if E-U6A-1 found an actor that re-skips lo0: trigger it (if it can be triggered safely) and show refusal within one snapshot interval |

The model-free fixtures (`check-host-boundary-effective-u6a`, `check-capsule-boundary`, `check-sudoers-env`) do **not**
pass D-11. D-11 remains **BLOCKED** until E-U6A-1, the attestation extension, the installation and the attended run
are each separately authorized.
