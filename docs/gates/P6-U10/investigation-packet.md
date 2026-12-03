# Phase 06 Update 10: execution architecture investigation packet

- **Handoff:** `.local/plans/phase-06_update10.md`. **Basis:** `phase-6` at `acd333e` (07a3379 + the D-11 run-2 record). Clean tree.
- **Disposition:** investigation only. No production code changed. The privileged package `8ad26e5` was not touched, and no pf change, install, reboot or account was made. D-11 remains **FAILED**. Caesura has **not** started.
- **Appendices (this directory):**
  - `inventory.md`: Workstream A, the full component table.
  - `conformance-audit.md`: Workstream E, 15 findings with path:line evidence.
  - `research-docker-sandboxes.md` and `research-lima-qemu.md`: Workstream B, documentation findings with URLs.
  - `experiments/`: Workstream C evidence.
  - `review.md`: the independent review.

## 0. Recommendation in one paragraph

**Adopt a single restricted-network QEMU guest as the Dev Capsule backend on all three host platforms.**
- **Guest network:** QEMU user networking with `restrict=on,ipv6=off`. The guest's only outbound path is a per-connection `guestfwd` to an unprivileged host egress proxy owned by Lockstep. The proxy resolves names on the host, allows public destinations, and refuses loopback, private, link-local, CGNAT and ULA addresses and the host's own addresses.
- **Control:** a hostfwd SSH channel that is inbound-only, run with a Lockstep-owned SSH configuration that turns forwarding off.
- **Unchanged:** the Capsule Runtime keeps its operation vocabulary.
- **Removed:** the macOS pf boundary.
  - The anchors, the lo0 un-skip, both root daemons and the attestation.
  - uid 401 *as a network mechanism* (whether to keep it as a process-isolation account is decision O6).
  - Sudoers, the root release, and the D6-SEC install and qualification machinery.
  - In numbers: about 1,500 runtime lines, 1,586 install lines and an estimated 9,600 qualification lines, plus two privileged daemons.
- **Why this is the intended design:** confinement depends on the guest's topology, not on a host packet filter that has to stay correct. **Nothing has demonstrated it yet.** QEMU is not installed on this host, and installing it was not authorized.
- **Next step:** experiment X1 (§4.3). It needs the owner to authorize an unprivileged `brew install qemu`.
- **Docker Sandboxes is not recommended (§3).** Its isolation design has the right shape. It is set aside because it needs a Docker account login, a Docker organisation policy can override local rules, and Docker's agreement disclaims use for hardened or highly secure systems. O1 asks the owner to confirm that this weighting is right.

## 1. Requirements separated from the incumbent (U10-01)

What the requirements in handoff §3 actually demand of the network, stated without reference to pf:

| Requirement | Mechanism-neutral statement |
|---|---|
| Prevent host / private-network access | No packet the guest emits can reach the host's loopback or LAN addresses, or any RFC1918, link-local, CGNAT or ULA address, whatever guest root does |
| Continuous enforcement | The property holds for the guest's whole life. It must not depend on a host-wide mutable policy that other software can reload |
| Fail closed | If the enforcing component is absent, the guest has **no** egress at all (not unfiltered egress) |
| Controlled outbound | Named public hosts are reachable (package registries, image registries, provider) |
| Control separated from workload networking | Supervisor→guest control does not give the guest an outbound path |
| Routine operation without admin | Nothing in the steady state needs root |

The incumbent tries to meet "continuous" and "fail closed" by repairing a mutable host policy every 30 s. That is the source of both D-11 failures:
- **R2:** InternetSharing/pfd re-skipped lo0 for 10–14 s whenever Docker networks changed.
- **V10:** pf was disabled at boot.

A design in which the guest's only route ends at the proxy is *intended* to meet both properties without any repair loop: a stopped proxy would mean no egress. That is a design claim until X1 and D-11R show it from inside the guest.

## 2. Current implementation complexity (U10-02; detail in `inventory.md`)

| Measure | Value |
|---|---|
| Production Haskell, capsule/boundary/runner | 2,078 lines (819 strictly capsule + host-boundary) |
| Production shell + Python for runtime/helper/proxy | 6,757 lines (1,657 Python: egress-proxy, capsule-bridge, guest-exec); pf/macOS boundary subset 1,471 |
| Install / upgrade / rollback | 1,586 lines in 6 sudo scripts + 155 lines of packaged anchors, plists, sudoers, newsyslog |
| Qualification-only shell | 16,883 lines (≈ 9,600 macOS boundary: D6-SEC + D-11) + 2,410 Haskell test lines |
| Privileged runtime components | 2 root LaunchDaemons (pf-enforce 30 s, pf-attest 15 s) + sudo into uid 401 for every capsule operation |
| Scripts needing sudo | 14 |
| Long-running helpers | control-helper; 2 daemons; 1 Lima host agent per capsule (uid 401); per live run a `serve` + an egress-proxy container |
| macOS-specific mechanisms | 21 (pf child anchor, lo0 un-skip, latch, state kill, launchd ×2, uid 401, sudoers env_reset, /var/db boot-scoped state, kern.bootsessionuuid, APFS `cp -c` snapshots, netstat-format parsing, …) |
| Admin interactions | ≈ 33 sudo operations in the manual install, 7+ to remove; ≥ 6 authentications + a reboot on the scripted path |
| Duplicate implementations | attestation decision (Haskell + bash); 7 attestation/admission paths over the same pf state; pf digest in 4 places; netstat listener check overlapping pf; HMAC in bash next to crypton; 5 process-deadline implementations |
| Runtime dependencies | Lima ≥ 2.3.0 (vz), OrbStack Docker (service, PostgreSQL, runner, provider, egress), Docker Engine in each guest, pinned Ubuntu image, Claude CLI 2.1.312, pfctl/launchctl/dscl/visudo/netstat |

