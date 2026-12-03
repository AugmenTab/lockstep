# U6A-3 / U6A-4 — macOS pf on the owner's Mac: effective policy, `lo0 (skip)`, InternetSharing, and the candidates

- Status: **investigation complete within the authorized, non-disruptive scope. No candidate is qualified.**
  Nothing on the host was reloaded, flushed, enabled, disabled, installed or restarted; no pf rule or option changed.
- Evidence (all read-only): `.local/evals/phase-06-u6/i0-host.log`, `i0-pf-conflict.log` (the owner's own I0 scripts,
  2026-11-23); unprivileged reads in 6A (§7 lists each one); public documentation and Apple/FreeBSD source (§7).
- Labels: **[M]** measured on this Mac; **[S]** read in published source/manual (may not be the shipped binary);
  **[H]** hypothesis, not established.

## 1. The effective policy as loaded (packet item 7)

| Layer | Content | Label |
|---|---|---|
| pf status | Enabled 21 days; one enable reference, held by `pfd` (pid 66097 at I0; the process has since exited, the reference persists) | [M] |
| `/etc/pf.conf` on disk (read from the I0 log's copy) | Apple's stock file (1027 bytes, Aug 12): `scrub-anchor`, `nat-anchor`, `rdr-anchor`, `dummynet-anchor`, `anchor "com.apple/*"`, `load anchor "com.apple" from "/etc/pf.anchors/com.apple"`. **No `set skip`, no options.** | [M] |
| `/etc/pf.anchors/com.apple` | `anchor "200.AirDrop/*"`, `anchor "250.ApplicationFirewall/*"`; both children loaded and **empty** (no rules, no NAT) | [M] |
| Main translation rules, in order | `nat-anchor "com.apple/*"`, `nat-anchor "com.apple.internet-sharing"`, `rdr-anchor "com.apple/*"`, `rdr-anchor "com.apple.internet-sharing"` | [M] |
| Main filter rules, in order | `scrub-anchor "com.apple/*"` (fragment reassemble), `scrub-anchor "com.apple.internet-sharing"`, `anchor "com.apple/*"`, `anchor "com.apple.internet-sharing"` — no rule of the main ruleset itself; nothing `quick` at top level | [M] |
| Dynamic anchor | `com.apple.internet-sharing` → child `network_isolation` (scrub/filter/nat/rdr). Filter: for each VM bridge (`bridge100`, `101`, `103`) a `pass quick on bridgeN inet[6] from SUBNET to SUBNET` (v4 and v6 ULA), then `block drop quick` between members of `<network_isolation_table_v4/v6>`; NAT contents empty at I0 | [M] |
| Not in pf.conf | the two `com.apple.internet-sharing` references in the main ruleset: InternetSharing (`/usr/libexec/InternetSharing`, launchd `com.apple.NetworkSharing`, on demand, pid 80160 root) inserts them | [M] (presence) / [S-M] (binary has `mis_pf_configure_*`, `network_isolation_ruleset`, `mis_vmnet_flush_pf_states`) |
| Interfaces | 29 pf interfaces; **only `lo0` is `(skip)`**. `lo0`: "Cleared Thu Sep 24 10:04:11", references `Rules: 1` | [M] |
| Boot | `kern.boottime` Thu Sep 24 10:04:08 2026 — the lo0 interface record dates from boot +3 s | [M] |
| VMs | four `Virtualization.framework` VM processes as `tab`; vmnet bridges `bridge100` (192.168.138/23, gw .139.3), `bridge101` (192.168.223/24), `bridge103` (192.168.228/24) with members `vmenet0/1/3` | [M] |
| IPv4/IPv6 | en0 192.168.1.236/24, gw 192.168.1.254; global v6 2600:1700:197c:4810::/64 (autoconf, temporary); each bridge also a v6 ULA /64 | [M] |
| Host-local traffic | a capsule's guest → the Mac's en0 IPv4 address connection is carried on `lo0` (M1, Phase 6 U2) [M]; that the same holds for a bridge's own address and for the Mac's IPv6 addresses is the BSD stack's usual local delivery [S/H], to be confirmed by D-11 V1c/V6b | [M] en0 v4; [S/H] rest |
| Capsule traffic path | capsules use Lima's default user-mode network (`vmType: vz`, no `networks:`; `hostLoopback: false`). Every guest TCP/UDP connection is re-made **by the host agent process** (the boundary user under D6-SEC) as an ordinary host socket: to the Mac's own addresses → `lo0`; to the LAN → `en0` | [M] (template; M1) |

Effective evaluation today: translation — both NAT/RDR anchors, nothing translates for host-originated traffic; filter
— `com.apple/*` children (empty) then `network_isolation` (bridge-only quick rules). The default is pass. Host-originated
traffic on `en0` meets no rule; traffic on `lo0` meets nothing because pf does not process it.

## 2. The `lo0 (skip)` state (packet item 8; questions 1, 2)

**Q1. What establishes it? — Not established. Narrowed:**
- Not `/etc/pf.conf` (no `set skip`) [M]; not `/etc/pf.anchors/com.apple` [M]; no LaunchDaemon/LaunchAgent in `/Library`
  mentions `pfctl`, `pf.conf` or `skip on` [M]; the only system pf jobs are `com.apple.pfctl` (`pfctl -f /etc/pf.conf`
  at load), `com.apple.pfd` (on-demand Mach service, `EnablePressuredExit`), `com.apple.NetworkSharing` [M].
- Neither `/usr/libexec/pfd` nor `/usr/libexec/InternetSharing` contains a `set skip` / `skip on` / `lo0` string [M];
  a daemon would set it by ioctl (`DIOCSETIFFLAG`), which a string search cannot rule out [H].
- Apple's published XNU `pf_if.c` sets no interface flag by itself (no `PFI_IFLAG_SKIP`, no loopback default; the
  flag is set only through `pfi_set_flags` from an ioctl) [S].
