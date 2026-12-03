# Research: Docker Sandboxes (`sbx`) as a Lockstep Dev Capsule backend

Date: 2026-12-02. Method: WebFetch/WebSearch of public vendor documentation only. Nothing was installed or run,
so no claim below is "Demonstrated". Dispositions: **Documented** (vendor docs state it), **Unsupported** (docs
state it is not available), **Unknown** (docs silent or contradictory), **Not applicable**.

Caveats on sources: all sources are Docker's own docs/blog. Quotes were taken through a summarising fetch
tool; treat wording as near-verbatim and re-check the exact sentence at the URL before citing it in a gate
packet. Docs for the *legacy* Docker Desktop `docker sandbox` command (now 404) are NOT used as evidence for `sbx`.

Product snapshot: latest stable `sbx` **v0.55.0 (2026-11-30)**; v0.55.1-rc1 (2026-12-01) pre-release.
Release cadence is roughly weekly with breaking changes in most minor versions (pre-1.0).

---

## 1. Version, host OSes, hypervisor, Docker Desktop, admin rights

| Item | Finding | Disposition | Source |
|---|---|---|---|
| Version | v0.55.0 latest stable (2026-11-30); 0.54.1 (11-24), 0.54.0 (11-16), 0.53.0 (11-11). | Documented | https://github.com/docker/sbx-releases/releases , https://docs.docker.com/ai/sandboxes/release-notes/ |
| macOS | "macOS Sonoma version 14 or later", **Apple silicon only** (no Intel Mac listed). | Documented | https://docs.docker.com/ai/sandboxes/install/ |
| Windows | Windows 11, x86-64; uses Windows Hypervisor Platform (enable from elevated PowerShell). | Documented | https://docs.docker.com/ai/sandboxes/install/ |
| Linux | Ubuntu 24.04+ on amd64/arm64, KVM, user in `kvm` group; derivatives (Mint, Pop!_OS) "not tested or supported". Release assets also include an Ubuntu 26.04 `.deb` and a Rocky Linux 8 `.rpm`; docs say artifact availability does not imply support. | Documented | https://docs.docker.com/ai/sandboxes/install/ , https://github.com/docker/sbx-releases |
| Hypervisor | Custom Docker-written VMM: "It runs natively on all three platforms using each OS's native hypervisor: Apple's Hypervisor.framework, Windows Hypervisor Platform, and Linux KVM." Not Firecracker, not Lima/Virtualization.framework (per blog). The install/architecture docs do not name the macOS hypervisor. | Documented (blog, 2026-04-16) | https://www.docker.com/blog/why-microvms-the-architecture-behind-docker-sandboxes/ |
| Docker Desktop | "You don't need Docker Desktop or Docker Engine to use `sbx`." | Documented | https://docs.docker.com/ai/sandboxes/install/ |
| Admin to install | macOS: Homebrew tap (`brew trust docker/tap; brew install docker/tap/sbx`) or tarball; no admin requirement stated. Windows: per-user WinGet "without administrator privileges"; machine-wide MSI and enabling WHP need elevation. Ubuntu: `sudo` for apt and `usermod -aG kvm`. | Documented (macOS: Unknown whether any privileged component is installed) | https://docs.docker.com/ai/sandboxes/install/ |
| Admin to run | Not stated. Architecture is a per-user `sandboxd` daemon plus host-side proxy; no privileged helper is described. Contrast Lockstep's current root pf/secd package. | Unknown | https://docs.docker.com/ai/sandboxes/architecture/ |

## 2. Headless lifecycle, exit codes, JSON, CLI stability