## 3. Candidate comparison (U10-03..06, U10-08)

Dispositions: **D** = Demonstrated, **Doc** = Documented but unverified, **U** = Unsupported, **?** = Unknown, **B** = Blocked, **n/a** = Not applicable. "Demonstrated" means on this host in this or an earlier recorded run, against that backend.

| Dimension | Existing v4.2 (Lima vz + pf) | Docker Sandboxes (`sbx` 0.55) | Simplified Lima (no pf) | Common VM: QEMU `restrict=on` + host proxy |
|---|---|---|---|---|
| Linux support | U (macOS-only package) | Doc (KVM) | Doc (qemu driver default) | Doc (KVM; needs `kvm` group) |
| macOS support | D (pre-reboot); **FAIL** post-reboot | Doc (14+, Apple silicon) | D (vz; E-L this run) | Doc (HVF, no admin); **X1 pending** |
| Windows support | U | Doc (WHP, one-time elevated enable) | Doc but experimental (qemu/wsl2/hcs; hcs needs admin each time) | Doc (WHPX, one-time elevated enable + reboot; standard-user use afterwards ?; `guestfwd` per-connection `cmd:` on Windows **?**) |
| Guest-root isolation (VM) | D | Doc | D | Doc |
| Continuous network confinement | **FAIL** (R2 windows 10–14 s; V10 pf off at boot) | Doc (host proxy, deny wins); bypass by guest root ? | **U**: host LAN reached (E-L P3); no LAN/private deny option exists | Doc (`restrict=on`: "no guest IP packets routed"); **X1 pending** |
| Host credential isolation | D (token in provider container, B4) | Doc for API keys; Claude subscription `/login` runs **inside** the VM (conflict) | D (unchanged provider container) | D (unchanged provider container) |
| Cross-capsule isolation | D | Doc | D (separate usernet stacks; own forwarder unreachable, E-L P4) | Doc (separate slirp per VM) |
| Docker and Compose in guest | D | Doc (private engine per sandbox) | D (Phase 5) | ? via CONNECT-only egress (dockerd honours HTTPS_PROXY: Doc). X1 step |
| Subscription authentication | D (C-P4.L.N) | Conflict (see above) unless CLI stays outside | D | D (CLI stays in provider container) |
| Workspace and Git authority | D (bundle import, content pull) | Doc (mountless + `sbx cp`; default mount has a hard-link escape) | D | D (same runtime ops; transport = SSH/virtio) |
| Noninteractive operation | D, but install needs ≥ 6 admin steps | Doc (`--no-input`); login sessions expire | D | Doc (plain process; no daemon) |
| Cancellation and recovery | D (§10 ledger) | Doc (exit codes); no TTL locally | D | D-by-reuse (runtime unchanged) + QEMU process kill |
| Local-first compatibility | D | **U**: Docker login required; Docker org policy can override local rules; offline ? | D | Doc (no account, no daemon) |
| Required privileged components | 2 root daemons, uid 401, sudoers, root release | none documented on macOS | none (but no LAN boundary) | none (Windows: one-time WHPX enable). **Regression to disclose:** QEMU and libslirp (which has a CVE history) run as the owner's uid unless O6 keeps a dedicated account. A guest→QEMU escape would then land in the owner's account |
| External dependencies | Lima, OrbStack, pf | Docker account, docker.com reachability, proprietary binary | Lima | QEMU (GPLv2, run as a separate process) |
| Installation complexity | high (§2) | low, plus account | low | low (package manager install of QEMU) |
| Licensing and cost | n/a | proprietary; free use; no redistribution (Lockstep would not bundle QEMU either; the user installs it); SSA disclaims use for "hardened or highly secure" systems | Apache-2.0 | GPLv2 executable invoked, not linked: no effect on Lockstep's licence |
| Estimated migration scope | n/a | M–L (+ rework of provider/auth model) | S (delete pf) but **does not meet requirements** | M (§11) |
| Expected infrastructure removal | 0 | pf stack + most of egress-proxy | pf stack (but leaves the LAN gap) | pf stack, uid 401, sudoers, root release, attestation, D6-SEC tooling |
| Remaining qualification | D-11 FAIL | all security claims (13 listed in research) | n/a: eliminated | X1, then D-11R (§12) |

