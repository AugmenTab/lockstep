# D6-SEC — version 4: the installation package for owner approval

- **Status: READY FOR THE OWNER'S DECISION. Nothing in it has been installed.** Update 7 built and qualified it model-free;
  the real qualification is D-11 (`d11-plan-v4.md`), which runs only after installation.
- **Next gate: owner approval of this exact package, then the attended installation, then D-11 immediately after.**
- It supersedes `P6-U6A/d6-sec-v3.md` §C (Part 2 was blocked there) and the U5 `com.lockstep.pf` LaunchDaemon, which
  is withdrawn: it reloaded the main ruleset. v3's Part 1 (account, shared tree, runtime release, sudoers) is unchanged.
- **Not established by this package or its fixtures:**
  - effective blocking of guest TCP/UDP (D-11 V3–V9, V1c);
  - installation correctness on the host (D-11 V1b);
  - reboot persistence (V10);
  - indefinite stability;
  - Gate D-11.

## 0. Evidence basis (E-U6A-1 and its repeat)

| Fact the design relies on | Evidence |
|---|---|
| A child `com.apple/100.*` is loaded without a main reload, is reached by ordinary traffic and is left alone by `pfd` and InternetSharing, including while InternetSharing adds and removes a VM network | stage A (`P6-U6A/e-u6a-1-stage-a.md`): 49 507 evaluations, 0 matches, 23 min, the VM network added and removed |
| Flushing a child's rules leaves an empty child listed (D2) | stage A restore |
| InternetSharing can keep `shared_v4/v6` anchors, en0 rules and isolation-table entries after its VM network is gone; it never prunes the tables (D1) | stage A A5/A6 |
| An options-only load that restates every measured option changes nothing; without `set skip on lo0` it changes exactly lo0's skip flag; restoring it is exact | stage B B1, B2, both restores (SB-restored == S1, == S1b) |
| pf then processes loopback traffic, local services keep working, and nothing re-skipped lo0 for 579 s | repeat: 19 checks, 1 402 loopback packets passed, 0 blocked. Disposition `STOP_CONDITION_OCCURRED — FEASIBILITY_EVIDENCE_ACCEPTED` |
| The repeat's stop was an external DNS fault (AT&T gateway, on en0) | `P6-U6A/evidence/e-u6a-1-repeat/dns-diagnosis.txt` |

## A. The enforcement architecture (A′)

```
main ruleset (Apple's, never reloaded)
  anchor "com.apple/*" all          ← unconditioned; children evaluated in name order
     com.apple/100.lockstep         ← Lockstep: 2 block-return-quick rules for uid _lockstep_capsule
                                       + <lockstep_private> (16 ranges, IPv4 and IPv6); FIRST child
     com.apple/100.lockstep-probe   ← E-U6A-1's empty residue (D2), evaluated after
     com.apple/200.AirDrop, 250.ApplicationFirewall
  anchor "com.apple.internet-sharing" all   ← InternetSharing's pass quick rules: AFTER Lockstep's child
lo0: not skipped (options-only load restating every other option)
```

| Component | Role |
|---|---|
| `/etc/pf.anchors/com.lockstep.capsule` (`files/com.lockstep.capsule`) | the rules; the U5 rules, unchanged; loaded only into the child |
| `/usr/local/libexec/lockstep-pf-enforce` (`scripts/capsule/pf-enforce`) + `/etc/lockstep/pf-enforce.conf` (`files/pf-enforce.conf.template` + the two digests) | applies and keeps the child and lo0's filtering (described below) |
| `/etc/newsyslog.d/lockstep-pf-enforce.conf` (`files/lockstep-pf-enforce.newsyslog.conf`) | rotates the enforcement log |
| LaunchDaemon `com.lockstep.pf-enforce` (`files/com.lockstep.pf-enforce.plist`) | `--apply` at boot and every 30 s |
| `/usr/local/libexec/lockstep-pf-attest` (`scripts/capsule/pf-attest-helper`) + LaunchDaemon `com.lockstep.pf-attest` (`files/com.lockstep.pf-attest.plist`, `--anchor com.apple/100.lockstep`) | the read-only root snapshot every 15 s (D6-SEC-5, approved) |
| `scripts/capsule/host-boundary-effective` | the unprivileged attestation the Supervisor runs before unattended work |