| Item | Finding | Disposition | Source |
|---|---|---|---|
| Headless create/exec/rm | Automation guide: create with `sbx create`, run with `sbx exec`, remove with `sbx rm --force`. `sbx run --detach` returns a sandbox ID. Global `--no-input`: "Never prompts. Commands that need an answer fail and show the command to run instead." "A command that requires confirmation fails with exit status 1 when stdin is not a terminal." | Documented | https://docs.docker.com/ai/sandboxes/workflows/automation/ , https://docs.docker.com/reference/cli/sbx/ |
| Exec without TTY | `sbx exec [flags] SANDBOX COMMAND [ARG...]`; `-i`/`-t` optional; `-e`, `--env-file`, `-u`, `-w`, `--no-progress`. No detach ("Exec sessions cannot detach"); `--detach`/`--privileged` removed in 0.53.0. | Documented | https://docs.docker.com/reference/cli/sbx/exec/ |
| Exit codes | "Exit status is that of the command." 125 = sbx could not run it (e.g. no sandbox); 127 = command not found. | Documented | https://docs.docker.com/reference/cli/sbx/exec/ |
| JSON | "Use `--format json` or `--format yaml` on commands that support structured output." `--json` alias; results on stdout, diagnostics on stderr; `sbx events --json` emits NDJSON; `sbx diagnose` checks have stable `id`s. Not every command supports it (`sbx create` documents no format flag). | Documented | https://docs.docker.com/ai/sandboxes/workflows/automation/ , https://docs.docker.com/reference/cli/sbx/create/ |
| Stability | **No stability guarantee found.** Pre-1.0; JSON shapes changed in v0.48.0 (`.sandboxes[].name` -> `.[].name`); 0.55.0 dropped eleven env vars, made `sbx rm` refuse running sandboxes without `--force`; 0.54.0 deprecated `sbx ports`; client/daemon build mismatch forces daemon restart. `env`, `kit`, `setup`, `skills` marked Experimental. | Documented (absence of guarantee) | https://docs.docker.com/ai/sandboxes/release-notes/ , https://docs.docker.com/reference/cli/sbx/ |
| Programmatic API | A "Sandboxes API and SDK" exists but is for **cloud** sandboxes; local control is CLI -> local `sandboxd`. | Documented | https://docs.docker.com/ai/sandboxes/ |

## 3. Custom images, guest tooling, Docker inside the sandbox

| Item | Finding | Disposition | Source |
|---|---|---|---|
| Custom images | `-t/--template <image>` on create/run; `sbx template save/load`; registry templates must be fully qualified. Base-image contract: non-root `agent` user UID 1000, home `/home/agent`, `USER agent`, `curl`, `git`, CA certs, `/bin/sh`, `/bin/bash`, ENTRYPOINT/CMD. Can "start from another Linux image and prepare it yourself". | Documented | https://docs.docker.com/ai/sandboxes/usage/ , https://docs.docker.com/ai/sandboxes/customize/author/base-images/ |
| Kits | YAML-described kits (workload/mixin, published as OCI images, v3 needs sbx >= 0.45). Kit installs run as root in the guest; `kit.allowedSources` defaults to `["docker.io/"]`; `kit.requireSignature` default false. Experimental. | Documented | https://docs.docker.com/ai/sandboxes/customize/ , https://docs.docker.com/ai/sandboxes/configuration/settings/ |
| Guest tooling | Agent runs as non-root with sudo, can install packages; persists until `sbx rm`. | Documented | https://docs.docker.com/ai/sandboxes/security/defaults/ |
| Private Docker engine | "Each sandbox runs its own Docker Engine, separate from the host." "The agent has no path to your host Docker daemon." Blog: "full docker build, docker run, and docker compose support with no socket mounting". BUT the base-image page says most `docker/sandbox-templates` variants ship only the Docker CLI; use `docker.io/sbx/shell-docker-image:latest` when the Engine is needed. `/var/lib/docker` volume default 10g (`sandbox.disk.dockerVolume`). | Documented (which templates include Engine is inconsistent across pages) | https://docs.docker.com/ai/sandboxes/security/isolation/ , https://docs.docker.com/ai/sandboxes/customize/author/base-images/ , https://docs.docker.com/ai/sandboxes/configuration/settings/ |
| Arch of guest | Guest arch follows host (Apple silicon -> arm64); `--platform` is cloud-only. `--page-size 4k/16k/64k` exists. amd64 images on Apple silicon: not documented. | Unknown | https://docs.docker.com/reference/cli/sbx/create/ |

## 4. Workspace model and Git authority