- The "Cleared" timestamp is when lo0's pf interface record was zeroed (its creation at boot), **not** when the skip
  was set; it does not date the skip [S, correcting an earlier reading of I0].
- Remaining hypotheses: [H1] Apple's `pfctl` adds `skip on lo0` when it loads a main ruleset (an Apple change not in
  the published manual); [H2] `pfd` sets it when it enables pf; [H3] another system component. Apple's `pfctl` source
  is not in the published `network_cmds` tree, so H1 could not be read.

**Q2. Persistent or reapplied? — Unknown.** Kernel interface flags are not persistent (gone at reboot) [S]; something
reapplied it at the last boot. Whether a later main load, `pfd` restart or InternetSharing change reapplies or clears
it is the experiment E-U6A-1 stage B (`d6-sec-v3.md` §E). In FreeBSD's pfctl a main-ruleset load with options
reconciles skip flags to what the file says (so a load of today's pf.conf would *clear* lo0's skip) [S]; that this
Mac's skip survived the boot-time `pfctl -f /etc/pf.conf` suggests Apple's pfctl or a later actor differs [H].

**Consequence (measured for the en0 IPv4 address, M1; expected for the Mac's other addresses):** with lo0 skipped,
**no pf rule anywhere can stop a capsule reaching a service on the Mac's own addresses**, because those packets never
enter pf. UID-scoped rules (H1) still work on en0
(the LAN), but the host itself — the most valuable target (owner services listening on all addresses) — is
unprotected. The U5 attestation already refuses this state (`interface-skipped`); it stays fail-closed.

## 3. InternetSharing's dynamic anchors (packet item 9; questions 6, 7)

- They are inserted into the **main** ruleset at run time, not written to pf.conf [M]. Any `pfctl -f` of a main ruleset
  replaces the main ruleset with the file's contents and therefore **drops both references** [S: pfctl(8) "-f … could
  result in flushing of rules present in the main ruleset added by the system at startup"; the anchor's own rules may
  survive, unreferenced, i.e. unreached]. The other VMs would lose their `network_isolation` (the VM-to-VM block) and
  possibly NAT, until InternetSharing re-inserts them. When it does that is unknown [H]: on its next network change,
  not necessarily on a timer. **Restarting InternetSharing is not a demonstrated restoration** (plan §7).
- **Q6 — preservation:** never load a main ruleset. Anything Lockstep adds must be loaded *into an anchor* that the
  main ruleset already calls. FreeBSD's pfctl masks out options and main-ruleset changes when `-a` is given
  (`loadopt &= FILTER|NAT|TABLE|ETH`; options loaded only when `anchorname` is empty) [S]; pf.conf(5): anchors "can be
  manipulated through pfctl(8) without reloading the main ruleset or other anchors" [S]. The existing reference that
  can carry Lockstep is the wildcard `anchor "com.apple/*"`: its children are evaluated in alphabetical order, so a
  child named `100.lockstep` would run **before** `200.AirDrop`, `250.ApplicationFirewall` and before the
  `com.apple.internet-sharing` line [S]. Whether Apple's pfctl/pfd tolerate a non-Apple child there is [H] →
  E-U6A-1 stage A.
- **Q7 — start/stop/change of VM networks:** InternetSharing edits `network_isolation` (per-bridge pass rules, the
  tables) and flushes per-network states (`mis_vmnet_flush_pf_states`, `flushing ipv4 pf states for %s`) [S-M strings].
  Whether it ever reloads the main ruleset (dropping or re-ordering a `com.apple/*` child) is [H] → stage A step A6.

## 4. Rule-reload risks (packet item 10; question 8)