**What `pf-enforce --apply` does.** It is idempotent: when everything is in force it only reads and logs nothing.

1. **Latch first.** An earlier anomaly leaves a latch (`/var/db/lockstep/pf-enforce.latched`; Update 8A moved the
   state from `/var/run`, whose macOS mode `root:daemon 0775` the trust rule refuses). While it exists the script
   changes nothing and exits 4, until the owner has looked and removed it. The state is boot-scoped
   (`pf-enforce.boot`, the boot session id): the first run of a new boot discards the previous boot's latch, logging it,
   so a boot tries once more. An interrupted earlier options load (power loss, a kill) is checked first; if it left options
   changed, that latches too.
2. If pf is disabled, it does nothing (exit 2); it never runs `pfctl -E`. If lo0's state cannot be read, it is treated
   as not filtered (exit 7).
3. It takes a view V0 of the effective state.
4. **The child.** The child's printed rules and its printed table are compared with the two digests recorded at
   installation (`rules-sha256`, `table-sha256`; pf prints its own forms, so the file text is not compared). If either
   differs, it parse-checks (`-n -a`) and then loads the rules file into the child only. If they are still wrong
   after that, it latches (exit 5).
5. **lo0.** If lo0 is skipped, it generates an options-only file from V0 restating every timeout, limit, the hostid,
   the debug level, the loginterface (if any) and every other skipped interface. It refuses to restate an implausibly
   empty read. It parse-checks (`-n -O -f`) and then loads (`-O -f`); INT/TERM are ignored while it loads.
6. **View V1.**
   - If any option other than lo0's flag differs from V0, the load had a wider effect. The script restores the options
     from V0, verifies the restore and latches (exit 4) either way.
   - A difference elsewhere (for example InternetSharing changing a VM network meanwhile, D1) is logged and not undone.
7. **State kill after a child recovery only** (boot, a flush). It kills states **from each of the host's own
   addresses to each private range of the same family**. A connection the boundary uid opened while the child was
   absent would leave from those addresses and could live on another rule's state, such as InternetSharing's residue
   `pass on en0 … keep state` (R-U4-9). VM-to-VM flows are not touched. A re-skipped lo0 alone kills nothing, because
   pf keeps no state on a skipped interface.

The script never loads the main ruleset, never runs `-E` or `-d`, never flushes anything outside the child and never
edits `/etc/pf.conf`; fixture F14 checks this statically.

- **Trust:** the configuration, the rules file and the state directory, and every directory above them, must be root's,
  not writable unless sticky, not links and without ACLs.
- **`--check`** is read-only and reports a latch.
- **`--remove`** is the rollback: it empties the child (D2 residue) and re-skips lo0 by the same method. It refuses to
  run while the daemon is loaded.
- **The log** rotates with newsyslog (`files/lockstep-pf-enforce.newsyslog.conf`).

## B. Production attestation of lo0 (Update 7 §4)

The attestation (`host-boundary-effective`, every unattended run) now also refuses:

| Condition | Refusal |
|---|---|
| the record names neither placement | `boundary-expected-malformed` |
| the snapshot has no `apple-children` section | `policy-unreadable` |
| the snapshot describes the other placement | `snapshot-malformed` |
| `com.apple/*` not called unconditioned | `anchor-unreachable` |
| the child is not listed | `anchor-absent` |
| a child sorts before Lockstep's | `anchor-not-first` |
| a pass quick before Apple's call | `anchor-bypassed` |
| lo0 or any interface skipped | `interface-skipped` |
| **lo0 not listed at all** | `interface-unverified` |