| Item | Finding | Disposition | Source |
|---|---|---|---|
| Direct mount (default of `sbx run`) | Read-write, two-way, same absolute path; virtiofs ("Virtiofs caching is on by default for direct mounts"). "changes the agent makes appear on your host as soon as they're written." Hard links can escape direct-mount path restrictions. Extra mounts accept `:ro`. | Documented | https://docs.docker.com/ai/sandboxes/security/isolation/ , https://docs.docker.com/ai/sandboxes/architecture/ , https://docs.docker.com/ai/sandboxes/usage/ |
| Clone mode (`--clone`) | Host repo exposed read-only at `/run/sandbox/source`; agent edits a private clone; host gets a `sandbox-<name>` remote and runs `git fetch sandbox-<name>`. "The agent's edits never reach your host until you fetch them." Caveat: the read-only mount still exposes every file under the Git root (incl. `.env`). Since 0.54.0 the clone remote goes via the daemon socket; `clone.legacyTcpRemote=true` "exposes an unauthenticated localhost Git port" (default false). | Documented | https://docs.docker.com/ai/sandboxes/security/isolation/ , https://docs.docker.com/ai/sandboxes/workflows/git/ , https://docs.docker.com/ai/sandboxes/configuration/settings/ |
| Mountless | `sbx create` with no path (v0.42.0+): no host bind mount; workspace `/home/agent/workspace`; deleted on `sbx rm`. Files can be moved with `sbx cp`. | Documented | https://docs.docker.com/ai/sandboxes/usage/ , https://docs.docker.com/reference/cli/sbx/ |
| Canonical Git authority / frozen tests (Lockstep design, not vendor) | Best fit: **mountless** + host pushes a bundle/tree in via `sbx cp` (or clone mode with origin not pointing to anything writable), host pulls results out via `sbx cp` / `git fetch sandbox-<name>` and re-verifies frozen-file hashes on the host before accepting. Never use direct mount (live writes, Git hooks, hard-link escape). Docs warn: "Git ignore rules don't restrict the agent's access to files in the workspace." | Not applicable (design inference) | https://docs.docker.com/ai/sandboxes/workflows/git/ |
| SSH agent forwarding | "SSH agent forwarding is enabled by default" when `SSH_AUTH_SOCK` is set; any guest process can ask the host agent to sign. Disable: `ssh.agentForwardingEnabled=false` + daemon restart. | Documented | https://docs.docker.com/ai/sandboxes/workflows/git/ , https://docs.docker.com/ai/sandboxes/configuration/settings/ |

## 5. Network policy

| Item | Finding | Disposition | Source |
|---|---|---|---|
| Enforcement location | **Outside the guest, on the host:** "All outbound TCP traffic passes through a proxy on your host that enforces network policy." HTTP/HTTPS via forward proxy (with TLS interception for credential injection); other TCP via transparent proxy. | Documented | https://docs.docker.com/ai/sandboxes/security/isolation/ , https://docs.docker.com/ai/sandboxes/architecture/ |
| Default | Defaults page: "All outbound TCP traffic, including HTTP, HTTPS, and SSH, is blocked unless an explicit rule allows the destination." But rules sit on a *preset* chosen at first run: `allow-all` (Open), `balanced` (default-deny + broad baseline allowlist incl. wildcards like `*.googleapis.com`), `deny-all` (Locked Down). Non-interactive runs error until a preset is set (`sbx policy init deny-all`). 0.55.0: "Sandbox networks stay blocked until egress policy is installed, including after daemon restarts." | Documented | https://docs.docker.com/ai/sandboxes/security/defaults/ , https://docs.docker.com/ai/governance/local/network-rules/ , https://docs.docker.com/ai/sandboxes/security/ , https://docs.docker.com/ai/sandboxes/release-notes/ |
| Deny rules / CIDRs | IPv4/IPv6 CIDR rules supported (`10.0.0.0/8`, `2001:db8::/32`); "Deny rules take precedence over allow rules"; per-sandbox `--deny-network` at create. So RFC1918 / 169.254/16 / fc00::/7 / fe80::/10 *can be written as deny rules*. | Documented | https://docs.docker.com/ai/governance/reference/network-rules/ , https://docs.docker.com/ai/governance/local/network-rules/ |
| Default for private / link-local / ULA ranges (TCP) | **Not documented for `sbx`.** A built-in "local-network" block (multicast, link-local, unspecified, broadcast) is documented only for **UDP**, and "UDP to host.docker.internal isn't affected". A list of default-blocked private CIDRs exists only in the deleted legacy `docker sandbox` docs. | Unknown | https://docs.docker.com/ai/governance/local/network-rules/ |
| Host loopback | Guest `127.0.0.1` is the guest; host services reachable only via `host.docker.internal`, which the proxy maps to `localhost`, and only after `sbx policy allow network localhost:<port>`. Host LAN IP: "not reachable from inside the sandbox". | Documented | https://docs.docker.com/ai/sandboxes/workflows/development/ , https://docs.docker.com/ai/sandboxes/troubleshooting/ |
| Hostname-rule weaknesses | "In local sandboxes, a denied host that shares an IP address with an allowed host can still be reached." Matching uses TLS SNI / HTTP Host; for non-decrypted connections Host isn't checked; for raw TCP by IP "the hostname can't be recovered". Allowed destinations are an exfiltration path. | Documented | https://docs.docker.com/ai/governance/local/network-rules/ , https://docs.docker.com/ai/sandboxes/troubleshooting/ |
| DNS | "DNS goes through the sandbox's internal resolver, which enforces policy." No detail on DNS-tunnelling or whether arbitrary resolvers are reachable (UDP is off by default, so likely not). | Documented (thin) | https://docs.docker.com/ai/sandboxes/security/defaults/ |
| UDP / ICMP | UDP disabled by default (experimental opt-in); "ICMP is blocked and can't be unblocked with policy rules." | Documented | https://docs.docker.com/ai/sandboxes/security/defaults/ , https://docs.docker.com/ai/sandboxes/troubleshooting/ |
| IPv6 | CIDR syntax accepts IPv6; published ports can bind IPv6; guest IPv6 egress behaviour not described. | Unknown | https://docs.docker.com/ai/governance/reference/network-rules/ |
| Guest-root bypass | Agent has sudo ("full privileges" in the VM). Because enforcement is in the host proxy and the guest only has a path through it, guest root *should not* bypass it, but no doc states this explicitly or describes the guest NIC/vsock topology. | Unknown (architecturally plausible) | https://docs.docker.com/ai/sandboxes/security/ |
| Packet vs proxy | Proxy-based (L7 forward + transparent TCP), not a packet filter. No dependency on macOS pf, so the lo0/pfd re-skip failure class does not apply as such. | Documented | https://docs.docker.com/ai/sandboxes/architecture/ |
| Stalled connections | Closed after ~30 s by default (`egress.stalledConnectionTimeoutSeconds`). Relevant to long agent streams. | Documented | https://docs.docker.com/ai/sandboxes/release-notes/ |

