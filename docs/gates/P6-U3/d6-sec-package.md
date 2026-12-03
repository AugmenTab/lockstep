# D6-SEC — host-enforced capsule network boundary: installation package for the owner's review

- Status: **READY_FOR_D6_SEC_APPROVAL** (preparation only). Nothing below was installed, created or loaded. No
  `sudo` was used. P6.10c, D-11 and Gate D stay open.
- Authority: `.local/plans/phase-06_update3.md` §5.5–§5.6. Supersedes the draft request in `docs/gates/P6.10/design.md` §7.
- Evidence: `host-measurements.md` (M1, M2, M2b, M7 measured 2026-11-16; M5 NOT_RUN), §M3 below.

## 1. Measured topology and threat model

| Guest traffic | Leaves the Mac as (measured) | Can a uid rule see it? |
|---|---|---|
| TCP to the host's own LAN address | `limactl hostagent` socket, UID of the user running `limactl`, route `lo0` (M1) | **yes**, if the hostagent runs as a dedicated uid |
| TCP to the internet | hostagent socket, same UID, via `en0` (M2) | yes |
| UDP (guest NTP) | hostagent socket, same UID (M2) | yes |
| DNS (guest resolver `192.168.5.2`) | answered inside the hostagent through the host's system resolver; no hostagent port-53 socket (M2) | **no** (it leaves as `mDNSResponder`) |
| ICMP echo to the host, a LAN device, the internet | hostagent's unprivileged `ICMP *:*` sockets (M2b) | **no** (`pf` matches `user` only for TCP/UDP) |
| IPv6 | the guest has no IPv6 route (link-local only) (M2) | n/a today; covered anyway |

The threat model of `docs/gates/P6.10/design.md` §1 (N1–N8) stands. What changes is the residual for ICMP and DNS (§7, §8).

## 2. Recommended mechanism: H1 confirmed for TCP/UDP

H1 is **feasible on the measured evidence**. Every guest TCP and UDP flow is a socket of the per-VM hostagent, owned by
the uid that started `limactl`. Running the Capsule Runtime's `limactl` as a dedicated, unprivileged macOS user and
blocking that uid's TCP/UDP to the host and to private ranges in `pf` therefore covers N1–N5 for TCP/UDP, including
listeners that start after the guest (N3): the rule is keyed on the destination.
H2 (vzNAT + bridge rule) is not needed and would need `socket_vmnet` (a host installation). H3–H5 stay rejected.

Not established by measurement: **M4**, that `pf`'s `user` match applies to locally-destined traffic on `lo0` and to
IPv6. It needs root and is part of the first, attended install (§11 V3, the negative control). If V3 fails, H1 is
contradicted, the install is rolled back (§14), and nothing else changes.

## 3. Exact root-owned configuration (not installed)

`/etc/pf.anchors/com.lockstep.capsule` (root:wheel 0644):

```pf
# Lockstep capsule boundary. Owner-installed; Lockstep never edits it. Matches only uid _lockstep_capsule.
table <lockstep_private> const { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, \
                                 172.16.0.0/12, 192.0.0.0/24, 192.168.0.0/16, 198.18.0.0/15, 224.0.0.0/4, \
                                 240.0.0.0/4, ::1/128, ::ffff:0:0/96, fc00::/7, fe80::/10, ff00::/8 }
block return out quick proto { tcp udp } from any to (self) user _lockstep_capsule
block return out quick proto { tcp udp } from any to <lockstep_private> user _lockstep_capsule
```

Changed from the P6.10a draft: no DNS pass rule. M2 shows guest DNS does not leave as the capsule uid, so the rule
would pass nothing and imply a control that does not exist. `(self)` is re-evaluated as interfaces change. `block
return` fails a connection at once.

`/etc/pf.conf`: Lockstep's filter anchor goes **before** Apple's `anchor "com.apple/*"` (R-U3-2). Then no other
anchor's `quick` rule can decide first, and the attestation's main-ruleset check (`anchor-bypassed`) covers
everything before it. `load anchor` goes with Apple's `load anchor` lines:

```
anchor "com.lockstep.capsule"
load anchor "com.lockstep.capsule" from "/etc/pf.anchors/com.lockstep.capsule"
```

`/Library/LaunchDaemons/com.lockstep.pf.plist` (root:wheel 0644). At boot, after the network is up:
`/sbin/pfctl -E -f /etc/pf.conf`.
Note: `-E` takes a reference on pf, so the owner's other pf users are unaffected. It never runs `-d`.

`/Library/LaunchDaemons/com.lockstep.pf-attest.plist` with `/usr/local/libexec/lockstep-pf-attest` (root:wheel
0755). Every 15 s it writes `/var/run/lockstep/pf-attestation` (root:wheel 0644, written atomically), containing:

```
lockstep-pf-attestation 1
written-at <unix seconds>
== info
<pfctl -s info>
== main-rules
<pfctl -s rules>
== anchor-rules
<pfctl -a com.lockstep.capsule -s rules>
== table lockstep_private
<pfctl -a com.lockstep.capsule -t lockstep_private -T show>
== interfaces
<pfctl -s Interfaces -v>
```

This read-only snapshot exists because of M7: the owner's user cannot open `/dev/pf`, so it cannot attest anything by
itself. The helper only reads (`-s`, `-T show`). It never takes arguments from Lockstep.

## 4. UID and filesystem ownership

- System user `_lockstep_capsule`: uid chosen below 500 and unused (e.g. 499), primary group `_lockstep_capsule`,
  shell `/usr/bin/false`, home `/var/empty`, hidden.
- New capsules' Capsule Runtime state (its `LIMA_HOME`, records, disks):
  `/Users/tab/personal/lockstep/.local/cvm-boundary` owned by `_lockstep_capsule:_lockstep_capsule` mode 0700.
  `host-boundary` already checks that the runtime state's owner is this uid (R-P6.10b-1).
- How the Supervisor (uid 501) starts `limactl` as that user: a sudoers drop-in
  `/etc/sudoers.d/lockstep-capsule` (root 0440, `visudo -c` checked):
  `tab ALL=(_lockstep_capsule) NOPASSWD: SETENV: /Users/tab/personal/lockstep/scripts/capsule-runtime`.
  **Owner decision D6-SEC-2:** the runtime script lives in a tree uid 501 can write. That is acceptable only because
  uid 501 is already the trust root (it is the owner). The guest cannot reach it (no mounts). The alternative is a
  root-owned copy installed per release.

## 5. Effective policy and packet paths

Guest → gvisor stack in the hostagent (uid 499) → host socket → `pf` out-rules → `lo0` (host addresses) or `en0`.
Evaluation order: `com.lockstep.capsule` first among the filter rules, then Apple's `com.apple/*` (R-U3-2). Whether
Apple's anchors hold any `pass … quick` rule is then irrelevant to the boundary. Its rules are `quick`, so a later rule cannot reopen them. Attestation (§11) checks for the
bypass this order allows: a `pass … quick` ahead of the anchor in the main ruleset, or `set skip on lo0`, would make
`lo0` traffic unfiltered.

## 6. IPv4 and IPv6

Both are covered by `(self)` (every interface address of both families) and by the table. The guest has no IPv6 route
today (M2), so IPv6 is defence in depth.

## 7. ICMP — measured finding and the owner's choice (D6-SEC-3)

Guest ICMP echo reaches the host, every LAN device and the internet through the hostagent's unprivileged ICMP sockets
(M2b). `pf` cannot scope ICMP by uid. Options:

- **(a) Host-wide rule:** `block out quick inet proto icmp from any to <lockstep_private> icmp-type echoreq` (and the
  ICMPv6 equivalent). It applies to every process, so the owner's own `ping` to LAN devices stops working too.
- **(b) Accept as a recorded residual (recommended):** ICMP gives reachability and echo payloads only. No TCP/UDP
  service is reachable. The worst case is a covert channel to a cooperating LAN host, or mapping which LAN addresses
  are alive.

## 8. DNS — exceptions and limits

Guest DNS is answered by the host's resolver; the boundary neither blocks nor attributes it. Residual: a guest can
**resolve** names the host can resolve (including LAN names), and can use DNS queries as a low-rate exfiltration
channel through the host's resolver. It cannot **connect** to what it resolves inside private ranges. Recorded,
not mitigated.

## 9. Effects on ordinary host services