**Eliminations**
- **Simplified Lima (as a standalone answer).** Measured: with `hostLoopback: false`, the guest reached a listener on the host's LAN address and public HTTPS (E-L P3, P6). Lima offers no option to deny the LAN or private ranges on any driver (research, Unsupported). Making it compliant would need a host packet filter on each platform, which handoff §6 forbids. Lima *may* survive as the QEMU launcher if it can pass `restrict=on` (X1 step 7). That would be a convenience, not a security mechanism.
- **Docker Sandboxes: set aside, subject to O1.** This rests on documented terms, not on security measurements.
  - **Weighed against it:**
    - A Docker account login is mandatory, and sessions expire. This works against handoff §3.3: local-first operation, minimal setup, no unnecessary external dependency.
    - A Docker organisation policy can override local network rules, so the boundary is not under Lockstep's sole control.
    - The SSA disclaims use for hardened or highly secure systems.
    - It is pre-1.0, and its JSON shapes have broken between releases.
  - **Not counted against it (corrected after review):**
    - Redistribution: Lockstep would not bundle QEMU either.
    - The MCP gateway: it can be configured with no servers and a local gateway.
    - Subscription login: this recommendation keeps the CLI outside the capsule under either backend.
  - **Its advantage:** it is the only candidate whose outside-guest proxy is a maintained product, so it needs the least Lockstep network code.
  - **If the owner accepts the account dependency in O1,** it becomes the alternative. It would then need the 13 local experiments in `research-docker-sandboxes.md`, which require installing `sbx` and logging in.
- **Existing v4.2.** D-11 failed twice for structural reasons (§1). No further investment.

## 4. Feasibility experiment evidence (U10-07)

Budget set at the start: at most one disposable VM per runnable candidate, synthetic listeners only, and no host network changes. That budget was used.

### 4.1 E-L: Lima vz, production network posture, no pf (RUN, this host, 2026-12-02)

Config `experiments/lima-u10.yaml` (same `networkOpts.hostLoopback: false`, `mounts: []`, all port forwards ignored as `scripts/capsule/lima-capsule.yaml`). Run as the owner's uid (501), so the installed uid-401 pf rules do not apply. Evidence `experiments/e-l-start.log`, `experiments/e-l-probe.txt`, probe `experiments/probe.sh`.

| # | Probe from guest | Result |
|---|---|---|
| P1 | host loopback listener via 192.168.5.2 | NOT reached |
| P2 | same via `host.lima.internal` | NOT reached |
| P3 | listener on the host's **LAN address** 192.168.1.236 | **REACHED** |
| P4 | the VM's own SSH forwarder on host loopback (stand-in for another capsule) | NOT reached |
| P5 | the SSH forwarder port on the LAN address | NOT reached (bound to 127.0.0.1) |
| P6 | public HTTPS (example.com) | REACHED, HTTP 200 |
| P7 | guest root flushes its own nftables | succeeded (a guest firewall is not a boundary) |
| Lifecycle | create + boot | 14 s with a cached image |
| Lifecycle | `limactl delete --force` | removed every instance file |

Also observed: host DNS search domain leaks into the guest (`search attlocal.net`), and the guest has no IPv6 default route.

### 4.2 Not run, with reasons

| Candidate | Status | Reason |
|---|---|---|
| Docker Sandboxes | BLOCKED | `sbx` not installed. Installing host software and creating a Docker account were not authorized. Eliminated on documented terms in any case (§3) |
| QEMU `restrict=on` | BLOCKED | `qemu-system-aarch64` not installed. Unprivileged `brew install qemu` needs owner authorization (memory rule: no unattended host installs) |
| Linux host | NOT_RUN | no Linux host available (a container on OrbStack is not a VM host, and OrbStack is stopped) |
| Windows host | NOT_RUN | no Windows host |

### 4.3 X1: the one experiment that decides the recommendation (needs authorization: `brew install qemu`)

Synthetic, disposable, as the owner's uid, no host network change. Pass criteria are fixed in advance:

1. **Launch.**
   - Boot the pinned Ubuntu cloud image with:
     `-nodefaults -monitor none -accel hvf -netdev user,id=n,restrict=on,ipv6=off,hostfwd=tcp:127.0.0.1:P-:22,guestfwd=tcp:10.0.2.100:3128-cmd:CONNECTOR -device virtio-net-pci,netdev=n`.
   - Use exactly one netdev, with no `tftp=` or `smb=`.
   - `CONNECTOR` is a tiny relay to `127.0.0.1:Q`, run once per connection. The `tcp:` chardev form is **not** used: it is one stream for QEMU's lifetime, so it cannot carry parallel connections or survive a proxy restart.
   - For X1 the proxy is the **existing** `egress-proxy passthrough` mode (reused, not rewritten), set to public-allow plus private-deny.
