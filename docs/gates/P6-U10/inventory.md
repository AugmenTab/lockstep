# Dev Capsule execution & security: architectural inventory

Repository: /Users/tab/personal/lockstep, branch phase-6, HEAD acd333e (2026-12-02). Read-only survey.
Line counts are `wc -l` (comments included; these files are heavily commented, often 30-50 % header/comment).
"Guess" marks an estimate or inference not verified line by line.

Classification key: **U** Universal Lockstep responsibility · **B** Execution-backend responsibility ·
**M** Platform-specific (macOS) · **Q** Qualification-only · **R** Potentially redundant · **X** Candidate for removal.
Runs-as: owner = the owner's macOS user (tab); root; 401 = `_lockstep_capsule` (uid/gid 401, via sudo); guest = inside
the Lima VM; ctr = inside a Docker container (OrbStack).

---

## 1. Component table

### 1.1 Haskell (production, `src/` and `app/`)

| Path | Lines | Runs as | Long-running | Purpose | Class |
|---|---:|---|---|---|---|
| src/Lockstep/Kernel/Capsule.hs | 418 | ctr (service) | no | Typed vocabulary of the capsule runtime (names, ops, profiles, VM status, outcomes, refusals, reply parser). Mirrors `scripts/capsule-runtime`'s words. | B (vocabulary would be backend-neutral) |
| src/Lockstep/Kernel/Runner.hs | 298 | ctr | no | Pure run rules: RunSpec, limits, role kinds, outcomes. | U |
| src/Lockstep/Kernel/HostBoundary.hs | 80 | ctr | no | Pure fail-closed decision: BoundaryRequired + attestation → Proceed / HoldAtSafeBoundary; `parseAttestation` of `host-boundary-effective`'s line. | U (decision) + M (parser of a pf-specific script's line) |
| src/Lockstep/Effects/HostBoundary.hs | 152 | ctr | no | Runs the attestation script (`attest`) or asks the helper over the signed runner channel (`attestThroughRunner`). | B/M |
| src/Lockstep/Effects/HelperRunner.hs | 327 | ctr | no | Runner-channel client: prepare run dir, sign request, wait for signed result, cancel, attest exchange. | B (helper transport) |
| src/Lockstep/Foundation/RunnerProtocol.hs | 156 | ctr | no | Runner request/result wire format; ops `RunOp profile`, `CancelOp`, `AttestOp`. | B |
| src/Lockstep/Application/CapsuleStatus.hs | 169 | ctr | no | Reads helper's `runner/capsule-status` for operator pages; stop a capsule run. | B (display is U) |
| src/Lockstep/Effects/Provider/Claude.hs | 447 | ctr | no | Claude CLI adapter (argv, model/effort, role instructions) incl. capsule mode (`--tools ""` + bridge). | U (adapter) / B (capsule argv) |
| src/Lockstep/Effects/Provider/Live.hs | 31 | ctr | no | Wires live/capsule role adapters. | U |
| src/Lockstep/Application/EngineWorker.hs (boundary part) | ~70 of 329 (guess) | ctr | worker thread | `boundaryFromEnvironment`, `enginePassAttested`: re-attest before each pass/step/role; hold on loss. | U (hold semantics) |
| app/lockstep/Main.hs (capsule/boundary part) | ~40 of 993 (guess) | ctr | no | `lockstep boundary check` subcommand; capsule-mode wiring of live roles. | U |
| src/Lockstep/Effects/Process.hs | 308 | ctr | no | Direct (no shell) bounded process runner; used by `attest`. | U |
| src/Lockstep/Effects/Executor.hs, Application/Executor.hs, Application/Sandbox.hs, Persistence/Sandbox.hs | 64+197+180+124 = 565 | ctr | no | Ledger **effect** executor and simulated sandbox destination (C-P2.x). Not related to capsules despite the name. | U (out of capsule scope) |
| src/Lockstep/Foundation/ControlProtocol.hs, InstallProtocol.hs, SystemConfig.hs | 383+135+177 = 695 | ctr | no | Control-pane signed protocol (HMAC keys, request ids), install/upgrade ops, DB config. RunnerProtocol reuses ControlProtocol's key/ids. | U |