## 6. Cross-sandbox isolation

"Sandboxes cannot communicate directly with each other." Each has its own network, kernel, Docker daemon and image cache;
listed under "Always blocked (not configurable by policy)". Shared channels remain: the shared skills store
(`readwrite` sandboxes can alter what `readonly` ones read), allowed external destinations, and host services
allowed via `localhost:<port>`. **Documented** —
https://docs.docker.com/ai/sandboxes/security/isolation/ , https://docs.docker.com/ai/sandboxes/security/defaults/ , https://docs.docker.com/ai/sandboxes/security/

## 7. Credentials

| Item | Finding | Disposition | Source |
|---|---|---|---|
| Mechanism | Host proxy overwrites the auth header on matching HTTPS requests. "Credential values are never stored inside the VM." Agent sees sentinel `proxy-managed`; custom secrets show a placeholder `sbx-cs-<rand>`. Exception: OAuth kit with `passthrough: true` sends the real token into the guest. Transparent-proxy traffic gets no injection. | Documented | https://docs.docker.com/ai/sandboxes/configuration/credentials/ , https://docs.docker.com/ai/sandboxes/security/isolation/ |
| Host storage | OS keychain on macOS; headless Linux falls back to a permission-protected file. | Documented | https://docs.docker.com/ai/sandboxes/configuration/credentials/ |
| Recent CVE | CVE-2026-136998 (fixed 0.55.0): a modified third-party kit could send a stored provider credential to an attacker-controlled host. | Documented | https://docs.docker.com/ai/sandboxes/release-notes/ |
| Claude Code subscription | Claude Code doc: if no API key, run `/login` inside Claude Code (OAuth). Credentials page: Claude Code "prompts for sign-in inside the sandbox". **Where the resulting OAuth token lives (guest `~/.claude` vs proxy-managed) is not stated**; Pro/Max not named. 0.55.0 note: "Sandboxes created before v0.42 share the host OAuth login again" — implies a host-shared OAuth login exists, mechanism undocumented. | Unknown (supported path documented; secret-in-VM status unknown) | https://docs.docker.com/ai/sandboxes/agents/claude-code/ , https://docs.docker.com/ai/sandboxes/configuration/credentials/ , https://docs.docker.com/ai/sandboxes/release-notes/ |
| Codex ChatGPT auth | `sbx secret set openai --oauth` opens a host browser, tokens go to the OS keychain; "Authentication happens before launching the sandbox, so credentials are never exposed inside it." "ChatGPT subscription" is not named explicitly. | Documented (subscription eligibility Unknown) | https://docs.docker.com/ai/sandboxes/agents/codex/ |
| Lockstep's own token | Lockstep currently feeds the owner's subscription token into the capsule; with `sbx` the equivalent would be `sbx secret set anthropic` (API-key semantics) or `set-custom` — whether an OAuth *subscription* token is accepted by the proxy injection path is undocumented. | Unknown | https://docs.docker.com/ai/sandboxes/configuration/credentials/ |