| Operation | Effect on this Mac | Verdict |
|---|---|---|
| `pfctl -f /etc/pf.conf` (U5 package step 4 / rollback) | replaces the main ruleset → drops InternetSharing's two references (other VMs lose isolation/NAT until re-inserted) [S]; may change lo0's skip (H1: re-add; FreeBSD: clear) [H] | **excluded** from every Lockstep procedure |
| Editing `/etc/pf.conf` | takes effect only at the next main load (boot or the above) → same risk, deferred | **excluded** |
| `pfctl -a com.apple/100.lockstep -f FILE` | loads one child; [S] no options, main ruleset untouched; whether `pfd` later removes unknown children [H] | candidate; needs E-U6A-1 |
| `pfctl -a com.apple/100.lockstep -F rules` | flushes only that child [S] | candidate rollback; needs E-U6A-1 to demonstrate byte-identical restore |
| `pfctl -O -f OPTIONS` (to un-skip lo0) | options only [S]; whether Apple's pfctl reconciles skips on `-O`, and whether anything re-skips lo0 [H] | needs E-U6A-1 stage B |
| `pfd` reload (Q8) | `pfd` is an Apple Mach service that inserts/deletes rules and anchors with priorities through its API (strings: `inserted - anchor %s-%s`, `PFDRuleDeleteAnchorIDs`, `anchor priority`) [S-M]; it holds the enable token. Whether it ever rewrites `com.apple/*` children or skip flags is [H] | observe in stage A/B; the attestation refuses any resulting loss (fail-closed) |
| `pfctl -d` / `-E` / `-X` | would disable pf or orphan `pfd`'s reference | **never used** |

## 5. Questions 3–5, 9, 10

- **Q3 — a different enforceable point without changing host-wide loopback?** For the **LAN**: yes, `en0` (uid rules,
  as H1). For **the Mac's own addresses**: not with pf under the user-mode network — the only path is lo0. Outside pf,
  a point exists inside the host agent's user-mode network stack (it re-makes every guest connection; Candidate C2),
  or on a VM bridge if the capsule's only NIC were a vmnet/vzNAT interface (Candidate B; Lima keeps its user-mode NIC
  as well, which the guest could route through: §6).
- **Q4 — inserted without replacing the main ruleset?** In principle yes, as a `com.apple/*` child [S]; not
  demonstrated on this Mac [H].
- **Q5 — reached by the measured host agent traffic?** For LAN destinations on en0: the child would be evaluated
  (wildcard, first alphabetically) and `user = <boundary uid>` matches the host agent's sockets [S + U2 M-series]. For
  host destinations: **no**, lo0 is skipped. Reachability on this Mac is only shown by rule evaluation counters → stage A.
- **Q9 — reboot:** pf state is rebuilt at boot by `com.apple.pfctl` (main + com.apple), then `pfd`/InternetSharing
  add theirs; a Lockstep child must be re-loaded by a root LaunchDaemon **after** that, every boot, and lo0's skip (if
  un-skipped) re-cleared after whatever sets it. The order cannot be guaranteed by launchd; so the design must be
  fail-closed: until the snapshot shows the child loaded, reached, and lo0 not skipped, no unattended capsule runs.
  This is already the attestation's behaviour (M8/M9 in `check-host-boundary-effective-u6a`).
- **Q10 — a reliable fail-closed attestation must observe:** pf enabled; the child present **as a child of the
  `com.apple/*` called by the main ruleset** with no earlier child, main rule or translation `pass` deciding first; its
  rules digest and uid; `lo0` and every interface carrying capsule traffic not skipped; the InternetSharing references
  still present (preservation, separate check — M10 shows the Lockstep attestation does not and should not cover it);
  freshness. The U5 attestation today recognises only a top-level `anchor "com.lockstep.capsule"` and refuses the child
  placement (M4) — the safe default. Extending it to the child placement is designed (`d6-sec-v3.md` §D) but **not
  built**, so that nothing accepts a placement this Mac has not shown is reached (R-U3-2 unchanged).

## 6. Candidates (packet items 11, 12, 13)