Haskell tests touching capsule/boundary/runner: test/capsule/* (342), test/integration/{BoundaryHold,HelperRunner,LiveAdapter,ProcessRunner,SupervisorAttestation,R5Admission,CancelLiveness}Test.hs, test/u8c-admission/Main.hs (131), test/unit/{HelperAttestation,RunnerProtocol,HostBoundary,Runner}Test.hs, fixtures/host-boundary/*.txt — **2,410 lines** counted (CancelLiveness, LivenessPage not counted).

### 1.2 Production runtime scripts

| Path | Lines | Lang | Runs as | Long-running | Purpose | Class |
|---|---:|---|---|---|---|---|
| scripts/control-helper lines 1-1108 | 1,108 | bash | owner | **yes** (nohup from `./lockstep`, not launchd) | Control-pane helper: signed request loop, lifecycle, install/upgrade, hand-over, project folders. Hand-rolled HMAC-SHA256 in bash (lines 181-207). | U |
| scripts/control-helper lines 1109-2111 | 1,003 | bash | owner | same process (`--runner`) | Runner channel: Docker container runs (Phase 4), API-key live runs (egress-proxy `serve`), native subscription runs (egress-proxy `passthrough`), provider-auth init/login (Docker volume), attest-boundary answer, capsule dispatch. | B |
| scripts/capsule/helper-capsule.sh | 788 | bash (sourced by control-helper) | owner (calls runtime via `sudo -n -u _lockstep_capsule` in v2) | in helper | Capsule mode: config v1/v2, `caprt`, boundary-path check, per-run admission, exchange dirs, tree/output collect, live capsule runs. | B (+M for v2 sudo/uid path) |
| scripts/capsule/boundary-lib.sh | 266 | bash (sourced) | owner | no | v2 config parsing; runtime-release trust, state/exchange ownership, host-agent uid check (ps), `bl_attestation_decision` (bash twin of `parseAttestation`), `bl_boundary_attest`. | M |
| scripts/capsule-runtime | 1,167 | bash | owner (v1) / **401 via sudo** (v2, root-owned installed copy) | `serve` per live invocation | Lima VM lifecycle (provision/start/stop/snapshot/restore/destroy/reconfigure), template audit, pinned image, SSH control-port allocation 47400-47431, release-manifest verification, git-bundle import, push/pull/export (tar safety), exec-argv, bind/serve tool channel. Also a `fixture` backend via `docker exec`. | B (Lima-specific) |
| scripts/capsule/guest-exec | 255 | python3 | guest | no | Guest side of one bridged tool call; cancel. | B |
| scripts/capsule/lima-capsule.yaml | 58 | yaml | — | — | The only VM template (vz, no mounts, no port forwards, hostLoopback false, Docker in guest). | B/M (vz = macOS) |
| scripts/capsule/lima-capsule-images-v1.yaml | 3 | yaml | — | — | Legacy unpinned v1 image for pre-existing capsules. | R |
| scripts/capsule-preflight | 348 | bash | owner | no | Pre-transaction checks: config, VM, guest Docker, toolchain, provider image, host listener exposure, host boundary, host-agent uid. | U (preflight idea) / B+M (contents) |
| scripts/capsule/lan-exposure | 184 | bash | owner | no | Parses macOS `netstat -anv`; owner's expiring LAN exception (attended v1 heuristic). | M, R (superseded in v2 by pf) |
| scripts/capsule/exposure-decision.sh | 28 | bash | owner | no | Chooses heuristic vs attested pf for host-network-exposure. | M, R |
| scripts/capsule/host-boundary-effective | 319 | bash | owner | no | **The** attestation: reads root snapshot; checks pf enabled, anchor reach/order, no bypass/translation, no skipped interface (lo0), rules digest + uid, table, boot-session freshness. | M |
| scripts/capsule/host-boundary | 105 | bash | owner | no | Older attestation reading pfctl directly; preflight comment (line 259) says this Mac refuses unprivileged pfctl. No production caller found (only scripts/lib/check-host-boundary). | M, **X** |
| scripts/capsule/pf-enforce (→ /usr/local/libexec/lockstep-pf-enforce) | 383 | bash | **root** | **launchd** com.lockstep.pf-enforce, RunAtLoad + every 30 s | Keeps child anchor `com.apple/100.lockstep` loaded and lo0 un-skipped (options-only load); latch, boot-scoped state in /var/db/lockstep; state kill after recovery; `--remove`. | M |
| scripts/capsule/pf-attest-helper (→ /usr/local/libexec/lockstep-pf-attest) | 186 | bash | **root** | **launchd** com.lockstep.pf-attest, every 15 s | Read-only pf snapshot to /var/db/lockstep/pf-attestation with boot-session id. | M |
| scripts/runner/provider/egress-proxy | 1,106 | python3 | ctr (per live run) | **per run** container | API-key mode: holds credential, admits only /v1/messages, model/max_tokens/tools policy, budget ledger, one conversation per run. Native mode: `passthrough` host allowlist (egress-hosts) incl. renewal host platform.claude.com. | B (credential proxy + egress policy) |
| scripts/runner/provider/capsule-bridge | 296 | python3 | ctr (inside provider container) | per run | stdio MCP server; each tool call → request file executed by `capsule-runtime serve` in the capsule. | B |
| scripts/runner/provider/agent-entry | 86 | bash | ctr root w/ 4 caps → uid 2000000000 | per run | Two-identity split CLI vs tools in the provider container. | B |
| scripts/runner/provider/tool-shell | 28 | bash | ctr | per run | Tool shell under tool identity. | B |
| scripts/runner/provider/Dockerfile | 44 | Dockerfile | — | — | Pinned Claude Code 2.1.312 provider image. | B |
| scripts/provider-image, scripts/lib/provider-clis | 13+2 | bash | owner | no | Builds/pins provider image. | B |
| scripts/lib/bounded | 89 | bash | owner | no | Deadline wrapper (used by boundary-lib and qualification). | U |
| scripts/service (boundary_args ~25 of 379, guess) | 379 | bash | owner | starts service ctr | Service container; for v2 config sets LOCKSTEP_HOST_BOUNDARY_TRANSPORT=runner / _CONFIG digest. | U (rest) / M (boundary env) |
| lockstep (root launcher) | 511 | bash | owner | starts helper | Starts control-helper via nohup (lines 325, 328). | U |
| scripts/lockstep | 28 | bash | owner | no | Host wrapper → scripts/service. | U |

### 1.3 Install / upgrade / rollback (attended, privileged)

| Path | Lines | Runs as | Purpose | Class |
|---|---:|---|---|---|
| scripts/capsule/d6-sec-install-part1 | 287 | **sudo** | dscl user+group 401, dseditgroup membership, shared tree, root release, sudoers drop-in, sudo-boundary tests; `--session-check`. | M |
| scripts/capsule/d6-sec-install-part2 | 394 | **sudo** | pf child load, digests, /etc/lockstep conf, pf-enforce + newsyslog install, --check/--apply/--check, P2 snapshot, owner record, attest helper, 2 LaunchDaemons bootstrap, attestation PASS. Auto-rollback on stop. | M |
| scripts/capsule/d6-sec-update8b-install | 384 | **sudo** | v4.1→v4.2 upgrade (control-port pass rules, new digests, helper), root-only stage /var/db/lockstep-update8b, revert on failure, smoke test. | M |
| scripts/capsule/d6-sec-rollback | 321 | **sudo** | Network rollback (bootout+disable daemons, empty child, re-skip lo0), `--uninstall`, `--uninstall-all` (Part 1 too). | M |
| scripts/capsule/install-runtime | 112 | **sudo** | Root-owned release at /usr/local/libexec/lockstep with manifest; staged swap; `--rollback`. | M |
| scripts/capsule/install-boundary-dirs | 88 | **sudo** | /Users/Shared/lockstep/{cvm-boundary,cvm-boundary-home,cvm-exchange} ownership/modes. | M |
| docs/gates/P6-U8B/files/com.lockstep.capsule (current pf anchor v4.2) | 24 | — | 16-entry `<lockstep_private>` table, 2 lo0 control-port pass rules, 2 uid blocks. | M |
| docs/gates/P6-U7/files/com.lockstep.capsule (v4.1 anchor) | 8 | — | Previous anchor (kept for revert). | R |
| docs/gates/P6-U7/files/com.lockstep.pf-{enforce,attest}.plist | 19+20 | — | LaunchDaemons. | M |
| docs/gates/P6-U7/files/lockstep-pf-enforce.newsyslog.conf, pf-enforce.conf.template | 3+5 | — | Log rotation, enforcement config. | M |
| docs/gates/P6-U6A/files/lockstep-capsule.sudoers | 20 | — | `tab ALL=(_lockstep_capsule) NOPASSWD: …/capsule-runtime --state /Users/Shared/lockstep/cvm-boundary *`. | M |
| docs/gates/P6-U6A/files/e-u6a-1-snapshot.sh | 56 | **sudo** | P0/P2/R pf snapshots used by runbook and rollback. | M/Q |

### 1.4 Qualification-only

| Path | Lines | Runs as | Purpose | Class |
|---|---:|---|---|---|
| scripts/capsule/d6-sec-qualify | 921 | owner + sudo | Qualification lifecycle (start/observe/resume/status/abandon/export), noninteractive mode, record, sealing, export scan. | Q, M |
| scripts/capsule/d6-sec-update8b-run | 78 | owner + sudo | Older "one command"; header says superseded by d6-sec-qualify. | Q, **R/X** |
| scripts/capsule/d6-sec-update8b-prepare | 125 | owner | Unprivileged preparation, package-manifest check, `--write-manifest`. | Q |
| scripts/capsule/d6-sec-update8b-qualify | 115 | owner (+sudo via D-11) | Runs D-11 attended / post-reboot. | Q |
| scripts/capsule/d6-sec-same-boot | 108 | owner + `sudo -n` | V10S same-boot checks; launchctl kickstart of attest daemon. | Q, M |
| scripts/capsule/capsule-control-smoke | 196 | owner→401 | Disposable capsule controllability smoke (D-11 prerequisite). | Q |
| scripts/capsule/host-state-baseline | 193 | owner + `sudo -n` | Before/after host facets (boot, containers, VMs, pf, InternetSharing, ALF). | Q, M |
| scripts/capsule/u8c-admission | 117 | owner | Real Supervisor admission scenario (V21) with disposable capsules. | Q |
| scripts/lib/check-d11-host | 1,159 | owner + **sudo** (80 sudo mentions) | D-11: 8 stages incl. policy-loss fault injection, IPv6, control-port probes, reboot checks. | Q, M |
| scripts/lib/{d11-lib.sh 162, d11-evidence-lib.sh 307, d11-inventory.tsv 74, qualification-lib.sh 675, evidence-seal.sh 55} | 1,273 | owner | D-11 vocabulary/decisions, mandatory inventory, record decisions, evidence sealing. | Q |
| scripts/lib model-free capsule/boundary checks (34 files: check-capsule-{boundary 1039, bridge 226, e2e 80, lan 259, recovery 188, runner 467, template 145, vm 404}, check-host-boundary* (8 files, 1,093), check-pf-{enforce 324, attest-helper 193}, check-d6-sec-* (4 files, 1,200), check-d11-lib 274, check-qualification-lib 441, check-qualify-noninteractive 684, check-r5-admission 97, r5-scenario 93, check-state-dir-u8a 179, check-sudoers-env 115, check-preflight-exposure 80, check-evidence-seal 81, check-boundary-fixture 40, capsule-e2e-in-container 19, u8c-admission-in-container 26) | 7,747 | owner / dev ctr | Regression fixtures for every script above. | Q (most also M) |
| scripts/lib Phase-4 runner/provider checks & probes (26 files: check-live-* 8 files 2,430, check-runner 293, check-runner-paths 130, check-real-renewal 122, check-refused-hosts 39, check-service-boundary 72, live-* probes/stand-ins 14 files 1,511, probe-egress-allowlist 137) | 4,734 | owner / ctr | Container runner, egress proxy, renewal, impersonation, memory-thief, isolation checks. | Q (backend) |
| scripts/runner/scripted-role | 117 | ctr/guest | Model-free role stand-in for deterministic suite. | Q/U |

Design/gate docs (not code): docs/gates/P6-U7/d6-sec-v4.md 261, d11-plan-v4.md 47, P6-U8A/state-relocation.md 241, P6-U8B/control-channel-analysis.md 161, P6-U8C/{operator-procedure 291, residuals 92, obligations 88, supervisor-attestation 132}, plus review/decision files. 43 of 593 commits on this branch touch the host-boundary set alone (scripts/capsule, HostBoundary*.hs, check-d11-host, qualification-lib, docs/gates/P6-U3..U8C, P6.10); 80 touch the wider capsule/runner/lib set.

---

## 2. Totals

**Production Haskell, capsule/boundary/runner** (whole files): Kernel/Capsule 418 + Kernel/Runner 298 + Kernel/HostBoundary 80 + Effects/HostBoundary 152 + Effects/HelperRunner 327 + RunnerProtocol 156 + CapsuleStatus 169 + Provider/Claude 447 + Provider/Live 31 = **2,078**; plus ~110 lines (guess) inside EngineWorker/Main. Strictly capsule+host-boundary: 819 (Capsule, HostBoundary ×2, CapsuleStatus). The other scoped modules (Process, Executor ×2, Sandbox ×2, Control/Install protocol, SystemConfig = 2,263) are universal and not capsule-specific.

**Production shell/python (runtime)**: control-helper runner half 1,003 + helper-capsule.sh 788 + capsule-runtime 1,167 + capsule-preflight 348 + boundary-lib 266 + exposure-decision 28 + lan-exposure 184 + host-boundary 105 + host-boundary-effective 319 + pf-enforce 383 + pf-attest-helper 186 + guest-exec 255 + lima yaml 61 + provider dir (Dockerfile 44, agent-entry 86, capsule-bridge 296, egress-proxy 1,106, tool-shell 28) + provider-image/clis 15 + bounded 89 = **6,757** (of which python 1,657: egress-proxy, capsule-bridge, guest-exec). Root/macOS-boundary subset (pf-enforce, pf-attest-helper, host-boundary*, boundary-lib, lan-exposure, exposure-decision) = 1,471.
**Production install/upgrade/rollback**: 6 scripts = **1,586** lines + 155 lines of packaged config files (anchors, plists, newsyslog, conf template, sudoers, snapshot script).
**Qualification-only shell**: scripts/capsule qualification 1,853 + D-11/qualification libs 2,432 + capsule/boundary model-free checks 7,747 + Phase-4 runner/provider checks 4,734 + scripted-role 117 = **16,883**. The D6-SEC (macOS host boundary) part alone ≈ 1,853 + 2,432 + ~5,300 (guess: the host-boundary/pf/d6-sec/qualification checks among the 7,747) ≈ **9,600**.
Haskell tests: 2,410.

**Privileged components**: runtime: 2 root daemons (lockstep-pf-enforce, lockstep-pf-attest) + 1 sudo transition (owner→uid 401 for the root-owned installed capsule-runtime, via /etc/sudoers.d/lockstep-capsule). Admin scripts run with sudo: 6 (install-part1, install-part2, update8b-install, rollback, install-runtime, install-boundary-dirs) + e-u6a-1-snapshot.sh. Qualification using sudo: 5 (d6-sec-qualify, d6-sec-update8b-run, check-d11-host, d6-sec-same-boot `-n`, host-state-baseline `-n`). **Total: 3 privileged runtime pieces, 14 privileged scripts.**

**Long-running processes**: control-helper (owner, nohup; 1); 2 launchd daemons (root, 30 s / 15 s intervals); per capsule a Lima host agent + VZ VM process as uid 401 (2 capsules: Engineer + verify); `capsule-runtime serve` per live invocation (401); per live run an egress-proxy container + provider container; plus universal service and PostgreSQL containers and the Docker daemon (OrbStack). **Lockstep-specific long-running helpers: 3 (helper + 2 daemons) + 2 host agents + per-run serve/proxy.**

**macOS-specific mechanisms (21)**: (1) pf child anchor `com.apple/100.lockstep` reached via Apple's `anchor "com.apple/*"`, must be first child; (2) uid-matched pf rules + `<lockstep_private>` 16-entry table + `to (self)` blocks; (3) lo0 un-skip by options-only pf load (and re-skip on remove); (4) dependency on pfd holding pf enabled / InternetSharing re-skipping lo0 (D-11 run 2 FAIL cause; R2 Docker churn re-skips lo0); (5) state-kill after recovery; (6) 2 LaunchDaemons in /Library/LaunchDaemons (bootstrap/bootout/enable/kickstart); (7) newsyslog.d config; (8) dscl hidden account+group `_lockstep_capsule` 401 and dseditgroup owner membership (needs re-login or `sudo login -f`); (9) sudoers.d drop-in + visudo, env_reset/!env_keep/secure_path; (10) root-owned release /usr/local/libexec/lockstep + release-manifest digest pinned in config; (11) /var/db/lockstep boot-scoped state (+ /var/db/lockstep-update8b stage); (12) kern.bootsessionuuid boot scoping (7 files); (13) /Users/Shared/lockstep shared tree with group 0750 exchange; (14) ACL checks via `ls -lde`; (15) macOS `netstat -anv` listener format; (16) Lima `vmType: vz` (Virtualization.framework), user-mode net `hostLoopback: false`; (17) Lima SSH control ports 47400-47431 on lo0 passed by pf; (18) 104-byte Unix socket path limit (`~/.lockstep-q`); (19) host-agent uid verification via ps; (20) BSD `stat -f` fallbacks + bash 3.2 workarounds (`self_pid`); (21) Application Firewall / InternetSharing reads (qualification only). **No codesign checks exist** (grep for `codesign` in scripts/ and src/ found none).

**Installation operations and admin interactions**
- Manual runbook d6-sec-v4.md §C: P0 1 sudo line; Part 1 14 sudo lines (7 dscl, 1 dseditgroup + logout/login, install-boundary-dirs, install-runtime, sudoers install, visudo, sudo -k, positive test); Part 2 18 sudo lines (pfctl ×5, mkdir, 4 installs, pf-enforce ×3, snapshot, 2 plist installs, 2 launchctl bootstrap). §F rollback 7 sudo lines + Part 1 removal. **~33 sudo operations to install, ~7+ to remove.**
- Scripted: install-part1 = 1 sudo password + 1 session refresh (`sudo login -f` or logout) + `--session-check`; install-part2 = 1 sudo; update8b-run = 1 sudo (install) + ≥1 more in D-11 (it runs `sudo -k` as a control and reads pf with sudo; re-prompts when the timestamp expires); d6-sec-qualify attended = sudo install + ≥1 D-11 sudo + 2 owner observations (V16, V0d y/n) + 1 deliberate reboot + `resume` (post-reboot V10). Rollback = 1 sudo. **Minimum for a fresh install+qualification: ~6 admin authentications/interactions + 1 reboot (guess at the lower bound; sudo re-prompts depend on timing).**

**Runtime dependencies**: Lima (limactl ≥ 2.3.0, vz), Docker (OrbStack Docker Engine 29.4 per scripts/service) for service, PostgreSQL container, runner/provider containers and egress networks; Docker Engine inside each guest; Ubuntu 24.04 cloud image (pinned digest); pinned Claude Code CLI 2.1.312 (npm tarball, SHA-512 checked) in a Debian bookworm image with python3/git; host python3 is NOT needed (guest-exec/bridge/proxy run in guest/containers); host tools: bash 3.2, pfctl, ifconfig, launchctl, dscl, dseditgroup, visudo, sudo, netstat, shasum/sha256sum, git (bundle), tar, rsync (guest), ssh (via Lima). openssl is only a build-stage dependency of the provider image (no host openssl use found in production scripts).

**Duplicate implementations of the same responsibility**
1. Attestation decision parsed twice: Haskell `Kernel.HostBoundary.parseAttestation` and bash `bl_attestation_decision` (boundary-lib.sh), kept equal by a shared fixture table (test/fixtures/host-boundary/attestation-decisions.txt).
2. Seven attestation/admission paths over one pf state: `host-boundary` (direct pfctl, unused), `host-boundary-effective` (snapshot), `pf-enforce --check` (root, own digests), `pf-attest-helper` (snapshot producer), Supervisor `attest` (script) vs `attestThroughRunner` (signed helper answer), helper per-run `capsule_run_admission`, preflight `host-boundary` line, plus `lockstep boundary check` / u8c `--check-only`.
3. pf rule/table digests computed in four places (runbook, install-part2, pf-enforce, host-boundary-effective/record).
4. Host exposure: `lan-exposure` netstat heuristic vs pf `to (self)`/private blocks (exposure-decision picks one).
5. Execution paths in the helper: Docker container runs, API-key live (proxy `serve`), native live (`passthrough`), capsule v1 (as owner), capsule v2 (sudo→401), capsule live (MCP bridge); capsule-runtime also has a `fixture` docker-exec backend.
6. HMAC-SHA256 hand-written in bash (control-helper 181-207) vs crypton HMAC in Haskell (ControlProtocol/HelperRunner).
7. Boundary-path checks in helper (`capsule_boundary_check`) and in preflight (`host-boundary-runtime`, lines 308-341) — partly shared via bl_*.
8. Install paths: manual runbook §C, d6-sec-install-part1/2, update8b-install (v4.1→v4.2) and install-runtime; qualification drivers d6-sec-update8b-run (self-declared superseded) and d6-sec-qualify.
9. GNU/BSD `stat` mode/uid helpers re-defined in at least 6 scripts (control-helper `mode_of`, host-boundary, boundary-lib `bl_*`, capsule-runtime `r_*`, pf-attest-helper, pf-enforce).
10. VM templates v1 (floating image) and v2 (pinned) both supported.

---

## 3. Responsibility map

"Gone" = would disappear if the execution backend natively provided (a) VM isolation, (b) outside-guest egress policy, (c) a credential proxy. "Stays" = remains a Lockstep responsibility (possibly re-targeted). "Shrinks" = reduced to a thin adapter.

| Responsibility | Files | With such a backend |
|---|---|---|
| **Haskell domain interfaces** | Kernel/Runner.hs, Kernel/HostBoundary.hs (`boundaryDecision`, `HoldAtSafeBoundary`), EngineWorker re-attestation, Kernel/Capsule.hs vocabulary, Provider/Claude.hs adapter | **Stays**: fail-closed hold at safe boundaries, run limits, role adapters. `parseAttestation` becomes "parse the backend's policy status"; Capsule vocabulary renamed to a backend-neutral sandbox vocabulary. |
| **Execution backend interface** | Effects/HelperRunner.hs, Foundation/RunnerProtocol.hs, Application/CapsuleStatus.hs, control-helper runner half, helper-capsule.sh dispatch | **Shrinks** to a client of the backend's API (create/start/exec/snapshot/destroy/status). The signed file-channel to a host helper is only needed if a host-side process must remain. |
| **Host helper** | control-helper (2,111), helper-capsule.sh (788), boundary-lib.sh (266), lockstep launcher | Control-pane half (1,108) **stays** (universal). Runner/capsule half **shrinks/gone** (~2,000 lines). |
| **Privileged runtime** | installed capsule-runtime release (root-owned, run as 401), sudoers drop-in, `_lockstep_capsule` account, /Users/Shared tree, exchange group | **Gone** (the uid exists only so pf can match its traffic). |
| **Firewall / networking** | pf-enforce, pf-attest-helper, anchors, plists, newsyslog, /var/db/lockstep, lo0 un-skip, control-port pass rules, lan-exposure, exposure-decision, capsule-runtime SSH-port allocation | **Gone** (all 1,471 + config). Replaced by declaring the backend's egress policy. |
| **Credential handling** | egress-proxy (1,106), agent-entry, tool-shell, provider Dockerfile, control-helper provider-auth init/login + egress-hosts/renewal host, capsule-bridge (296) | Credential proxy/allowlist **gone** if the backend supplies it; the two-identity container split goes if the agent runs where the credential is not reachable from tools. Budget/token ledger (in egress-proxy) is a **Lockstep** policy (guess: would need a home if the backend proxy does not meter tokens). capsule-bridge stays only if the provider CLI still runs outside the VM. |
| **Workspace projection & result import** | capsule-runtime import (git bundle), push (tar/rsync, keep-ignored), pull/export (tar safety: regular files only, size caps), helper-capsule.sh exchange/collect/take_tree (protected files kept, .git excluded), guest-exec | **Stays** as a Lockstep responsibility (what goes in, what comes back, protected files, no .git). The exchange-dir/group-0750 machinery for crossing uid 401 is **gone**. |
| **Attestation & admission** | host-boundary, host-boundary-effective, pf-attest-helper snapshot, Effects/HostBoundary attest/attestThroughRunner, helper capsule_admission_decision, preflight host-boundary lines, `lockstep boundary check` | Mostly **gone**; replaced by a backend policy-status query feeding the existing `boundaryDecision`. host-boundary is removable now. |
| **Qualification tooling** | d6-sec-qualify, update8b-*, same-boot, host-state-baseline, capsule-control-smoke, u8c-admission, check-d11-host, d11/qualification libs, ~5,300 lines of D6-SEC model-free checks | D6-SEC/D-11 tooling (~9,600 lines) **gone**; a much smaller backend-acceptance test (egress denied to host/LAN, credential not readable from guest, workspace round-trip) would replace it (guess). Phase-4 runner/provider checks (4,734) shrink with the proxy. |
| **Install / upgrade / rollback** | d6-sec-install-part1/2, update8b-install, rollback, install-runtime, install-boundary-dirs, runbook §C/§F | **Gone** (1,586 lines + ~33 sudo operations + reboot qualification). |

---

## 4. Dependency notes

- `./lockstep` → nohup `scripts/control-helper` (owner). With `--runner`, the helper sources `scripts/capsule/helper-capsule.sh`, which sources `boundary-lib.sh` (→ `scripts/lib/bounded`).
- Service container (`scripts/service`) mounts the runner dir and, for a v2 config, sets `LOCKSTEP_HOST_BOUNDARY_TRANSPORT=runner` + config digest → EngineWorker `boundaryFromEnvironment` → `attestThroughRunner` → helper `execute_attest` → `capsule_admission_decision` → `bl_boundary_attest` → `host-boundary-effective` → reads `/var/db/lockstep/pf-attestation` written by root `pf-attest-helper` (launchd 15 s). Freshness limit 60 s and boot-session match, so the chain fails closed if the daemon stops.
- Policy itself is kept by root `pf-enforce` (launchd 30 s), which requires pf already enabled by pfd; it never enables pf. After a reboot with pf disabled (D-11 run 2), attestation refuses and no capsule runs.
- Helper v2 → `sudo -n -H -u _lockstep_capsule /usr/local/libexec/lockstep/scripts/capsule-runtime --state /Users/Shared/lockstep/cvm-boundary …` (sudoers rule) → `limactl` (host agent as 401) → guest via SSH on 127.0.0.1:47400-47431 (passed by the anchor's two lo0 rules) → `/opt/lockstep/guest-exec` (python in guest).
- Live capsule run: helper starts provider container (agent-entry, CLI with `--tools ""` + capsule-bridge MCP) + egress container (egress-proxy passthrough/serve) on a per-run internal network; bridge writes request files → `capsule-runtime serve` (401) executes in the guest → results back.
- The boundary config (`capsule/config` v2) binds: runtime-release digest (from install-runtime), host-boundary rules digest (from install-part2 / update8b-install), boundary uid, exchange dir. Any upgrade of the runtime or rules requires the owner to update this file and the host-boundary record together.
- d6-sec-update8b-install and install-part2 depend on package-manifest digests (docs/gates/P6-U7, P6-U8A, P6-U8B package-manifest.md) and the git blob ids at the package commit; `d11-lib.sh` is itself a manifest file, hence the separate `d11-evidence-lib.sh` (Update 9C note).
- Qualification depends on: installed package, Docker (owner container for network checks), disposable boundary capsules, sudo (pf reads + fault injection), a deliberate reboot for V10.
- Haskell ↔ bash coupling: Kernel/Capsule texts are checked against capsule-runtime's words; parseAttestation ↔ bl_attestation_decision via a shared fixture; RunnerProtocol ↔ control-helper's request/result format and bash HMAC.