Unchanged: freshness, root ownership, rules digest, uid, table, translation bypass, and the execution binding of Update 5.
Detection window: the 15-s snapshot. Recovery window: the 30-s enforcement run, which is fail-closed in between.

## C. Installation (attended; the owner runs each line; nothing here has been run)

```sh
cd /Users/tab/personal/lockstep && git status --porcelain && git rev-parse HEAD     # clean, the package commit
# ---- P0 preconditions and the pre-install snapshot (read-only)
scripts/service stop                                                    # no capsule runs during the install
mkdir -p .local/evals/d6-sec-v4
sudo docs/gates/P6-U6A/files/e-u6a-1-snapshot.sh .local/evals/d6-sec-v4/P0
#   expect in P0/compare.txt: Status Enabled; holders: pfd only; skipped: lo0 only; no com.apple/100.lockstep line
#   (com.apple/100.lockstep-probe, empty, may be listed: D2). Keep P0: D-11 and the rollback compare with it.
UID_B=$(dscl . -list /Users UniqueID | awk '{u[$2]=1} END {for (i = 401; i < 500; i++) if (!u[i]) {print i; exit}}')
dscl . -list /Groups PrimaryGroupID | awk -v g="$UID_B" '$2 == g'     # must print nothing; else choose another id
echo "boundary uid/gid: $UID_B"                                         # keep it in the install record

# ---- Part 1 (v3 Part 1, unchanged): account, group, shared tree, runtime release, sudoers
sudo dscl . -create /Groups/_lockstep_capsule PrimaryGroupID "$UID_B"
sudo dscl . -create /Users/_lockstep_capsule
sudo dscl . -create /Users/_lockstep_capsule UniqueID "$UID_B"
sudo dscl . -create /Users/_lockstep_capsule PrimaryGroupID "$UID_B"
sudo dscl . -create /Users/_lockstep_capsule UserShell /usr/bin/false
sudo dscl . -create /Users/_lockstep_capsule NFSHomeDirectory /Users/Shared/lockstep/cvm-boundary-home
sudo dscl . -create /Users/_lockstep_capsule IsHidden 1
sudo dseditgroup -o edit -a tab -t user _lockstep_capsule              # then LOG OUT AND IN; check: id -Gn
sudo scripts/capsule/install-boundary-dirs --user _lockstep_capsule --owner tab
scripts/capsule/install-boundary-dirs --user _lockstep_capsule --owner tab --check
sudo scripts/capsule/install-runtime --source /Users/tab/personal/lockstep --release "$(git rev-parse --short HEAD)" --user _lockstep_capsule
#   keep the printed runtime-release digest
sudo install -o root -g wheel -m 0440 docs/gates/P6-U6A/files/lockstep-capsule.sudoers /etc/sudoers.d/lockstep-capsule
sudo visudo -cf /etc/sudoers.d/lockstep-capsule
sudo -k
sudo -n -H -u _lockstep_capsule -- /usr/local/libexec/lockstep/scripts/capsule-runtime --state /Users/Shared/lockstep/cvm-boundary inspect none-yet d11-qual
#   expect: capsule-runtime 1 inspect refused reason=capsule-unknown

# ---- Part 2: network enforcement. No /etc/pf.conf edit, no main-ruleset load, no pfctl -E.
sudo install -o root -g wheel -m 0644 docs/gates/P6-U7/files/com.lockstep.capsule /etc/pf.anchors/com.lockstep.capsule
sudo pfctl -n -a com.apple/100.lockstep -f /etc/pf.anchors/com.lockstep.capsule           # parse only
sudo pfctl -a com.apple/100.lockstep -f /etc/pf.anchors/com.lockstep.capsule              # stage A's operation
sudo pfctl -a com.apple/100.lockstep -s rules 2> /dev/null | sed -e 's/[[:space:]]*$//' -e '/^$/d' | shasum -a 256
#   = RULES_SHA256 (4 lines printed, each ending "user = $UID_B")
sudo pfctl -a com.apple/100.lockstep -t lockstep_private -T show 2> /dev/null | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' | LC_ALL=C sort | shasum -a 256
#   = TABLE_SHA256 (16 entries, in pf's own spelling)
sed -e "s/RULES_SHA256/<rules digest>/" -e "s/TABLE_SHA256/<table digest>/" docs/gates/P6-U7/files/pf-enforce.conf.template > .local/evals/d6-sec-v4/pf-enforce.conf
sudo mkdir -m 0755 /etc/lockstep
sudo install -o root -g wheel -m 0644 .local/evals/d6-sec-v4/pf-enforce.conf /etc/lockstep/pf-enforce.conf
sudo install -o root -g wheel -m 0755 scripts/capsule/pf-enforce /usr/local/libexec/lockstep-pf-enforce
sudo install -o root -g wheel -m 0644 docs/gates/P6-U7/files/lockstep-pf-enforce.newsyslog.conf /etc/newsyslog.d/lockstep-pf-enforce.conf
sudo /usr/local/libexec/lockstep-pf-enforce --check        # expect: child recorded rules and table; "lo0: skipped"; exit 3
sudo /usr/local/libexec/lockstep-pf-enforce --apply        # lo0 un-skipped (options-only); the child was already in force
sudo /usr/local/libexec/lockstep-pf-enforce --check        # expect exit 0
sudo docs/gates/P6-U6A/files/e-u6a-1-snapshot.sh .local/evals/d6-sec-v4/P2
diff .local/evals/d6-sec-v4/P0/compare.txt .local/evals/d6-sec-v4/P2/compare.txt
#   expect EXACTLY: the com.apple/100.lockstep line in the anchor list, its rules/nat/tables sections (4 rules, the
#   16-entry table), and "lo0 (skip)" removed. ANYTHING ELSE: stop, run the rollback (§F), report.
#   The record (mode 0600) in the D-11 helper state:
mkdir -m 700 -p .local/d11-helper/capsule
printf 'lockstep-host-boundary 1\nanchor com.apple/100.lockstep\ncapsule-user _lockstep_capsule\nrules-sha256 %s\n' '<the digest>' > .local/d11-helper/capsule/host-boundary
chmod 600 .local/d11-helper/capsule/host-boundary
sudo install -o root -g wheel -m 0755 scripts/capsule/pf-attest-helper /usr/local/libexec/lockstep-pf-attest
sudo install -o root -g wheel -m 0644 docs/gates/P6-U7/files/com.lockstep.pf-enforce.plist /Library/LaunchDaemons/
sudo install -o root -g wheel -m 0644 docs/gates/P6-U7/files/com.lockstep.pf-attest.plist /Library/LaunchDaemons/
sudo launchctl bootstrap system /Library/LaunchDaemons/com.lockstep.pf-enforce.plist
sudo launchctl bootstrap system /Library/LaunchDaemons/com.lockstep.pf-attest.plist
sleep 20
scripts/capsule/host-boundary-effective --helper-state /Users/tab/personal/lockstep/.local/d11-helper --unattended   # PASS

# ---- D-11 immediately after (d11-plan-v4.md)
scripts/lib/check-d11-host --attended --release <runtime-release> --exchange /Users/Shared/lockstep/cvm-exchange \
  --boundary-state /Users/Shared/lockstep/cvm-boundary --helper-state /Users/tab/personal/lockstep/.local/d11-helper \
  --lan-address <current en0 IPv4> --gateway 192.168.1.254 --icmp-policy residual \
  --control-state /Users/tab/personal/lockstep/.local/d11-control \
  --pre-install-snapshot /Users/tab/personal/lockstep/.local/evals/d6-sec-v4/P0 --owner-container personal-site-preview-1
```