| Criterion | A′ revised H1: uid rules in `com.apple/100.lockstep` + **lo0 un-skipped** | B vzNAT/vmnet NIC, filter on the bridge | C2 egress policy in the user-mode network stack | (A″ = A′ without un-skipping lo0) |
|---|---|---|---|---|
| Host-local TCP/UDP | blocked by uid on lo0 — **only if lo0 can be un-skipped and stays so** [H] | blocked inbound on the bridge (not skipped) [S] — but Lima keeps its user-mode NIC too, which guest root can route through → **bypass** unless removed (no supported setting found; user-v2 replaces it with another user-mode stack) | blocked in the stack before any host socket exists; guest-root-resistant (host process) [S] | **not blocked** (fails) |
| Private LAN TCP/UDP | uid rules on en0 | bridge rules pre-NAT (by source subnet) | blocked in the stack | uid rules on en0 |
| IPv4/IPv6 | both (`(self)`, table) | both, per bridge subnet (dynamic, InternetSharing-assigned) | both | both |
| Other VMs | untouched: rules match one uid; no main reload | the capsule becomes another InternetSharing network; rules must be per-subnet or they cut the owner's VMs off the host | untouched | untouched |
| DNS residual (D6-SEC-4) | unchanged (host resolver, `mDNSResponder`) | changes: guest DNS to the bridge gateway (host proxy) — needs a new disposition | unchanged or narrowed (policy can pin it) | unchanged |
| ICMP residual (D6-SEC-3) | unchanged (host agent ICMP sockets) | changes: guest ICMP becomes packets on the bridge (blockable by rule) | narrowed (stack decides) | unchanged |
| Public development | unaffected | unaffected if NAT works | unaffected if the policy is right | unaffected |
| Credentials | none in guest | none | none | none |
| Restart/reboot | LaunchDaemon re-load + re-un-skip; fail-closed attestation | per-boot + per-network re-derivation of subnets; fail-closed | none at the pf layer | as A′ |
| Attestation | extend to child placement + lo0 | new: bridge/subnet binding | new: the stack's policy (in the release manifest) | as A′ |
| Complexity | low code; **host-wide change to loopback filtering** (all lo0 traffic then passes through pf's scrub and Apple's empty anchors; only the boundary uid is blocked) | high: networking backend change, per-capsule subnet tracking by a root helper, InternetSharing coupling, existing capsules reprovisioned | high: Lima/gvisor-tap-vsock patch or a separate user-mode network daemon (new software), maintained across Lima releases | low |
| Rollback | flush the child; re-skip lo0 (needs E-U6A-1 to show both restore exactly) | remove networks; reprovision | release rollback | flush the child |
| Existing capsules | preserved (v1 `brigid1`/`brigidv` untouched) | new template version, reprovision | new runtime | preserved |
| New authorization needed | pf child anchor + lo0 option change (privileged, attended) | backend migration (plan §7: not authorized here) | new host software | — |

Rejected outright (plan §5 C): guest firewall, listener inventory, conventions, prompts, a bypassable proxy, macOS
NetworkExtension content filter (a signed system extension; new software and a developer identity; per-app, not
per-uid, without further work).

**Recommendation (item 12):** **A′ is the least complex candidate that could satisfy the boundary**, and the only one
that needs no new software or backend — **but it is not qualified**: it depends on two facts this Mac has not shown:
(1) a `com.apple/*` child is loaded, reached and left alone by `pfd`/InternetSharing; (2) lo0 can be un-skipped by an
options-only change that touches nothing else, and stays un-skipped (or is detectably re-skipped, which fails closed).
Both are answered by one attended, reversible experiment, E-U6A-1 (`d6-sec-v3.md` §E). If (1) fails, A′ and B both
fall (no non-reload insertion point) and C2 is the remaining path; if only (2) fails, C2 is required for the host-self
half (A″ alone is insufficient and will not be proposed).

**DNS and ICMP (item 13):** unchanged for A′ — D6-SEC-3 (ICMP: recommended residual) and D6-SEC-4 (DNS: recommended
residual) stand as decided. B would change both materially and C2 could narrow both; neither is proposed now, so no
residual is expanded.

## 7. Executed host inspections and external accesses (packet item 22)

Host (all unprivileged, read-only, no prompt): `/usr/sbin/visudo -cf` on the repo's sudoers file; `/usr/bin/sudo -V`;
`ls -l` of four `/System/Library/LaunchDaemons` plists; `plutil -p` of `com.apple.pfd`, `com.apple.pfctl`,
`com.apple.NetworkSharing`; `ps -p 66097` (gone); `grep`/`strings` of `/usr/libexec/pfd` and
`/usr/libexec/InternetSharing` (strings saved under `.local/u6a/`); `grep -r` of `/Library/LaunchDaemons`,
`/Library/LaunchAgents`; `sysctl -n kern.boottime`; `limactl --version` (2.3.0). One `log show` attempt failed to
parse its arguments and read nothing (not retried). A `Read` of `/etc/pf.conf` was refused by the session's directory
policy; the I0 log's copy was used. No `pfctl` was run.

External (read-only): web searches (pf skip/anchors/pfd/Lima networking); `keith.github.io/xcode-man-pages` pf.conf(5),
pfctl(8); `raw.githubusercontent.com/apple-oss-distributions/xnu` `bsd/net/pf_if.c`, `pf_ioctl.c`;
`github.com/apple-oss-distributions/network_cmds` (no pfctl published); `cgit.freebsd.org` `sbin/pfctl/pfctl.c`;
Lima documentation search results. Container: `apt-get install sudo` (Debian mirror) inside the disposable sudo
qualification container.
