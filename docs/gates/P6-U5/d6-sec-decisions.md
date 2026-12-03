# D6-SEC — decisions and installation package, version 2 (Update 5 §6)

- Status: **READY FOR THE OWNER'S DECISION. Nothing below was installed, created, loaded or run with privilege on
  this Mac.** The installer and the whole invocation chain were run only inside the disposable Linux dev container
  (`scripts/lib/check-capsule-boundary`, 99/99), which proves Lockstep's side, not macOS enforcement (that is D-11).
- Supersedes `P6-U4/d6-sec-decisions.md` for decision purposes. The six decision IDs and questions are unchanged;
  D6-SEC-2 now names the qualified layout and E-U4-1 is built. Files: `docs/gates/P6-U5/files/` (the anchor and the two
  LaunchDaemons are byte-identical to U4's; the sudoers line is new).
- Qualified source: the Update 5 engineering commit named in the return packet. Install from a clean checkout of it.

## A. The six decisions

### D6-SEC-1 — authorize the installation, attended, followed at once by D-11

| | |
|---|---|
| Operation | §C, one attended session, then `check-d11-host` (§C step 13) |
| **Recommendation** | **Install (a)**, with D6-SEC-2 (b), -3, -4, -5 yes, -6 yes. Every software precondition is now built and qualified model-free (E-U4-1, the installed layout, the attestation binding). |
| Alternatives | (b) defer: unattended capsule execution stays impossible (fail closed); (c) another mechanism (vzNAT + socket_vmnet) |
| Privilege | the owner's `sudo`, attended; macOS will ask for the admin password |
| New in v2 | the owner's account joins the boundary user's group, then **logs out and in** (so the Lockstep service, the helper and Docker Desktop all have the group); the runtime is installed with `install-runtime`, not `install` |

### D6-SEC-2 — how the Supervisor runs the Capsule Runtime as `_lockstep_capsule`

| | |
|---|---|
| **Recommendation** | **(b) the root-owned installed release**, exactly the layout qualified in U5-C (§B) |
| Why not (a) | anything the owner's uid runs could edit a repository script that sudo then runs as the boundary user |
| Built (E-U4-1) | a version 2 capsule configuration selects boundary-user execution; the helper's only runtime call is `/usr/bin/sudo -n -H -u _lockstep_capsule -- /usr/local/libexec/lockstep/scripts/capsule-runtime --state STATE OP ARGS`; no fallback to the owner's uid; refused at start and at every run when the user, group, release, state, host-boundary record or a host agent's uid is wrong |
| sudoers | `tab ALL=(_lockstep_capsule) NOPASSWD: /usr/local/libexec/lockstep/scripts/capsule-runtime --state /Users/tab/personal/lockstep/.local/cvm-boundary *` — argument-pinned to the one state; **no SETENV** (U4's draft had it; removed); plus `Defaults!<runtime> env_reset, !setenv, secure_path=…` so the caller's PATH never reaches it (macOS sets no `secure_path`) |
| Operational impact | one `install-runtime` per Lockstep release that changes the runtime or its templates, with the service stopped |
| Limitation | the runtime calls Homebrew's `limactl` (`/opt/homebrew/bin`, owner-writable): the owner remains the trust root for Lima itself |

### D6-SEC-3 — ICMP (separate decision; not taken on your behalf)

| Aspect | What the boundary does |
|---|---|
| TCP/UDP service protection | guest TCP/UDP to the host's own addresses and every private range is blocked for the boundary uid (`block return`) — **if** D-11 V3–V6 pass |
| ICMP reachability | **not blocked**: guest `ping` reaches the host, the LAN gateway and the internet (M2b: 6/6, 4/4, 6/6) through the host agent's unprivileged ICMP sockets; pf cannot scope ICMP by uid |
| Information disclosure | which LAN and private addresses are alive (liveness map), round-trip times |
| Covert channel | the echo payload to a cooperating LAN host; low bandwidth; cannot open a service |
| Host-wide alternative (a) | `block out quick inet proto icmp to <lockstep_private> icmp-type echoreq` (+ ICMPv6 echo to ULA/link-local/multicast) affects **every process on the Mac**: the owner's own `ping` to LAN devices, some network diagnostics and printer/IoT discovery that uses ICMP |
| Options | (a) host-wide block; (b) accept as a recorded residual (N4 stays partly unmet for ICMP) |
| Recommendation | (b), with the residual written into the Gate D record; choose (a) if liveness mapping of the LAN is unacceptable |
| D-11 | V14 `--icmp-policy block|residual` measures against the choice |

### D6-SEC-4 — DNS (separate decision; not taken on your behalf)

| | |
|---|---|
| Measured | guest DNS (192.168.5.2) is answered by Lima's host agent through the Mac's system resolver; the upstream query leaves as `mDNSResponder`, not the capsule uid, so no uid rule applies |
| Exposure | the guest can resolve every name the Mac can (LAN, mDNS, VPN names) and use DNS as a low-rate exfiltration channel; it cannot connect to a private address it resolves (that is TCP/UDP: blocked) |
| (a) accept | a recorded residual |
| (b) public resolver | template version **v3**: `hostResolver.enabled: false` and the guest pointed at a public resolver, so guest DNS leaves as the capsule uid (public allowed, private blocked) and host-private names stop resolving. Requires: a new template version in `capsule-runtime` (v3 renders today's settings with the resolver change; v1/v2 capsules unchanged), `check-capsule-template` cases (v3 renders, v2 untouched, unknown refused), a real boot (apt, Docker pulls, Compose), D-11 V13 expecting no host-private names. Not built. |
| Recommendation | (a) now; (b) as the next increment if private-name disclosure matters |

### D6-SEC-5 — the root attestation snapshot helper

Unchanged from U4 (§A.5 there): `scripts/capsule/pf-attest-helper` installed as `/usr/local/libexec/lockstep-pf-attest`
(root 0755), LaunchDaemon `com.lockstep.pf-attest` every 15 s, writing `/var/run/lockstep/pf-attestation` atomically
after a size check; read-only pfctl calls; no input from Lockstep; refuses a writable or linked output directory;
flattens earlier and translation anchors. **Recommendation: yes.** Detection window: one execution boundary.

### D6-SEC-6 — the two-capsule test during D-11

**Yes, mandatory.** V9 (A cannot reach B's address or forwarded SSH port). A single-capsule pass is insufficient.

## B. The qualified installed layout (U5-C)

```text
/usr/local/libexec/lockstep/                    root 0755
  release-manifest                              root 0444   lockstep-capsule-runtime-release 1 / release ID /
                                                            execution-user _lockstep_capsule / file PATH SHA256 ×4
  scripts/                                      root 0755
    capsule-runtime                             root 0755   the source, interpreter line #!/bin/bash
    capsule/                                    root 0755
      guest-exec                                root 0755
      lima-capsule.yaml                         root 0644
      lima-capsule-images-v1.yaml               root 0644
/usr/local/libexec/lockstep.previous/           the release before (rollback)
```

The runtime keeps resolving resources from `$root/scripts/capsule/` as in the repository; beside a manifest it
verifies, before anything else: the manifest root-owned and well-formed; itself started by its own absolute path,
not through a link; every directory up to `/` root-owned and not group/other-writable; every listed file present,
regular, root-owned, not writable by others, with its digest; no unlisted file; never as root; only as the
execution user. Each resource is re-checked right before use, with the manifest's digest at start (so releases
never mix within a call). It pins `PATH` to the system's directories before running any tool (Lima's directories
last), then `umask 027`: state `0750`/`0640`, Lima's own directory `0700`. The helper separately checks the path
chain and that the manifest's digest is the configured `runtime-release`. One operation exists only in an installed
release: `export RUN-DIR stdout|stderr|output|tree`, a stream of what the runtime itself wrote in that run's
`.capsule-out` (regular files it owns with one link).

## C. Installation (attended; the owner runs each line; nothing here was run)

```sh
cd /Users/tab/personal/lockstep && git status --porcelain && git rev-parse HEAD   # clean, the qualified commit
# 0. Preconditions
scripts/service stop                                    # the Lockstep service and its helper (no capsule runs)
UID_B=$(dscl . -list /Users UniqueID | awk '{u[$2]=1} END {for (i = 401; i < 500; i++) if (!u[i]) {print i; exit}}')
dscl . -list /Groups PrimaryGroupID | awk -v g="$UID_B" '$2 == g'   # must print nothing; else choose another id
echo "boundary uid/gid: $UID_B"                         # keep it in the install record
sudo cp -p /etc/pf.conf /etc/pf.conf.lockstep-backup
sudo pfctl -s info | head -n 1

# 1. The boundary user and its group (hidden, no shell); the home is the boundary user's own (§E)
sudo dscl . -create /Groups/_lockstep_capsule PrimaryGroupID "$UID_B"
sudo dscl . -create /Users/_lockstep_capsule
sudo dscl . -create /Users/_lockstep_capsule UniqueID "$UID_B"
sudo dscl . -create /Users/_lockstep_capsule PrimaryGroupID "$UID_B"
sudo dscl . -create /Users/_lockstep_capsule UserShell /usr/bin/false
sudo dscl . -create /Users/_lockstep_capsule NFSHomeDirectory /Users/tab/personal/lockstep/.local/cvm-boundary-home
sudo dscl . -create /Users/_lockstep_capsule IsHidden 1

# 2. The owner joins the group (the exchange and the state are shared through it), then LOG OUT AND IN
sudo dseditgroup -o edit -a tab -t user _lockstep_capsule
#    after logging in again: id -Gn | tr ' ' '\n' | grep -x _lockstep_capsule     (must print it)

# 3. The anchor (unchanged), parse-checked
sudo install -o root -g wheel -m 0644 docs/gates/P6-U5/files/com.lockstep.capsule /etc/pf.anchors/com.lockstep.capsule
sudo pfctl -n -a com.lockstep.capsule -f /etc/pf.anchors/com.lockstep.capsule

# 4. /etc/pf.conf: before Apple's `anchor "com.apple/*"` add   anchor "com.lockstep.capsule"
#    and with the load lines add   load anchor "com.lockstep.capsule" from "/etc/pf.anchors/com.lockstep.capsule"
sudo pfctl -n -f /etc/pf.conf
diff /etc/pf.conf.lockstep-backup /etc/pf.conf          # exactly two added lines

# 5. The root snapshot helper (D6-SEC-5) and 6. the LaunchDaemons, loaded last
sudo install -o root -g wheel -m 0755 scripts/capsule/pf-attest-helper /usr/local/libexec/lockstep-pf-attest
sudo install -o root -g wheel -m 0644 docs/gates/P6-U5/files/com.lockstep.pf.plist /Library/LaunchDaemons/
sudo install -o root -g wheel -m 0644 docs/gates/P6-U5/files/com.lockstep.pf-attest.plist /Library/LaunchDaemons/
sudo launchctl bootstrap system /Library/LaunchDaemons/com.lockstep.pf.plist
sudo launchctl bootstrap system /Library/LaunchDaemons/com.lockstep.pf-attest.plist

# 7. The boundary state (the user's; its group, the owner's too, may read, never write; nothing for others), its home
#    (the user's only), and the run exchange (the OWNER's; the boundary user's group may read, never write)
sudo install -d -o _lockstep_capsule -g _lockstep_capsule -m 0750 /Users/tab/personal/lockstep/.local/cvm-boundary
sudo install -d -o _lockstep_capsule -g _lockstep_capsule -m 0700 /Users/tab/personal/lockstep/.local/cvm-boundary-home
sudo install -d -o tab -g _lockstep_capsule -m 0750 /Users/tab/personal/lockstep/.local/cvm-exchange
sudo -u _lockstep_capsule test -w /Users/tab/personal/lockstep/.local/cvm-boundary && echo traversal-ok
sudo -u _lockstep_capsule test -x /opt/homebrew/bin/limactl && echo limactl-ok

# 8. The runtime release (prints the runtime-release digest: keep it)
sudo scripts/capsule/install-runtime --source /Users/tab/personal/lockstep --release "$(git rev-parse --short HEAD)" --user _lockstep_capsule

# 9. sudoers, validated before it counts
sudo install -o root -g wheel -m 0440 docs/gates/P6-U5/files/lockstep-capsule.sudoers /etc/sudoers.d/lockstep-capsule
sudo visudo -cf /etc/sudoers.d/lockstep-capsule

# 10. The rule works without a password and runs only the installed runtime on the one state
sudo -k
sudo -n -H -u _lockstep_capsule -- /usr/local/libexec/lockstep/scripts/capsule-runtime --state /Users/tab/personal/lockstep/.local/cvm-boundary inspect none-yet d11-qual
#    expect: capsule-runtime 1 inspect refused reason=capsule-unknown

# 11. The expectation record, in the helper state dedicated to D-11 (and later in the Caesura helper state)
sudo pfctl -a com.lockstep.capsule -s rules | shasum -a 256          # the rules-sha256
mkdir -m 700 -p /Users/tab/personal/lockstep/.local/d11-helper/capsule
#    write .local/d11-helper/capsule/host-boundary (mode 0600):
#      lockstep-host-boundary 1 / anchor com.lockstep.capsule / capsule-user _lockstep_capsule / rules-sha256 <digest>

# 12. The policy attests (no capsule configuration there yet, so this is pf's part)
scripts/capsule/host-boundary-effective --helper-state /Users/tab/personal/lockstep/.local/d11-helper --unattended

# 13. D-11 (D6-SEC-6 included; it writes the version 2 configuration and starts the real helper itself)
scripts/lib/check-d11-host --attended --release <runtime-release from step 8> --exchange /Users/tab/personal/lockstep/.local/cvm-exchange \
  --boundary-state /Users/tab/personal/lockstep/.local/cvm-boundary --helper-state /Users/tab/personal/lockstep/.local/d11-helper \
  --lan-address 192.168.1.197 --gateway 192.168.1.254 --icmp-policy residual|block \
  --control-state /Users/tab/personal/lockstep/.local/d11-control
```

A version 2 capsule configuration (for D-11 written by the script; for Caesura by the owner):

```text
lockstep-capsule 2
runtime-state /Users/tab/personal/lockstep/.local/cvm-boundary
capsule NAME
project NAME
verify-capsule NAME
lockstep-project UUID
execution boundary-user
boundary-user _lockstep_capsule
runtime /usr/local/libexec/lockstep/scripts/capsule-runtime
runtime-release sha256:<step 8>
host-boundary-rules sha256:<step 11>
exchange /Users/tab/personal/lockstep/.local/cvm-exchange
```

How the two users share without trusting each other (after the Update 5 security review, R-U5-B1..B4): the owner's
helper never opens, writes, changes or copies a path the boundary user can write. It reads the runtime's records and
channel through the group (read-only); it hands a run over in its own exchange (`0750`: the boundary user reads,
cannot add, rename or replace); the runtime writes only into that run's `.capsule-out` (the owner's, `2770`); and every
result comes back as a stream on `sudo`'s standard output that the runtime reads itself (`export`), which the helper
checks again (regular files and directories only) before extracting it privately. A cancel is a directory the helper
makes (never written through a link).

## D. Rollback (nondestructive; `brigid1`, `brigidv` and `.local/cvm` are never touched)

```sh
scripts/service stop
sudo launchctl bootout system/com.lockstep.pf-attest
sudo launchctl bootout system/com.lockstep.pf
sudo cp -p /etc/pf.conf.lockstep-backup /etc/pf.conf
sudo pfctl -f /etc/pf.conf                       # Apple's set again; never pfctl -d
sudo rm -f /etc/sudoers.d/lockstep-capsule /etc/pf.anchors/com.lockstep.capsule /usr/local/libexec/lockstep-pf-attest \
  /Library/LaunchDaemons/com.lockstep.pf.plist /Library/LaunchDaemons/com.lockstep.pf-attest.plist
sudo rm -rf /var/run/lockstep
# the runtime: back to the previous release (install-runtime --rollback --user _lockstep_capsule), or remove it:
sudo rm -rf /usr/local/libexec/lockstep /usr/local/libexec/lockstep.previous /usr/local/libexec/lockstep.staging
sudo dseditgroup -o edit -d tab -t user _lockstep_capsule
# only after every boundary capsule is destroyed (sudo -n -H -u _lockstep_capsule -- RUNTIME --state ... destroy):
sudo rm -rf /Users/tab/personal/lockstep/.local/cvm-boundary /Users/tab/personal/lockstep/.local/cvm-boundary-home
rm -rf /Users/tab/personal/lockstep/.local/cvm-exchange
sudo dscl . -delete /Users/_lockstep_capsule
sudo dscl . -delete /Groups/_lockstep_capsule
```

A release update (later Lockstep versions): service stopped, then step 8 again; `install-runtime` refuses while any
process of the boundary user runs, keeps the old release as `.previous`, and `--rollback` swaps it back.

## E. Dispositions

| Area | Disposition |
|---|---|
| 1 Root-owned files | anchor, pf.conf (two lines), snapshot helper, two LaunchDaemons, sudoers, the runtime release |
| 2 Runtime layout | §B (qualified: I1–I2, C1–C12) |
| 3 Account and home | `_lockstep_capsule`, uid/gid chosen at install (401–499, first free), hidden, `/usr/bin/false`. **Home (owner's decision):** a writable private home is needed because Lima keeps its image cache (`~/Library/Caches/lima`, ~600 MB per image) and per-user settings there; it holds nothing of the owner's. Proposed `.local/cvm-boundary-home` (0700, the user's), outside the group-shared state. Alternative: `/var/empty` with `HOME` set per call (needs sudoers `SETENV`, rejected). |
| 4 sudoers | §A D6-SEC-2: argument-pinned, no SETENV, `-n` only |
| 5 Firewall order | Lockstep's anchor before Apple's; earlier and translation anchors inspected; no skipped interface |
| 6 Attestation | D6-SEC-5; plus (U5) the execution binding: a version 2 configuration, same user and policy, the trusted release, the state's owner, every host agent's uid, the helper's announcement |
| 7 IPv4 / IPv6 / DNS / ICMP | TCP/UDP both families blocked to `(self)` and the table; DNS D6-SEC-4; ICMP D6-SEC-3 |
| 8 Host preconditions | §C step 0; owner in the group (new login session); Docker Desktop restarted in that session; `limactl` ≥ 2.3 executable by the user |
| 9 Effective-policy verification | step 12; D-11 V0, V0b, V0c, V15 |
| 10 Rollback | §D |
| 11 Reboot persistence | LaunchDaemons reload pf and the snapshot helper; user, group, sudoers and release persist; D-11 V10 by hand |
| 12 Existing capsules | `brigid1`/`brigidv` keep their version 1 attended configuration under `.local/cvm`; not migrated, not touched |
| 13 D-11 | `P6-U5/d11-qualification.md` |
| 14 Incomplete installation | fails closed, with the code that says why: no user → `boundary user … does not exist`; owner not in the group (or old session) → `not in the boundary user's group`; no release → `runtime-missing`; another release → `runtime-release-wrong`; no sudoers or a prompt → `the noninteractive transition … was refused`; state not the user's → `runtime-user-wrong` / `belongs to uid`; no snapshot helper → `snapshot-missing`; no anchor → `anchor-unreachable`/`anchor-absent`; no record → `boundary-expected-missing`; version 1 configuration → `runtime-user-wrong` (unattended). Each holds unattended work; attended use is unaffected. |