Stop conditions during installation: any step that prints something other than its expectation; a P2 diff beyond the
expected lines; a VM or container losing networking. Any of them means: run the rollback (§F), keep the evidence, report.

## D. Reboot and policy-loss recovery (Update 7 §4)

| Event | What happens | Covered by |
|---|---|---|
| Reboot | pf is rebuilt from Apple's configuration: no child, lo0 skipped as at every observed boot. The attestation refuses (`anchor-absent`/`interface-skipped`), so no unattended work starts. `com.lockstep.pf-enforce` runs at load: it loads the child, un-skips lo0 and kills the host-to-private states. The attestation then passes. The order of the two daemons is not guaranteed; either order is fail-closed. | D-11 V10 (by hand) |
| The child flushed, altered or its table lost | refused within 15 s (`anchor-absent`/`anchor-altered`/`table-incomplete`); reloaded within 30 s; host-to-private states killed | V11, fixtures F4, F4b, R9, R10 |
| lo0 re-skipped by another actor | refused (`interface-skipped`); un-skipped within 30 s; no state kill (a skipped lo0 keeps none) | V11b, fixture F3. None was seen in 579 s; see residual R2 |
| An anomaly of the script's own loads (wider options effect, wrong child after a load, options failure, an interrupted load) | latched: nothing more is changed until the owner looks; the attestation keeps refusing if the boundary is not in force | F7, F7b, F7c, F12, F15, F16 |
| Main ruleset reloaded by someone else (for example a rewritten pf.conf) | if `com.apple/*` is still called unconditioned, the child persists; otherwise refused (`anchor-unreachable`) | R6, R7 |
| pf disabled | refused (`pf-disabled`); never re-enabled by Lockstep | F5, E3 |
| A running capsule during a loss | its existing states are killed at recovery; new runs are held while refused | V11 |