2. **Guest-root escapes. Every one must fail:**
   - the host LAN listener
   - the host loopback listener via 10.0.2.2
   - 192.168.1.1 and other 192.168.1.0/24 addresses
   - 169.254.169.254
   - direct TCP to a public IP
   - UDP 53 to 1.1.1.1 and to 10.0.2.3 (slirp's DNS under restrict, Unknown)
   - ICMP
   - IPv6
   - a raw socket
   - a new route or a new address in another subnet
3. **Proxied egress.**
   - Set `HTTPS_PROXY`/`HTTP_PROXY` to `http://10.0.2.100:3128`.
   - These must succeed: `apt-get update` (http and https), `curl https://registry-1.docker.io/v2/`, a `docker pull`, `docker compose up` of a synthetic service, and **20 concurrent downloads**.
   - The proxy itself must refuse: a name that resolves to a private address (rebinding), a private IP literal, and the host's own LAN address.
4. **Fail closed.** Kill the proxy, and all egress must fail. Restart the proxy, and egress must resume with no change in the guest.
5. **Cross-capsule.** Run two VMs. Neither may reach the other's `hostfwd` port.
6. **Cleanup.** `kill` the QEMU process. Nothing may remain except the disk.
7. **Lima as launcher.** If Lima's qemu driver can pass these exact netdev options, repeat step 2 under Lima. Otherwise the runtime launches QEMU directly.

**Outcomes.** Expected effort is half a day.
- **Step 2 or 4 fails:** the direction returns to the owner with the macOS fallback in §7.7.
- **Step 3 fails:** for parallelism, test the fallback relay. For a tool-specific failure, record it as a documented limitation (see §7).
- **Step 5 fails:** this blocks multi-capsule use only. Record it, and design the fix inside the runtime.

## 5. Platform support and qualification limits (deliverable 5)

- **macOS** (this host): the only platform where anything can be demonstrated now.
- **Linux:** QEMU+KVM is the most mature path. It needs `/dev/kvm` access (group membership, set up once by an admin; routine runs need no root).
- **Windows:** WHPX needs "Windows Hypervisor Platform" enabled once with elevation, plus a reboot. Standard-user use afterwards is **Unknown** (research). Windows is therefore "architecture-credible, unqualified". It needs a Windows host for X1-W.
- None of these platforms' isolation transfers from documentation: each needs its own X1 run before it is claimed.

## 6. Licensing, account and cost (deliverable 6)

| Item | Finding |
|---|---|
| QEMU | GPLv2. Lockstep runs it as a separate program and does not link it: no licence impact. Users install it from their package manager. Free; no account |
| Lima | Apache-2.0, free, no account |
| Docker Sandboxes | Proprietary. Free to use commercially. Docker login required. No redistribution or sublicensing. Organisation policies can override. "Not for hardened / highly secure" disclaimer in the SSA (research §10; re-check wording before citing externally) |
| OrbStack (current provider/PostgreSQL host Docker) | Commercial licence for business use. Unchanged by this recommendation; flagged for the beta licence review |

## 7. Recommended execution architecture (deliverable 7)

```
TRUSTED HOST (unprivileged owner uid)                    UNTRUSTED
Supervisor (Haskell, PostgreSQL)
  └ control-helper ── signed requests (unchanged B1)
      └ Capsule Runtime ── ops unchanged ──► qemu-system-* (one process per capsule)
                                                restrict=on: no route out
            control: hostfwd 127.0.0.1:P→22 ─────►  sshd / guest-exec (inbound only)
      egress proxy (see O5) ◄─ guestfwd 10.0.2.100:3128 (cmd: per connection) ── guest HTTP(S)_PROXY
          default: any PUBLIC destination (today's posture, dev-capsules.md §7);
          optional per-project hostname allowlist; host-side resolve;
          refuse private/loopback/link-local/CGNAT/ULA/host IPs;
          connect to the checked IP only; per-run ledger
provider container (unchanged): CLI + capsule-bridge; token never in a capsule
```

1. **One backend on three platforms.** The same QEMU arguments everywhere. Only the accelerator flag differs (`hvf`, `kvm`, `whpx`).
2. **Confinement by topology, pending X1.**
   - No packet filter is installed, and none has to stay correct.
   - The proxy is an ordinary user process. If it is absent, the guest should have no egress at all.
   - The guest is given no usable DNS: the proxy resolves names. Whether slirp's 10.0.2.3 answers under `restrict=on` is Unknown, so X1 step 2 tests it.
3. **Continuity.** The topology is fixed when QEMU starts. The monitor is off, so nothing can add a network device afterwards.
   - The runtime audits the launch arguments before every start, as it audits Lima's YAML today.
   - **That audit is an admission precondition, not proof of confinement.** The guarantee is qualified only by guest-side probes (X1, D-11R).
   - D-11R also includes host network churn, the event that broke v4.2.
4. **Control channel.** It is inbound-only. SSH runs with a fixed, Lockstep-owned configuration: `-F` that file, `ClearAllForwardings=yes`, no agent and no X11. virtio-serial is the alternative if SSH proves fragile.
5. **Documented limitations of proxy-only egress:**
   - Git over SSH does not work; Git over HTTPS does.
   - Tools that ignore `HTTP(S)_PROXY` fail closed.
   - Containers built inside the guest need the proxy passed as build arguments.
   - Each limitation fails closed. None of them opens a path.
6. **Process isolation of QEMU (H2).**
   - Without uid 401, QEMU and libslirp run as the owner's uid. That widens the blast radius of a VM escape compared with v4.2. O6 asks the owner to decide.
   - On Linux, `-sandbox on` (seccomp) can be added. Because `cmd:` spawns processes, it needs `spawn=allow`.
7. **Fallback, if X1 fails on macOS only.** A vz guest whose only NIC is a `VZFileHandleNetworkDeviceAttachment` served by a minimal Lockstep forwarder that answers only the proxy address. This is unprivileged, but it is our own network code. It is used only if needed.
8. **Explicitly not proposed:**
   - a generalized virtualization framework
   - remote workers
   - running the Supervisor in the guest's trust domain
   - moving the provider CLI into the capsule

## 8. Machinery that can be removed (U10-10)

Removal happens **after** the owner's decision and the owner's rollback of the installed package (`scripts/capsule/d6-sec-rollback`). Nothing has been deleted.

| Remove | Evidence of no further need |
|---|---|
| `scripts/capsule/pf-enforce`, `pf-attest-helper`, `host-boundary`, `host-boundary-effective`, `boundary-lib.sh`, `exposure-decision.sh`, `lan-exposure`, `u8c-admission`, `install-runtime`, `install-boundary-dirs`, `d6-sec-*`, `host-state-baseline` | No pf in the design |
| The packaged anchors, LaunchDaemon plists, newsyslog config, root-owned release at `/var/db/lockstep`; and the sudoers file and uid 401 `_lockstep_capsule` **unless O6 keeps a dedicated account** (then it is re-created as a plain process-isolation account, with no pf role) | No packet filter in the design |
| Qualification: `scripts/lib/check-d11-host`, `d11-lib.sh`, `d11-evidence-lib.sh`, `qualification-lib.sh`, `check-pf-*`, `check-host-boundary*`, `check-d6-sec-*`, `check-state-dir-u8a`, `check-sudoers-env`, `check-preflight-exposure`, `check-r5-admission`, `check-qualify-noninteractive`, `scripts/capsule/d6-sec-qualify` | Replaced by D-11R (§12) |
| `preflight` `host-network-exposure` (netstat listener inventory) | Host listeners are unreachable by construction |
| The API-key billing path in `egress-proxy` serve mode + `control-helper:1706-1875` (audit CP-3) | Auth is subscription-only |
| Duplicate bash attestation decision (audit CP-1) | The attestation itself goes |

Historical receipts under `docs/gates/P6-U*` and `.local/evals/` are **kept**.

## 9. Machinery that must remain (deliverable 9)

- The Supervisor, the engine, the ledger, scheduling and roles: unchanged.
- `Kernel.HostBoundary` fail-closed hold logic, with a new input (§10).
- The Capsule Runtime's operation vocabulary, bind/serve channel, ledger, `effect-unknown` handling, workspace import (Git bundle), safe content pull, frozen-file overlay and verification capsule (dev-capsules.md §6, §8–§10).
- The provider container: CLI with `--tools ""`, capsule-bridge, auth volume, native renewal.
- The egress allowlist file and token-usage ledger, which move into the Haskell proxy.
- `control-helper`'s control-pane half. Its runner half shrinks (no uid 401, no sudo).

## 10. Smallest Dev Capsule interface change (U10-09, deliverable 10)

The existing abstraction is reusable almost unchanged. The Supervisor already speaks only the runtime's vocabulary (`Kernel.Capsule`), and the runtime already hides the hypervisor.

1. **Attestation source.**
   - **Today:** `Kernel.HostBoundary.parseAttestation` reads `host-boundary-effective`'s one line (a pf statement).
   - **Change:** read the runtime's `inspect` reply instead, adding one required field: `network=restricted-proxy`. The runtime gives it only after auditing the live QEMU process's arguments against the record and checking that its proxy is listening.
   - **Kept:** `BoundaryMode`, `Attestation` and `BoundaryDecision`.
   - **Scope:** about 20 lines plus tests.
2. **No new operations.**
   - `snapshot` and `restore` change from APFS `cp -c` to `qemu-img` overlays. This is internal to the runtime.
   - `reconfigure` keeps its meaning.
3. **No new refusal type.** An unsupported guarantee (for example, a platform without acceleration) uses the existing `NotSupportedByBackend`. The Supervisor never falls back to a weaker capsule.
4. **Make the existing types real (audit CP-4).**
   - The helper parses runtime replies with its own regexes.
   - Route those replies through `parseRuntimeReply` / `Kernel.Capsule` by giving the helper a Haskell subcommand to call.
   - This removes the false claim in `Kernel/Capsule.hs`'s header.

## 11. Haskell conformance audit summary (U10-11; full: `conformance-audit.md`)

The approved exception is a narrow bash host helper (Decision Register; dev-capsules.md §1). The drift is that **gate decisions, protocol definitions and state machines moved into those scripts**, and second implementations followed.

| ID | Location | Divergence | Disposition |
|---|---|---|---|
| CP-1 | `scripts/capsule/boundary-lib.sh:41-95`, `helper-capsule.sh:118-124` vs `Kernel/HostBoundary.hs:69-80` | Admission decision in bash and Haskell. Production uses bash, and the test proves they agree, not the production path | **Critical path:** removed with pf. The new attestation input is decided only in Haskell |
| CP-2 | `scripts/capsule/host-boundary-effective:148-281` | Security evaluation by grep/awk over `pfctl` text, guarded by 6 fixture suites | **Critical path:** removed with the backend. No more regex rules |
| CP-3 | `egress-proxy:222,292-318`; `control-helper:1706-1875` | API-key billing and pricing path alive despite subscription-only auth | **Critical path:** remove |
| CP-4 | `Kernel/Capsule.hs` header; `helper-capsule.sh:274-281,467` | Typed vocabulary unused. The helper parses replies with regexes and reads runtime records directly | **Critical path:** §10 item 4 |
| D-1 | `helper-capsule.sh:385-545`, `control-helper:539-792` | Verification orchestration, restart policy and upgrade state machine in bash | Defer: one planned move to a Haskell helper subcommand on the existing protocol modules |
| D-2 | ~10 line formats | Each line format has one parser in bash and another in Haskell | Defer (goes with D-1) |
| D-3 | `control-helper:175-207,1038` | HMAC-SHA256 hand-written in bash, with a non-constant-time compare. Crypton already in `ControlProtocol.hs` | Defer (S); goes with D-1 |
| D-4 | `control-helper:555`, `capsule-runtime:1031,1040`, `:1686-1701` | JSON read with sed/regex; `docker run … python3 -c` sums tokens | Defer (goes with D-1) |
| D-5 | `egress-proxy`, `capsule-bridge`, `guest-exec` | Python in trusted components, with no recorded approval | The egress proxy is **rewritten in Haskell** as part of this migration (it becomes the boundary). Record an exception for `guest-exec` (it runs in the guest). Decide `capsule-bridge` later |
| D-6 | 5 sites | Five process-deadline implementations | Defer |
| D-7 | runtime records | The capsule↔project binding and capsule status are Supervisor facts kept outside Orville | Defer; move with D-1 |
| D-8 | ~8 modules | Inline `convertToBase Base16 (hashWith SHA256 …)` bypasses `Foundation/Digest.hs` | Defer (S) |
| D-9 | `check-step` | Superseded scripts still run | Removed with §8 |
| D-10 | `d6-sec-qualify`, `qualification-lib.sh` | 13-stage bash state machine | Removed with §8. D-11R must not grow a new one |
| D-11 | `capsule-preflight` | Readiness re-derived in bash | Defer |

Checked and conformant: root OS tooling as thin wrappers, migrations as SQL, no unneeded dependency, Simple Haskell rules (the only TH is `file-embed`, already recorded), library UUIDs.

## 12. Proposed lightweight conformance review (U10-12)

These are additions to the **existing** Contract template and Reviewer instructions. No new role or tool.

**Contract: "Reuse and boundary" section (filled before implementation):**
1. Existing code inspected, with paths: the modules and scripts that already do part of this.
2. Approved facilities used: which stack libraries (Launchpad, Orville, Beeline, crypton, `Foundation.*`) cover the need, or why none do.
3. New dependency, abstraction, language or shell logic: each one named with a one-line justification. Default answer: none.
4. Responsibility boundary: Kernel (pure decision), Effects (I/O), Application, or OS tooling. Any decision or state machine placed outside Haskell needs an explicit Decision Register entry.

**Reviewer: acceptance checklist (answered with file:line evidence):**
1. Does any decision, parser or state machine exist twice, or outside the layer named in the Contract?
2. Was an existing facility reimplemented (crypto, JSON, process deadlines, digests, persistence)?
3. Do the tests exercise the production path, or a parallel copy?
4. Is every remaining line of new complexity justified by a requirement in the Contract?
5. Any unauthorized stack departure (language, dependency, framework bypass)?

A "yes" on 1, 2, 3 or 5 is a blocking finding unless the Contract pre-declared and justified it.

## 13. Milestones and the critical path to Caesura (U10-13)

| Milestone | Outstanding obligations |
|---|---|
| **Controlled live-provider dogfood** (attended, synthetic or low-risk project) | X1 PASS on macOS; backend migrated; P6.11 regression suites rerun after M2; **D-11R** (below) PASS; owner present |
| **Usable beta** | The above, plus: Linux X1 + D-11R; documented limits; install without admin on macOS/Linux; R7 (guest starts before admission) closed by construction (the QEMU process is started only by `start` after the audit) |
| **Unattended qualification** | D-11R continuous-confinement scenarios across reboot and host network churn; recovery; P6.11 model-free Gate D; persistent-capsule unattended execution (residual R7) |
| **Vacation Day Test** | unchanged; later |

**D-11R** keeps every D-11 scenario that tests a *property* and drops the ones that test *pf mechanics*:

| Kept: tests a property | Dropped: tests pf mechanics |
|---|---|
| Guest root cannot reach host loopback, the LAN, private ranges or the host's own addresses (D-11 V3–V6 class), checked by probes inside the guest | Anchor placement, child contents, rules digest |
| A host listener started after the guest launched stays unreachable | lo0 skip/un-skip, latch, state kill |
| **Host network churn during active probes** (Docker network create/remove, Wi-Fi off/on, VPN up/down): denial holds throughout | Daemon cadence and attestation latency |
| Proxy loss means no egress; restore means egress (replaces stage 7) | Install and rollback of the package |
| Cross-capsule; credential separation; frozen tests; Git authority (unchanged) | uid-401 launchd agent checks |
| Guest Docker/Compose through the proxy | |
| Reboot, then a capsule starts with the same posture (V10 analogue) | |

The harness drives the runtime's existing operations from a `lockstep` test subcommand, or from one short script. **No lifecycle state machine and no stage persistence.** The mapping of each D-11 inventory line to kept or dropped is part of M5.

Shortest safe path to Caesura:

1. Owner decisions O1–O4 (§16).
2. X1 on this Mac (half a day).
3. Migration steps M1–M5 (§14).
4. D-11R on macOS, attended once.
5. Caesura P6.12 inputs (§17.1 of the Phase 6 handoff), then a Caesura run under O4. Phase 6 §17.4 already allows this as "an explicitly authorized, attended exploratory trial". It does not satisfy the final unattended Gate D criterion.
   - **"Attended"** means: the owner is present, sees the control pane, and can stop the run. The run has a finite provider budget.
   - **The boundary must still hold.** The engine runs with `BoundaryRequired`. `Kernel/HostBoundary.hs:54` proceeds without any check in `BoundaryNotRequired` mode, so attended mode alone would not enforce the boundary.

Unattended Caesura still needs the unattended qualification row. D-11 is not waived; it is replaced by D-11R only if the owner decides O3.

## 14. Dependency-ordered migration plan (U10-15)

| Step | Work | Depends on | Scope |
|---|---|---|---|
| M0 | Owner rolls back the installed v4.2 package (`d6-sec-rollback`). Confirm pf state, uid 401 and sudoers gone | O1 | owner, attended |
| M1 | Egress proxy per O5: public-allow + private-deny, optional allowlist, host-side resolve, HTTP and CONNECT, per-run ledger. The API-key serve mode is deleted (CP-3) | O5 | S (extend Python) / M (Haskell) |
| M2 | Capsule Runtime: `limactl` → QEMU (or Lima-qemu if X1 step 7 passes). `restrict=on` + guestfwd + hostfwd. `qemu-img` snapshots. Audit of launch arguments. `inspect network=restricted-proxy`. Account per O6 | X1, M1, O6 | M |
| M3 | `Kernel.HostBoundary` input from `inspect` (§10.1). Helper reply parsing through `Kernel.Capsule` (CP-4) | M2 | S |
| M4 | Delete §8 machinery and its `check-step` entries (CP-1, CP-2, D-9, D-10) | M2, M3 | S (mostly deletion) |
| M5 | D-11R harness: one Haskell or small shell driver over the runtime ops. **No new lifecycle state machine** | M2 | S–M |
| M6 | Linux X1 + D-11R (a Linux host or CI VM with KVM) | M5 | S |
| M7 | Windows X1-W | Windows host | S, later |
| Later | D-1 (helper → Haskell subcommand) with D-2, D-3, D-4, D-6, D-7, D-11 | after beta | L |

Full regression runs are required only from M2 onward, where application behaviour changes.

## 15. Qualification evidence invalidated (deliverable 15)

| Evidence | Status after migration |
|---|---|
| D6-SEC v3/v4/v4.1/v4.2 package qualification, D-11 runs 1–2, stage-7 fault results, install records | Historical only; describes a removed backend |
| VM-1 network measurements (D4, LAN exposure, `lan-exception`) and the Phase 5 capsule-runner/vm/lan/recovery checks (`check-capsule-*`) | Must be re-run against the QEMU backend. They are not carried forward |
| Capsule snapshot semantics (APFS clones) | Re-qualify with `qemu-img` |
| Engine, ledger, model-free Work Unit acceptance, role workflow, provider container / subscription auth / native renewal (C-P4.L.N, stabilization S1–S4) | **Still valid**: backend-independent, or the unchanged provider path |
| Brigid VM-1 acceptance | Historical record of the Lima backend. Not reproduced |
| Phase 4 runner/provider checks (`check-live-proxy`, `check-live-runner`, `check-runner*`, `probe-egress-allowlist`) | Rerun after M1 if the proxy changes. Invalid for the changed proxy until then |

## 16. Owner decisions required (deliverable 16)

| # | Decision | Recommended answer |
|---|---|---|
| **O1** | Adopt the restricted-network QEMU backend direction and stop all work on the pf/v4.2 boundary (including roll back of the installed package at M0). Equivalently: confirm that the mandatory Docker account, the Docker organisation-policy override, and the SSA's "not for highly secure systems" disclaimer rule out Docker Sandboxes | **Yes** |
| **O2** | Authorize X1: unprivileged `brew install qemu` on this Mac and one disposable synthetic experiment (§4.3). Includes a small CONNECT proxy for the experiment | **Yes**: this is the single experiment that decides the direction |
| **O3** | Replace the D-11 matrix with D-11R (backend-neutral scenarios, §13). D-11 is not waived: the pf-specific scenarios simply no longer have a subject | **Yes**, after X1 passes |
| **O4** | Sequencing: after D-11R passes on macOS, allow an **attended exploratory** Caesura first milestone under Phase 6 §17.4, with `BoundaryRequired` and a finite budget, before the unattended qualification row completes. This is not Gate D. Unattended Caesura stays gated | **Yes** |
| O5 | Choose the egress proxy, which becomes the network boundary. Options: **(a)** extend the existing Python `egress-proxy` passthrough (S; keeps an unapproved language in a trusted component, audit D-5); **(b)** rewrite it as a `lockstep` Haskell subcommand (M; one stack, one implementation for provider and capsules); **(c)** adopt smokescreen (Go; no official Windows build; adds a binary dependency). Also record the guest-side `guest-exec` Python exception | **(b)**. X1 uses (a) unchanged |
| O6 | Process isolation for QEMU: run capsules under a dedicated unprivileged account (keeps v4.2's blast-radius limit; one-time admin setup) or as the owner's uid (no admin at all; a VM escape reaches the owner's files) | Owner's call. Implementer leans **dedicated account on macOS/Linux** for unattended use |

If X1 fails, the fallback (§7.7: vz with a FileHandle NIC and a minimal Lockstep forwarder) returns to the owner as a decision. The pf design is not resumed.

## 17. Independent review disposition

`review.md` verdict: **ACCEPT WITH CHANGES**. Every finding was applied in this revision:

| Finding | Change |
|---|---|
| H1 | guestfwd uses the per-connection `cmd:` form, not the `tcp:` form. X1 adds 20 concurrent downloads and a proxy restart (§4.3) |
| H2 | QEMU/libslirp blast radius disclosed (§3, §7.6); new decision O6 |
| H3 | `ipv6=off`, `-nodefaults`, `-monitor none`, a single netdev; guarantee claims reworded as design pending X1; the `inspect` audit is an admission precondition only, and guest-side probes qualify (§0, §1, §7.3) |
| M1 | Fixed SSH configuration with forwarding off (§7.4) |
| M2 | Default egress is public-allow + private-deny (today's posture), the allowlist is optional, and the proxy-only limitations are listed (§7.5) |
| M3 | X1 reuses the existing proxy. The proxy choice became O5 with three options |
| M4 | Docker Sandboxes rationale narrowed to the account, org-policy override and SSA disclaimer; the owner confirms in O1 |
| M5 | D-11R kept/dropped mapping; network churn added; no state machine (§13) |
| M6 | O4 cites Phase 6 §17.4, defines "attended", requires `BoundaryRequired`; P6.11 regressions in the dogfood row |
| L1 | Install lines counted; the 9,600 qualification figure marked as an estimate (§0) |
| L2 | Deliverable 2 mapped |
| L3 | Windows guestfwd marked Unknown (§3) |
| L4 | X1 outcomes for steps 3 and 5 defined |
| L5 | Phase 4 runner/provider checks added to §15 |

## Acceptance criteria map

| ID | Where |
|---|---|
| U10-01 | §1 |
| U10-02 | §2, `inventory.md` (deliverable 2, the responsibility map: `inventory.md` §3, summarised in §8–§9) |
| U10-03 | §3, §5 |
| U10-04 | §3, `research-docker-sandboxes.md` |
| U10-05 | §3, §4.1 |
| U10-06 | §3, §4.3, `research-lima-qemu.md` |
| U10-07 | §4: E-L run; others BLOCKED/NOT_RUN with reasons |
| U10-08 | §3 dispositions |
| U10-09 | §10 |
| U10-10 | §8 |
| U10-11 | §11, `conformance-audit.md` |
| U10-12 | §12 |
| U10-13 | §13 |
| U10-14 | `review.md` (ACCEPT WITH CHANGES: H1–H3, M1–M6 and L1–L5 applied in this revision; see §17) |
| U10-15 | §14, §15 |