## 8. Cancellation, timeouts, cleanup, persistence

- `sbx stop` (keeps VM), `sbx rm [--force]`, `sbx rm --all --force`, `sbx prune [--filter until=...]`, `sbx run --rm`, `sbx reset` (all sandboxes + secrets). **Documented** — https://docs.docker.com/ai/sandboxes/usage/
- Everything persists until `sbx rm` (packages, images, agent state, mountless files); persistent kit volumes survive removal. **Documented** — https://docs.docker.com/ai/sandboxes/architecture/ , https://docs.docker.com/ai/sandboxes/usage/
- `--ttl` / `--on-timeout` exist but are **cloud only**; no per-exec timeout flag; cancelling a running `sbx exec` (signal propagation to the guest process) is not documented. Lockstep would have to kill the CLI process and/or `sbx stop`. **Unsupported (local TTL) / Unknown (signal semantics)** — https://docs.docker.com/reference/cli/sbx/create/ , https://docs.docker.com/reference/cli/sbx/exec/
- Daemon restart "doesn't delete sandbox data"; downgrade can fail after DB schema upgrade. **Documented** — https://docs.docker.com/ai/sandboxes/troubleshooting/

## 9. Host integrations on by default

| Integration | Default | Disable | Source |
|---|---|---|---|
| Workspace mount (`sbx run` mounts cwd) | on for `sbx run` | `sbx create` with no path | https://docs.docker.com/ai/sandboxes/security/defaults/ |
| SSH agent forwarding | **on** | `ssh.agentForwardingEnabled=false` + daemon restart | https://docs.docker.com/ai/sandboxes/configuration/settings/ |
| Shared skills store | **read-only mount on** | `--skills=off` / `skills.defaultMode=off` | https://docs.docker.com/ai/sandboxes/security/defaults/ |
| MCP gateway | **"Every sandbox starts an MCP gateway."** No servers preloaded. Cannot be turned off per docs; `--static-mcp none` gives empty server set. Settings: `mcp.forceLocalGateway` default **false** = "Uses the local MCP gateway instead of the SaaS gateway" — i.e. a Docker SaaS gateway is the default path. Local stdio MCP servers run **on the host** with host Docker. | Partially (Unknown whether gateway process can be absent) | https://docs.docker.com/ai/sandboxes/mcp-gateway/ , https://docs.docker.com/ai/sandboxes/configuration/settings/ |
| Host browser opening | **on** (`browser.enabled=true`) | `browser.enabled=false` | https://docs.docker.com/ai/sandboxes/configuration/settings/ |
| `/dev/fuse` + `SYS_ADMIN` in guest | **on** (`sandbox.fuse=true`) | `sandbox.fuse=false` | same |
| Bundled model service | **on** (`model.server.enabled=true`, downloads a runtime) | `false` + restart | same |
| Local kits | allowed (`kit.allowLocalKits=true`); signatures not required | settings | same |
| Clipboard image paste | off | — | same |
| Claude in Chrome / Remote Control | off | — | same |
| Host Docker socket | never exposed ("Always blocked") | n/a | https://docs.docker.com/ai/sandboxes/security/defaults/ |
| Port publishing | off unless `--publish`; binds host `127.0.0.1` by default | `sbx port unpublish` | https://docs.docker.com/ai/sandboxes/workflows/development/ |
| SSH into sandbox (`<name>.sbx`) | opt-in via `sbx setup ssh`; requires active Docker login | `sbx setup ssh remove` | https://docs.docker.com/ai/sandboxes/integrations/ |
| Agent permission prompts | **Bypassed by default** (`claude --dangerously-skip-permissions`, `codex --dangerously-bypass-approvals-and-sandbox`) — irrelevant if Lockstep drives the agent itself via `exec` | n/a | https://docs.docker.com/ai/sandboxes/agents/claude-code/ , https://docs.docker.com/ai/sandboxes/agents/codex/ |