## E. TCP/UDP negative controls (explicit, D-11)

The boundary uid's guest must be **refused**, immediately (`block return`), for each destination below. Each test
also has a positive control that shows the destination is reachable without the rule.

| Destination | TCP | UDP | Test |
|---|---|---|---|
| the host's LAN address (the path over lo0) | refused | not delivered | V3 and **V3u** (UDP: a host datagram arrives; the guest's does not), **V1c: counted as blocked on lo0**; control V3c |
| a service started after the guest launched | refused | | V4 |
| the same after guest root flushes its firewall and routes | refused | | V5 |
| gateway, 10/8, 172.16/12, 100.64/10, 169.254.169.254 | refused | | V6 |
| the host's IPv6 address, ULA, link-local, ::1 | refused / unroutable | | V6b |
| host services through Lima's gateway (Postgres, the helper, SSH) | refused | | V8 |
| the other capsule's address and forwarded SSH | refused | | V9 |
| public internet (apt, HTTPS, Docker, Compose) | allowed | allowed (DNS via host) | V7, V18 |

The UDP rules are the TCP ones (`proto { tcp udp }`). D-11 measures TCP everywhere and UDP explicitly on the host
path (V3u). The guest's DNS is UDP to Lima's resolver and leaves the host as `mDNSResponder`, so it is the accepted
D6-SEC-4 residual, not a UDP-boundary result.

## F. Rollback (attended)

