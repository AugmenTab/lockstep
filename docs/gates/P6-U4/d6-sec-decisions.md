# D6-SEC — decisions and installation package (Update 4 §5)

- Status: **READY FOR THE OWNER'S DECISION.** Nothing below was installed, created, loaded or run with privilege.
- Supersedes for decision purposes: `P6-U3/d6-sec-package.md` §16 (the six decisions keep their IDs and questions;
  only the evidence and the package are updated). Its §1–§15 remain the design; changes are listed in §B.
- Evidence: `P6-U3/host-measurements.md` (M1, M2, M2b, M7 measured; M5 not run); `contract.md` §U4-B (attestation);
  `review.md` (R-U4-B).

## A. The six decisions

### D6-SEC-1 — authorize the installation, attended, with the V-series immediately after

| | |
|---|---|
| Operation | §C below, steps 0–9, run by the owner in one attended session, then `check-d11-host` (D-11) |
| Alternatives | (a) install now; (b) defer (unattended capsule execution stays impossible: the attestation fails closed, `snapshot-missing`); (c) a different mechanism (H2 vzNAT + `socket_vmnet`, a host software installation) |
| **Recommendation** | **(a)**, together with D6-SEC-2 (b), -3, -4, -5 (yes), -6 (yes) |
| Evidence | M1/M2: every guest TCP/UDP flow is a hostagent socket under the uid running `limactl`, and guest→host-LAN goes over `lo0`; M7: unprivileged pf inspection impossible; U4 attestation qualified on fixtures |
| Operational impact | One system user and group; one anchor file; two lines in `/etc/pf.conf`; two LaunchDaemons; one root helper; one sudoers drop-in. No effect on other processes' TCP/UDP. New boundary capsules live under a new state directory owned by the boundary user. |
| Security limitations | ICMP and DNS residuals (D6-SEC-3, -4); detection window one execution boundary; M4 (that `user` matching applies on `lo0` and IPv6) is proven only by V3/V3c; R-U4-10/-11 measured at D-11 |
| Rollback | §D (complete; restores Apple's pf set without `pfctl -d`) |
| Privilege | **Owner's `sudo`**, attended; macOS may prompt for the admin password |

### D6-SEC-2 — how the Supervisor runs the Capsule Runtime as `_lockstep_capsule`

| | |
|---|---|
| Question | sudoers form: (a) the in-repo `scripts/capsule-runtime` (a tree uid 501 can write), or (b) a root-owned copy installed per release |
| **Recommendation** | **(b)** `/usr/local/libexec/lockstep/capsule-runtime` (+ its `capsule/` templates and `guest-exec`), root:wheel 0755, reinstalled by the owner per release. Reason: with (a), anything running as uid 501 can edit the script that sudo runs as the boundary user and so choose the guest's network identity; with (b) the boundary user's program is root-controlled. (a) remains acceptable only because uid 501 is the owner and already the trust root; it is simpler. |
| Operational impact | (b): one extra install step per Lockstep release that changes the runtime or templates |
| Limitation | Either way the hostagent runs as `_lockstep_capsule`; neither confines the owner's own processes |
| **Engineering still required (E-U4-1)** | The Supervisor's capsule helper (`scripts/capsule/helper-capsule.sh`) invokes the runtime directly as uid 501. For unattended boundary use it must invoke it as `sudo -n -u _lockstep_capsule <runtime>` when the capsule config names a boundary user. Not built in Update 4. Until it is, unattended runs refuse (`host-boundary` `runtime-user-wrong`) — fail closed. D-11 itself is unaffected (its script uses the sudo wrapper). |
| Rollback | remove the sudoers drop-in (and the copy for (b)) |

### D6-SEC-3 — ICMP

| | |
|---|---|
| Measured (M2b) | Guest ICMP echo reaches the host (6/6), the LAN gateway (4/4) and the internet (6/6) through the hostagent's unprivileged ICMP sockets; pf cannot scope ICMP by uid |
| Alternatives | (a) host-wide `block out quick inet proto icmp to <lockstep_private> icmp-type echoreq` (+ ICMPv6 echo to ULA/link-local/multicast) — affects **every** process, the owner's own `ping` to LAN devices stops; (b) accept as a recorded residual; (c) disable ICMP relay in Lima (no supported setting found) |
| **Recommendation** | **(b)**, recorded explicitly as an open part of **N4** ("reach other LAN devices"): ICMP gives reachability (which LAN addresses are alive) and an echo-payload covert channel to a cooperating LAN host; it cannot open any TCP/UDP service (N1–N4 services). If the owner considers liveness mapping unacceptable, (a) is the smallest supported alternative. **TCP/UDP filtering is not complete network isolation.** |
| D-11 | V14 measures it against the chosen policy (`--icmp-policy residual|block`) |

### D6-SEC-4 — DNS

| | |
|---|---|
| Measured (M2) | Guest DNS (resolver 192.168.5.2) is answered inside the hostagent through the **host's system resolver**; the upstream query leaves as `mDNSResponder`, not the capsule uid; no per-capsule control is possible with a `user` rule |
| Exposure | A guest can **resolve** any name the host can (including LAN/mDNS/VPN names), and can use DNS as a low-rate exfiltration channel through the host's resolver. It cannot **connect** to a private address it resolves (that connection is TCP/UDP from the hostagent: blocked). The U2 draft's "pass DNS to the resolvers" rule is dropped (it would pass nothing). |
| Alternatives | (a) accept the residual; (b) `hostResolver.enabled: false` in the template plus a guest resolver pointed at a public DNS (guest UDP/TCP 53 to a public address then leaves as the capsule uid, and private-name resolution through the host stops) — a template change, so a new version `v3` and a new qualification |
| **Recommendation** | **(a) now, (b) as the next increment** if private-name disclosure matters: it is the smallest supported change that moves DNS under the same uid rule. Not done here (template change outside this authority). |
| D-11 | V13 (public names resolve; what the host's own name gives is measured) |

### D6-SEC-5 — the root attestation snapshot helper

| | |
|---|---|
| Operation | Install `scripts/capsule/pf-attest-helper` as `/usr/local/libexec/lockstep-pf-attest` (root:wheel 0755) and the LaunchDaemon `com.lockstep.pf-attest` (every 15 s) writing `/var/run/lockstep/pf-attestation` (root:wheel 0644; directory root 0755) |
| Why | M7: the owner's user cannot read pf; without it unattended work can never pass (it fails closed) |
| Properties | Reads only (`-s …`, `-T show`; checked statically and by a stand-in, H5); takes no input from Lockstep; fixed `PATH`; refuses an output directory others can write or a link (R-U4-5); one atomic write after a size check (R-U4-6); records unreadable reads and ruleset changes during the read (R-U4-7); flattens every earlier filter anchor and every translation anchor (A-U3-2) |
| Limitation | A snapshot every 15 s, checked at each execution boundary: **not** continuous enforcement monitoring |
| **Recommendation** | **Yes** |
| Rollback | §D steps 1, 4 |

### D6-SEC-6 — M5 (capsule-to-capsule) during the install session

| | |
|---|---|
| Operation | Two disposable boundary capsules `d11a`, `d11b` (D-11 V9): A → B's user-network address and B's forwarded SSH port on 127.0.0.1 |
| **Recommendation** | **Yes** (it closes N5's measurement; both destroyed after) |
| Cost | ~2 × (boot + 4 GiB RAM) for ~15 minutes; the image is already cached after the first |

## B. Changes from the U3 package (§3–§4), and why

1. **Snapshot format** (§3): `main-rules` = `pfctl -s nat` then `pfctl -s rules`; plus `== anchor-contents NAME`
   (each filter anchor before Lockstep's, flattened) and `== nat-contents NAME` (each translation anchor); `== unreadable
   …` for any failed read. The helper is now a repository file (`scripts/capsule/pf-attest-helper`), not prose.
2. **Boundary user's home** (§4 said `/var/empty`): Lima keeps its download cache and per-user config under `$HOME`;
   a non-writable home would fail at first download. Proposed: home
   `/Users/tab/personal/lockstep/.local/cvm-boundary/home` (owned by the user, 0700). **This widens §4 slightly; it is
   the owner's to accept** (alternative: pass `HOME` through the sudoers `SETENV` on each call).
3. **Traversal precondition:** uid 499 must be able to traverse to the runtime and its state. The install checks it
   (§C step 6) instead of assuming macOS home-directory modes.

## C. Installation (attended; the owner runs each line; nothing here was run)

```sh
# 0. Preconditions and backups
dscl . -list /Users UniqueID | awk '$2 == 499'          # must print nothing (choose another uid otherwise)
dscl . -list /Groups PrimaryGroupID | awk '$2 == 499'   # must print nothing
sudo cp -p /etc/pf.conf /etc/pf.conf.lockstep-backup
sudo pfctl -s info | head -n 1                          # record pf's state before

# 1. The boundary user and group (hidden, no shell)
sudo dscl . -create /Groups/_lockstep_capsule PrimaryGroupID 499
sudo dscl . -create /Users/_lockstep_capsule
sudo dscl . -create /Users/_lockstep_capsule UniqueID 499
sudo dscl . -create /Users/_lockstep_capsule PrimaryGroupID 499
sudo dscl . -create /Users/_lockstep_capsule UserShell /usr/bin/false
sudo dscl . -create /Users/_lockstep_capsule NFSHomeDirectory /Users/tab/personal/lockstep/.local/cvm-boundary/home
sudo dscl . -create /Users/_lockstep_capsule IsHidden 1

# 2. The anchor (D6-SEC §3 rules, unchanged), parse-checked before anything loads it
sudo install -o root -g wheel -m 0644 docs/gates/P6-U4/files/com.lockstep.capsule /etc/pf.anchors/com.lockstep.capsule
sudo pfctl -n -a com.lockstep.capsule -f /etc/pf.anchors/com.lockstep.capsule

# 3. /etc/pf.conf: the owner inserts, BEFORE Apple's `anchor "com.apple/*"` line:
#      anchor "com.lockstep.capsule"
#    and, with Apple's `load anchor` line:
#      load anchor "com.lockstep.capsule" from "/etc/pf.anchors/com.lockstep.capsule"
sudo pfctl -n -f /etc/pf.conf                            # parse only
diff /etc/pf.conf.lockstep-backup /etc/pf.conf          # exactly two added lines

# 4. The root snapshot helper (D6-SEC-5)
sudo install -o root -g wheel -m 0755 scripts/capsule/pf-attest-helper /usr/local/libexec/lockstep-pf-attest

# 5. LaunchDaemons (files in docs/gates/P6-U4/files/), loaded last
sudo install -o root -g wheel -m 0644 docs/gates/P6-U4/files/com.lockstep.pf.plist /Library/LaunchDaemons/
sudo install -o root -g wheel -m 0644 docs/gates/P6-U4/files/com.lockstep.pf-attest.plist /Library/LaunchDaemons/
sudo launchctl bootstrap system /Library/LaunchDaemons/com.lockstep.pf.plist
sudo launchctl bootstrap system /Library/LaunchDaemons/com.lockstep.pf-attest.plist

# 6. The boundary capsules' state, and the runtime as that user (D6-SEC-2 b shown)
sudo install -d -o _lockstep_capsule -g _lockstep_capsule -m 0700 /Users/tab/personal/lockstep/.local/cvm-boundary
sudo install -d -o _lockstep_capsule -g _lockstep_capsule -m 0700 /Users/tab/personal/lockstep/.local/cvm-boundary/home
sudo install -d -o root -g wheel -m 0755 /usr/local/libexec/lockstep /usr/local/libexec/lockstep/capsule
sudo install -o root -g wheel -m 0755 scripts/capsule-runtime /usr/local/libexec/lockstep/capsule-runtime
sudo install -o root -g wheel -m 0644 scripts/capsule/lima-capsule.yaml scripts/capsule/lima-capsule-images-v1.yaml /usr/local/libexec/lockstep/capsule/
sudo install -o root -g wheel -m 0755 scripts/capsule/guest-exec /usr/local/libexec/lockstep/capsule/
sudo -u _lockstep_capsule test -w /Users/tab/personal/lockstep/.local/cvm-boundary && echo traversal-ok

# 7. sudoers (validated before it takes effect)
sudo install -o root -g wheel -m 0440 docs/gates/P6-U4/files/lockstep-capsule.sudoers /etc/sudoers.d/lockstep-capsule
sudo visudo -cf /etc/sudoers.d/lockstep-capsule

# 8. The owner's expectation record (read by both attestations)
sudo pfctl -a com.lockstep.capsule -s rules | shasum -a 256      # the rules-sha256 to record
#    write HELPER_STATE/capsule/host-boundary (mode 0600):
#      lockstep-host-boundary 1 / anchor com.lockstep.capsule / capsule-user _lockstep_capsule / rules-sha256 <digest>
scripts/capsule/host-boundary-effective --helper-state HELPER_STATE --unattended   # expect PASS within 15 s

# 9. D-11 (D6-SEC-6 included)
scripts/lib/check-d11-host --attended --boundary-state /Users/tab/personal/lockstep/.local/cvm-boundary \
  --helper-state HELPER_STATE --lan-address 192.168.1.197 --gateway 192.168.1.254 --icmp-policy residual \
  --control-state /Users/tab/personal/lockstep/.local/d11-control
```

The three files under `docs/gates/P6-U4/files/` are the exact contents to install. Atomicity: every file is
parse-checked before it is loaded; the LaunchDaemons are loaded last; on any failure run §D.

Effects on existing host services: none for any process but uid 499 (and, only with D6-SEC-3 (a), every process's
ICMP echo to private ranges). `pfctl -E` takes an enable reference; nothing runs `pfctl -d`. Apple's own anchors are
unchanged and still evaluated after Lockstep's. Existing capsules (`brigid1`, `brigidv`) keep running as uid 501,
attended only (`host-boundary` WARN); their migration is a separate approval (U3 §12).

## D. Rollback

```sh
sudo launchctl bootout system/com.lockstep.pf-attest
sudo launchctl bootout system/com.lockstep.pf
sudo cp -p /etc/pf.conf.lockstep-backup /etc/pf.conf
sudo pfctl -f /etc/pf.conf                     # Apple's set again; never pfctl -d
sudo rm -f /etc/pf.anchors/com.lockstep.capsule /Library/LaunchDaemons/com.lockstep.pf.plist \
  /Library/LaunchDaemons/com.lockstep.pf-attest.plist /usr/local/libexec/lockstep-pf-attest /etc/sudoers.d/lockstep-capsule
sudo rm -rf /usr/local/libexec/lockstep /var/run/lockstep
# only after every boundary capsule is destroyed with the runtime:
sudo dscl . -delete /Users/_lockstep_capsule
sudo dscl . -delete /Groups/_lockstep_capsule
```

## E. Technical dispositions (§5.2)

| Area | Disposition |
|---|---|
| Host TCP/UDP | `(self)` (every host address of both families, re-evaluated) and `<lockstep_private>` blocked for uid 499, `block return` (immediate). N1–N3 satisfied **if** V3/V3c/V4/V5 pass. |
| ICMP | Residual (D6-SEC-3); N4 not fully satisfied for ICMP reachability. |
| DNS | Residual (D6-SEC-4): resolution and low-rate exfiltration through the host resolver; no connection to private results. |
| IPv6 | Guest has link-local only and no IPv6 route (M2); covered anyway by `(self)` and `::1`, `fc00::/7`, `fe80::/10`, `ff00::/8`, `::ffff:0:0/96` in the table. The attestation requires `::1`, `fc00::/7`, `fe80::/10` (R-U4-10). D-11 V6b measures routes and the host's IPv6 address. |
| Host-local (`lo0`) | Guest→host-LAN traffic is local over `lo0` (M1): any `(skip)` interface refuses; Lockstep's anchor first; earlier and translation anchors inspected (A-U3-2). Measured by V3/V3c only after install. |
| Cross-capsule (M5, N5) | **Unqualified** until V9 (D6-SEC-6). |
| Existing pf states | Killed for private ranges after a restore (V11; R-U4-9). |
| N1–N8 | **Not marked satisfied.** N1–N3 and N6–N8 pend D-11; N4 has the ICMP/DNS residuals; N5 pends V9. |