None for any process except uid 499 (and, only with option 7a, everyone's ICMP echo to private ranges). Existing
capsules keep running as uid 501, unconstrained, and are attended-only until migrated (§12).

## 10. Persistence across reboot

The anchor is loaded by `/etc/pf.conf` through the `com.lockstep.pf` LaunchDaemon. A macOS update can rewrite
`/etc/pf.conf`; the attestation then reports `anchor-unreachable` (§11), and unattended runs refuse (fail closed).

## 11. Verification and negative controls (first install, attended; D-11 real)

| # | Command / action | Expected |
|---|---|---|
| V1 | `sudo pfctl -s info` | `Status: Enabled` |
| V2 | `sudo pfctl -a com.lockstep.capsule -s rules` | the two block rules, `user = 499` |
| V3 | Negative control: listener on `192.168.1.197:18321`; guest of a capsule **run as uid 501** connects | connects (before) |
| V3' | same from a capsule run as `_lockstep_capsule` | refused at once (`block return`) — proves M4 on `lo0` |
| V4 | listener started **after** the guest launched | refused |
| V5 | guest `sudo iptables -F`, `ip route` changes, raw sockets | still refused (the rule is on the host) |
| V6 | guest to `192.168.1.254:80`, `10.0.0.1`, `100.64.0.1` | refused |
| V7 | guest `apt-get update`, `curl https://…`, `docker pull` + `compose up` | work |
| V8 | the Supervisor's Git, PostgreSQL, control pane on `127.0.0.1` | unreachable (hostLoopback off + `(self)` + 127/8) |
| V9 | two boundary capsules: A → B's `192.168.5.x`, A → B's forwarded SSH port on `127.0.0.1` | refused (M5 then measured) |
| V10 | reboot; `sudo launchctl kickstart -k system/com.lockstep.pf-attest` | attestation passes again |
| V11 | `sudo pfctl -a com.lockstep.capsule -F rules` while a run is active | next attestation FAIL `anchor-absent`; the run halts at its next role boundary |
| V12 | `scripts/capsule-preflight --unattended` with V11 in force | `FAIL host-boundary`; unattended dispatch refuses |

## 12. Existing capsules

`brigid1` and `brigidv` are not touched, migrated or reprovisioned. They stay owned by uid 501 and are usable for
attended runs only (`host-boundary` WARN). Migration later is a separate, nondestructive copy
(`cp -c` APFS clone of the stopped VM directory into the boundary state, then `chown -R`), and needs its own approval.

## 13. Atomic installation expectations

The anchor file and the pf.conf line are written to temporary files, checked with `pfctl -n -f` (parse only), then
renamed into place. The LaunchDaemons are loaded last. If any step fails, §14 is run. Nothing half-installed is left
enabled.

## 14. Failure and rollback

1. `sudo launchctl bootout system/com.lockstep.pf-attest` and `system/com.lockstep.pf`.
2. Remove the two `pf.conf` lines (restore the saved copy `/etc/pf.conf.lockstep-backup`).
3. `sudo pfctl -f /etc/pf.conf` (reload Apple's set). Do **not** use `pfctl -d`.
4. Delete `/etc/pf.anchors/com.lockstep.capsule`, the two plists, `/usr/local/libexec/lockstep-pf-attest`,
   `/etc/sudoers.d/lockstep-capsule`.
5. `sudo dscl . -delete /Users/_lockstep_capsule` (and its group) only after the boundary capsules are destroyed.

## 15. Expected D-11 results

All of §11 as stated. D-11 passes only on the real host with the real rule; the model-free fixture checks
(`scripts/lib/check-host-boundary-effective`) do not pass D-11.

## 16. Remaining privileges and owner decisions

| Id | Decision |
|---|---|
| D6-SEC-1 | Authorize the install (§3, §4, §13), attended, with the V-series run immediately after |
| D6-SEC-2 | sudoers form: run the in-repo `capsule-runtime` as `_lockstep_capsule`, or a root-owned per-release copy |
| D6-SEC-3 | ICMP: (a) host-wide echo block, or (b) accepted residual (recommended) |
| D6-SEC-4 | DNS: accept the resolution/exfiltration residual (§8) |
| D6-SEC-5 | The root attestation snapshot helper (§3), which M7 makes necessary |
| D6-SEC-6 | Authorize M5 (a second disposable VM) during the install session |

## M3 — dedicated-user feasibility (review, nothing created)

From Lima's documented behaviour for `vmType: vz` with user-mode networking (and confirmed for the hostagent by M1):

- **Entitlements:** VZ needs `com.apple.security.virtualization` on the `limactl` binary; that is per-binary, not
  per-user. No root is needed to run a VZ VM.
- **`LIMA_HOME`:** must be writable only by the running user. Lima stores the VM's disks, its SSH key pair
  (`_config/user`) and the hostagent's sockets there. The Capsule Runtime already sets `LIMA_HOME` under its own
  state, so pointing it at a directory owned by `_lockstep_capsule` is enough.
- **Hostagent identity:** the hostagent is a child of `limactl start` and runs as that user (M1: uid 501 today).
  User-mode networking (gvisor in the hostagent) needs no root.
- **Guest SSH/control channel:** `limactl shell` uses the key in `LIMA_HOME/_config`, so every runtime operation
  (start, shell, stop) must run as `_lockstep_capsule`. That is the sudoers rule in §4.
- **Existing capsules:** their state is owned by uid 501. They cannot be shared with the new user without a copy and
  `chown`, which is §12, separately.
- **A nonprivileged-only mechanism:** none found. Creating the user and the sudoers rule needs root once.