## 10. Licensing, account, cloud dependency, telemetry, offline

| Item | Finding | Disposition | Source |
|---|---|---|---|
| Open source? | **No.** Releases repo LICENSE: "Copyright © 2026 Docker Inc. All rights reserved." Repo holds only binaries/README/SECURITY. | Documented | https://github.com/docker/sbx-releases/blob/main/LICENSE |
| Cost | "The `sbx` CLI and local sandbox compute are free to use, including for commercial work." Org governance (central policy, sign-in enforcement, audit logs) needs a paid subscription; cloud is pay-as-you-go. | Documented | https://docs.docker.com/ai/sandboxes/ , https://docs.docker.com/ai/sandboxes/faq/ |
| Redistribution / embedding by a third-party product | No sbx-specific licence. Docker Subscription Service Agreement (updated 2026-08-26) defines "Sandbox" and prohibits to "distribute, license, sublicense, lease, rent, loan, or otherwise transfer the Services to any third party" and using Services to build products "in competition with the Services"; Docker *Images* may be redistributed only bundled in your product. Also 3.1.6: Services "are not designed, and Customer shall not use the Services as a basis, to deploy systems that must be hardened or highly secure except to the extent supported by DHI". => Lockstep must **not bundle** `sbx`; the owner installs it under their own Docker account. Whether a free sbx user is bound by the SSA vs another EULA is not stated. | Documented (applicability to free sbx: Unknown) | https://www.docker.com/legal/docker-subscription-service-agreement |
| Docker account | Install guide: sign-in required (`sbx login`, browser OAuth; CI uses PAT via `--password-stdin`). Getting-started prerequisites: "Install the `sbx` CLI and sign in to Docker." Sessions expire; scripts must re-run `sbx login`. Whether local create/exec works without a login is not stated. | Documented (practically mandatory) | https://docs.docker.com/ai/sandboxes/install/ , https://docs.docker.com/ai/sandboxes/get-started/ , https://docs.docker.com/ai/sandboxes/troubleshooting/ |
| Required Docker endpoints | `login.docker.com`, `hub.docker.com`, `api.docker.com`, `marlin-2.docker.com`, `marlin-api.docker.com`, `registry-1.docker.io`, `auth.docker.io`, `dhi.io`, `sbx-diagnostics.s3.us-east-1.amazonaws.com`. | Documented | https://docs.docker.com/ai/sandboxes/faq/ |
| Telemetry | On by default: command, success, duration, host OS version, Docker username; "does not include your prompts or code". Opt out `sbx settings set telemetry.disabled true` + `sbx daemon restart`, or `SBX_NO_TELEMETRY=1`. Diagnostics auto-upload governed by `diagnostics.autoUpload`. | Documented | https://docs.docker.com/ai/sandboxes/faq/ , https://docs.docker.com/ai/sandboxes/configuration/settings/ |
| Org/cloud policy coupling | 0.55.0: "`sbx --cloud policy` commands now edit the governance policy, which also applies to local sandboxes"; `sbx policy refresh` pulls org policy. Local policy can be overridden by a Docker org. | Documented | https://docs.docker.com/ai/sandboxes/release-notes/ , https://docs.docker.com/ai/governance/local/network-rules/ |
| Offline | Not documented anywhere. Images come from Docker Hub by default (`--pull never`, `sbx template load` exist). | Unknown | https://docs.docker.com/reference/cli/sbx/create/ |

## 11. Usable purely as an execution backend?

- `sbx run shell` / `sbx create shell` gives an agent-less sandbox; custom templates accept any compatible image;
  `sbx exec` runs arbitrary commands with exit-code propagation; JSON on many commands. No UI is forced
  (TUI is optional). No model/agent is forced. **Documented** — https://docs.docker.com/ai/sandboxes/agents/shell/ , https://docs.docker.com/reference/cli/sbx/exec/
- Constraints: forced Docker account; per-sandbox MCP gateway and host proxy are always present; preset/policy store is
  global per user and can be overridden by Docker org policy; daemon is per-user and shared with any manual `sbx` use;
  CLI churns weekly with breaking changes. **Documented**.
- No local programmatic API/SDK (the SDK is cloud-only), so Lockstep would wrap the CLI. **Documented** — https://docs.docker.com/ai/sandboxes/

---

## Bottom line (10 lines)