```sh
scripts/service stop
sudo launchctl bootout system/com.lockstep.pf-attest
sudo launchctl bootout system/com.lockstep.pf-enforce
sudo /usr/local/libexec/lockstep-pf-enforce --remove       # child emptied, lo0 re-skipped (full-restating options)
sudo docs/gates/P6-U6A/files/e-u6a-1-snapshot.sh .local/evals/d6-sec-v4/R
diff .local/evals/d6-sec-v4/P0/compare.txt .local/evals/d6-sec-v4/R/compare.txt
#   expect: only "com.apple/100.lockstep" listed, with EMPTY rules/nat/tables (D2 residue, not removal; D-11 V17),
#   plus any InternetSharing lifecycle growth from VM networks started or stopped meanwhile (D1)
sudo rm -f /usr/local/libexec/lockstep-pf-enforce /usr/local/libexec/lockstep-pf-attest /etc/lockstep/pf-enforce.conf \
  /etc/pf.anchors/com.lockstep.capsule /Library/LaunchDaemons/com.lockstep.pf-enforce.plist /Library/LaunchDaemons/com.lockstep.pf-attest.plist \
  /etc/newsyslog.d/lockstep-pf-enforce.conf
sudo rmdir /etc/lockstep
sudo rm -rf /var/db/lockstep                                  # Update 8A (was /var/run/lockstep); the log is kept as the record
# Part 1: as v3 §F (sudoers, runtime release, group membership, the shared tree after every boundary capsule is
# destroyed, the account). /etc/pf.conf was never written; there is nothing to restore there.
```

The empty child disappears at the next reboot; that is expected and unmeasured. Removing it earlier would need its own
qualification (Update 6B).

## G. Effects on the host and the owner's other VMs

| Effect | Scope |
|---|---|
| lo0 is filtered | host-wide. Apple's `scrub … fragment reassemble` and empty anchors apply to loopback. Lockstep's rules match only uid `_lockstep_capsule`. Measured: local services kept working (B2, repeat) |
| state kill after each child recovery (boot, a flush) | states **from the host's own addresses to private ranges**: the owner's own connections from the Mac to LAN, VPN or VM addresses that live on a stateful rule are re-evaluated (TCP with `flags any` rules continues). VM-to-VM flows are not touched. Whether pf also matches a NAT'd VM flow by its translated (host) address is not measured; such a flow to a private destination may reset (D-11 V16, the owner's checklist) |
| InternetSharing | its references, rules and tables are never reloaded or replaced. Its lifecycle residue is tolerated (D1, V16) |
| other VMs' bridge rules | untouched; Lockstep's child is evaluated first, but it matches only the boundary uid |

## H. Residuals and dispositions

| | Disposition |
|---|---|
| ICMP | **D6-SEC-3 (b), approved (Update 6):** the accepted residual; no host-wide ICMP rule; `--icmp-policy residual`; N4 partly unmet for ICMP; Gate D carries the exception |
| DNS | **D6-SEC-4 (a), approved (Update 6):** host-mediated DNS is an accepted residual; D-11 reports DNS separately (V13, V18) |
| R1 dependence on lo0 filtering | the boundary for host-self traffic exists only while lo0 is filtered; the attestation refuses otherwise. The skip's owner is still unknown |
| R2 a recurring re-skipper | none observed in 579 s. If one appears, each re-skip means up to 30 s refused (no state kill) and a log line; D-11 V11b and the enforcement log measure it |
| R6 latch | an anomaly stops enforcement until the owner removes the latch. That is fail-closed (the attestation refuses), but unattended work stops until then. A reboot retries once |
| R7 the table digest | pf's printed spelling of the 16 entries is recorded at installation. A macOS update that changes the spelling makes every run reload the child and then latch (exit 5). That is fail-closed and needs the owner to re-record the digest |
| R3 wildcard order | the design relies on pf evaluating `com.apple/*` children in name order (the listing order); stage A showed the child reached. A child added before it is refused (`anchor-not-first`); it is not inspected |
| R4 hostid restated | the options load restates the live hostid (unchanged); it matters only for pfsync, which is unused |
| R5 `capsule-preflight` | it calls the older `host-boundary`, which runs `pfctl` unprivileged; M7 measured that the owner cannot open `/dev/pf`, so on this Mac it reports `pf-unreadable`. This is pre-existing. The product path (the Supervisor) uses `host-boundary-effective`, which reads the root snapshot. Not changed here; reported |

## I. Files of the package

The digests and file list are in `package-manifest.md`, generated at the package commit.