1. `sbx` is a proprietary, free-for-commercial-use, pre-1.0 (v0.55.0) microVM runtime with its own VMM on Hypervisor.framework / WHP / KVM; no Docker Desktop and no documented root helper on macOS.
2. It plausibly fixes Lockstep's core failure: egress is enforced by a host-side userspace proxy, not macOS pf, so lo0/pfd re-skip and pf-disabled-at-boot no longer apply — but that is the vendor's claim, not verified.
3. Policy model is default-deny with explicit CIDR deny rules and deny-over-allow precedence; host loopback needs an explicit `localhost:<port>` allow; ICMP blocked; UDP off.
4. Gaps: default treatment of RFC1918 / link-local / ULA over TCP is undocumented; shared-IP hostname bypass is documented; guest-root bypass resistance is not stated.
5. Headless control is adequate: `create`/`exec`/`stop`/`rm --force`, `--no-input`, exit-code propagation (125/127), JSON on many commands; no local TTL or exec timeout, so Lockstep must keep its own watchdog.
6. Mountless sandboxes + `sbx cp` / clone-mode `git fetch` let the host keep Git authority and re-hash frozen tests; direct mount must never be used.
7. Credential proxy keeps API keys out of the VM, but Claude subscription `/login` appears to happen inside the guest and its token location is undocumented — a direct conflict with Lockstep's subscription-token rule.
8. Default-on host integrations (SSH agent forwarding, skills mount, MCP gateway with SaaS default, host browser opening, FUSE/SYS_ADMIN, model server, telemetry) must each be disabled and audited.
9. A Docker account login is effectively mandatory, endpoints on docker.com must be reachable, org policy can override local policy, and the SSA forbids redistributing the Services — the owner installs it; Lockstep cannot bundle it.
10. Verdict: a credible candidate to replace Lima+pf as the isolation substrate, conditional on local experiments below; not trustworthy as-is for a security gate on documentation alone.

## Claims that MUST be verified by local experiment before trusting

1. Guest root (`sudo`) cannot bypass the host proxy: raw sockets, changing routes/iptables, alternate NICs, vsock, IPv6, direct DNS to 8.8.8.8:53 (UDP and TCP).
2. Under `deny-all`, TCP to host LAN IP, RFC1918, 169.254.169.254, 100.64/10, fc00::/7, fe80::/10, ::1 and the host's 127.0.0.1 services is refused — and that `--deny-network` CIDR rules actually block IP-literal connections.
3. `host.docker.internal` is unreachable on every port unless allowed; allowing `localhost:<p>` exposes only port p.
4. Policy is enforced from the first packet after VM boot, after daemon restart, after host reboot, and while Docker Desktop / other VMs churn networking (the R2 condition) — "Sandbox networks stay blocked until egress policy is installed".
5. Behaviour when `sandboxd` crashes or is killed: fail-closed (no egress) rather than fail-open.
6. Shared-IP hostname bypass and SNI/Host spoofing against an allowed CDN host; DNS tunnelling via the internal resolver.
7. Credential values never appear in guest memory/env/files for `sbx secret set anthropic`; where a Claude `/login` subscription token is stored and whether it survives `sbx rm`; whether a subscription OAuth token can be proxy-injected.
8. With all host integrations disabled (`ssh.agentForwardingEnabled=false`, `--skills=off`, `--static-mcp none`, `browser.enabled=false`, `sandbox.fuse=false`, `model.server.enabled=false`, telemetry off, `mcp.forceLocalGateway=true`) no host socket, mount or agent forwarding is visible in the guest, and what the MCP gateway endpoint exposes.
9. Mountless sandbox has no host mount at all (inspect `/proc/mounts`); `sbx cp` round-trip preserves bytes/modes; clone-mode `/run/sandbox/source` is truly read-only and hard-link escape does not apply.
10. Private Docker Engine + Compose works in the chosen template (`sbx/shell-docker-image`), with no host daemon reachable.
11. `sbx exec` exit codes, stdout/stderr separation, and signal propagation when the host kills the CLI (does the guest process die?); `sbx stop`/`rm --force` reliably terminates and cleans up.
12. Whether local create/exec works without network or without a valid Docker login (session expiry mid-run), and what telemetry/diagnostics traffic leaves the host after opt-out.
13. JSON shapes of `ls`/`inspect`/`events`/`policy ls` for the pinned version, and whether a pinned version can be held (Homebrew tap upgrades, client/daemon mismatch).
