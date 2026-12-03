# U10 research: Lima / QEMU / user-mode networking foundations

Date: 2026-12-02. Method: WebFetch/WebSearch only (no local commands, nothing installed).
Disposition key: **Documented** = stated by the primary source at the URL; **Unsupported** = the
source documents the feature's absence, or no option exists in the documented surface;
**Unknown** = not settled by the sources and needs a local experiment. Secondary sources are marked.

Threat model: guest root is compromised. Must not reach host, host loopback, host LAN or private
ranges. Controlled outbound internet only. No admin prompts in routine operation.

---

## 1. Lima (current stable v2.3.0, released 2025-11-06 per the release page)

| # | Finding | Disposition | URL |
|---|---|---|---|
| L1 | VM types: qemu, vz, wsl2, krunkit, hcs. vz has been the default on macOS >= 13.5 since v1.0. qemu is the default on Linux. | Documented | https://lima-vm.io/docs/config/vmtype/ , https://lima-vm.io/docs/config/vmtype/qemu/ |
| L2 | `wsl2` is labelled "experimental". It needs Windows 10 19041+ and a tar rootfs, and most Lima options are unsupported. | Documented | https://lima-vm.io/docs/config/vmtype/wsl2/ |
| L3 | The default Windows driver changed from wsl2 to qemu because wsl2 "is not compatible with most templates" (v2.2 per the release notes). The qemu page has no experimental label for Windows. Mounts need reverse-sshfs (no 9p on Windows QEMU). The docs do not state that Lima picks WHPX (a DeepWiki secondary source says hvf/kvm/whpx are chosen per platform). | Documented (default); Unknown (WHPX selection) | https://lima-vm.io/docs/releases/breaking/ , https://github.com/lima-vm/lima/releases , https://lima-vm.io/docs/config/vmtype/qemu/ |
| L4 | `hcs` (new in v2.3) is "experimental", Windows 11 only, and supports one instance at a time (fixed HCN subnet). It needs the user in **Hyper-V Administrators** (set once from an elevated prompt) **and limactl run from an Administrator shell**. It supports plain mode only (no mounts, no port forwarding). | Documented. Fails the no-admin rule. | https://lima-vm.io/docs/config/vmtype/hcs/ |
| L5 | `krunkit` is "experimental", macOS 14+ on Apple Silicon, installed with brew. Its page has no networking section. | Documented | https://lima-vm.io/docs/config/vmtype/krunkit/ |
| L6 | Default user-mode net: guest 192.168.5.15. Host loopback is reachable as `host.lima.internal` (192.168.5.2), **including services bound only to 127.0.0.1**. | Documented | https://lima-vm.io/docs/config/network/user/ |
| L7 | `networkOpts.hostLoopback: false` (since v2.3) works with **vmType vz only** and is not supported with user-v2. It refuses connections to host.lima.internal. **Still allowed: DNS, outbound to other hosts, `limactl shell`. A host service listening on all interfaces stays reachable through the host's LAN address.** | Documented. Covers host loopback only, not the LAN, private ranges, or the host's own LAN IP. | https://lima-vm.io/docs/config/network/user/ , https://github.com/lima-vm/lima/releases |
| L8 | `user-v2` (gvisor-tap-vsock based) allows a custom subnet and DNS search domains. The page documents no destination filtering. | Documented (no filter) | https://lima-vm.io/docs/config/network/user/ |
| L9 | No Lima option denies host LAN or private ranges, and no built-in egress filter or allowlist exists. | Unsupported (absent from the network docs and the v2.3 notes) | https://lima-vm.io/docs/config/network/user/ |
| L10 | Control channel: `ssh.overVsock` exists in lima.yaml (it replaced env `LIMA_SSH_OVER_VSOCK`). The guest agent listens on vsock. v2.3 moved Unix-socket forwarding to gRPC (guest agent). So on vz, control *can* run over vsock rather than the guest NIC. Whether Lima runs with **no NIC at all** or with a NIC whose egress is fully closed while keeping ssh, guest agent, and provisioning working was not found in any doc. | Documented (overVsock exists); Unknown (NIC-less operation) | https://build.opensuse.org/projects/openSUSE/packages/lima/files/lima.changes?expand=0 , https://github.com/lima-vm/lima/pull/4337 , https://github.com/lima-vm/lima/pull/2562 |
| L11 | v2.3 security fixes include GHSA-566x-598w-h7w7 (a guest could make QEMU load option ROMs from limactl's cwd and read host files) and GHSA-4wvf-9pjc-cpfp (`shell --sync` TOCTOU). v2.2 restricted socket_vmnet to %admin. These show the guest-to-host attack surface of Lima itself is live. | Documented | https://github.com/lima-vm/lima/releases |
| L12 | v2.3's `lima-privileged-net` (shared/host/bridged) is Linux-only and needs privileges. | Documented. Not useful under the no-admin rule. | https://cncf.io/blog/2026/11/08/lima-v2-3-native-on-windows-vmnet-on-linux-and-menu-tui |

**Lima verdict:** Lima's networking cannot deny the host LAN, private ranges, or the host's own
non-loopback addresses on any driver. `hostLoopback:false` closes only 127.0.0.1 via the gateway,
and only on vz. Removing the pf firewall while keeping Lima's stock NIC would leave LAN and
host-LAN-IP reachable. To remove the firewall, the guest must not get a general-purpose NIC.

---

## 2. QEMU user networking (libslirp), passt, stream/dgram, acceleration

| # | Finding | Disposition | URL |
|---|---|---|---|
| Q1 | `-netdev user,restrict=on`: "If this option is enabled, the guest will be isolated, i.e. it will not be able to contact the host and no guest IP packets will be routed over the host to the outside. This option does not affect any explicitly set forwarding rules." `net=`, `host=`, `dns=`, `ipv4=`/`ipv6=`, `hostfwd=`, `guestfwd=[tcp]:server:port-cmd:command` or `-dev` are all documented. | Documented | https://www.qemu.org/docs/master/system/invocation.html (offset ~100k, "-netdev user") |
| Q2 | libslirp code: when restricted, an unmatched TCP SYN is dropped **unless it matches a guestfwd exec-list entry** (2011 patch). Restricted UDP drops happen after the BOOTP/DHCP and TFTP handling. A later libslirp commit permits guestfwd to the virtual host/nameserver addresses. guestfwd is **TCP-only** (UDP guestfwd is a TODO). Effect: restrict=on blocks all guest-initiated traffic except DHCP/TFTP and guestfwd. DNS via the virtual nameserver is likely dropped (unverified). | Documented in code and mailing list; Unknown for DNS and ICMP under restrict | https://lists.endsoftwarepatents.org/archive/html/qemu-devel/2011-11/msg01538.html , https://qemu.googlesource.com/libslirp/+/HEAD%5E2 , https://lore.kernel.org/all/CAO=notyfoWHWDRBkdMY45_oiifX+t+9hyJfvaMhrAii3yJ7X-g@mail.gmail.com/T/ |
| Q3 | Bugs: hostfwd with restrict=y historically broken (fixed 2012 so hostfwd overrides restrict); "restrict=on prevents forwarded ports from being accessed from other systems" (expired); guestfwd "could not be initialized" when server isn't in the slirp net (invalid; use 10.0.2.x). guestfwd reported not working for a while in 2019 (libvirt thread). | Documented (historic fragility) | https://bugs.launchpad.net/qemu/+bug/829455 , https://bugs.launchpad.net/qemu/+bug/1696746 , https://bugs.launchpad.net/bugs/1628971 , https://listman.redhat.com/archives/libvir-list/2019-April/184269.html |
| Q4 | "restrict=on + one guestfwd to a host-side filtering HTTP(S) proxy" as a **named, maintained pattern**: no reference implementation found. The mechanism is documented (Q1, Q2). The pattern is plausible but not established prior art for QEMU specifically. | Unknown (no prior art found); mechanism Documented | as Q1/Q2 |
| Q5 | `-netdev passt` (new) is described as a "passt network backend which requires no administrator privilege to run". Options: tcp/udp/icmp on/off, dns-forward, dns-host, param=. `-netdev stream` connects to "another QEMU virtual machine or a proxy" over TCP or Unix sockets. `-netdev dgram` covers unix/udp/multicast. | Documented | https://www.qemu.org/docs/master/system/invocation.html |
| Q6 | passt is **Linux-only**; macOS, FreeBSD and Windows are listed only as "nice-to-have". Rootless, seccomp, namespace-sandboxed. | Documented | https://passt.top/passt/about/ |
| Q7 | passt hardening options: `--no-map-gw` (gateway-addressed traffic is not remapped to the host); `--map-host-loopback none` (loopback-mapped packets "simply dropped"); `--map-guest-addr none`; `--no-tcp/--no-udp/--no-icmp`; `--no-dhcp/--no-dhcpv6/--no-ndp/--no-ra`; `-t none/-u none` (pasta also `-T/-U none`); `-o`, `--outbound-if4/6` set the **source** address or interface only. **No destination filter or allowlist exists.** Guest reaches whatever the host can reach (LAN, private, the host's LAN IP). | Documented (options); Unsupported (destination filter) | https://passt.top/builds/latest/web/passt.1.html |
| Q8 | Acceleration: `-accel` lists kvm, xen, hvf, nitro, nvmm, whpx, mshv, tcg. KVM defaults to `/dev/kvm` (Linux: needs kvm group membership, as Docker's sbx docs also state). HVF on macOS needs no admin (the QEMU binary needs the hypervisor entitlement, which Homebrew provides; not verified here). | Documented (list); Unknown (macOS signing detail) | https://www.qemu.org/docs/master/system/invocation.html , https://docs.docker.com/ai/sandboxes/install/ |
| Q9 | WHPX "requires the Windows Hypervisor Platform feature to be installed" (Windows Features, Server Manager, or DISM). Tested from Windows 10 2004 (x86_64). arm64 needs Windows 11 24H2 with the 2025-04/05 updates. The QEMU doc does not say admin; enabling a Windows optional feature is an elevated, reboot-requiring action in practice (Docker sbx: "enable from an elevated terminal, followed by a restart"). After enablement, use is believed per-user and non-admin. | Documented (feature); one-time admin per Docker docs; Unknown (per-use non-admin, needs a Windows test) | https://www.qemu.org/docs/master/system/whpx.html , https://docs.docker.com/ai/sandboxes/install/ |

---

## 3. gvisor-tap-vsock, Apple VZ / vfkit, libkrun

| # | Finding | Disposition | URL |
|---|---|---|---|
| G1 | gvisor-tap-vsock (gvproxy) is a Go replacement for libslirp/VPNKit used by Lima user-v2 and podman machine. Transports: vsock (Hyper-V, vfkit), Unix stream (QEMU `-netdev stream` since 7.2), unixgram (vfkit), BESS (UML). It provides DHCP, a DNS server with static zones, dynamic port forwarding via HTTP API, and connection notifications. Gateway 192.168.127.1. | Documented | https://github.com/containers/gvisor-tap-vsock |
| G2 | gvisor-tap-vsock has no outbound block, private-range deny, or allowlist mode. The README documents none, and the only limitation listed is "ICMP is not forwarded". Its outbound is slirp-like host syscalls. | Unsupported (in the documented surface). The Go library is embeddable, so a fork or wrapper could filter at the TCP/UDP forwarder. | https://github.com/containers/gvisor-tap-vsock , https://pkg.go.dev/github.com/containers/gvisor-tap-vsock |
| V1 | `VZFileHandleNetworkDeviceAttachment` (macOS 11+) "maps a network interface to a connected datagram socket ... You configure and manage the socket in your app". It "doesn't require your app to have the com.apple.vm.networking entitlement". **A user-space process can own the guest's entire L2 stack without admin.** | Documented | https://developer.apple.com/documentation/virtualization/vzfilehandlenetworkdeviceattachment (JSON: https://developer.apple.com/tutorials/data/documentation/virtualization/vzfilehandlenetworkdeviceattachment.json) |
| V2 | `VZNATNetworkDeviceAttachment` (macOS 11+) has no filtering or config surface. This is the vmnet NAT that exposes the LAN and host, and it is why pf was needed. | Documented (no filter) | https://developer.apple.com/tutorials/data/documentation/virtualization/vznatnetworkdeviceattachment.json |
| V3 | vfkit virtio-net modes are `nat` (default), `unixSocketPath` (to gvproxy), and `fd` ("must be a connected datagram socket"), and they are mutually exclusive. It has a virtio-vsock device (`port`, `socketURL` host Unix socket, `listen`/`connect`) and a virtio-serial device (logFilePath/stdio/pty). It needs no admin except for raw block devices. | Documented | https://github.com/crc-org/vfkit/blob/main/doc/usage.md |
| K1 | libkrun: Linux KVM and macOS HVF (arm64) now. **Windows WHP is "upcoming".** Networking is TSI (socket syscalls proxied over vsock, no NIC) or virtio-net to passt/gvproxy. No TSI destination restriction is documented ("restrict the VMM's network permissions"). The 2.0 API on main is unstable, so the docs recommend stable-* branches. | Documented | https://github.com/containers/libkrun |

---

## 4. Windows availability

| # | Finding | Disposition | URL |
|---|---|---|---|
| W1 | WSL2: Microsoft's install guide says run `wsl --install` from an **Administrator** PowerShell, then reboot (it enables the WSL and VirtualMachinePlatform features). Microsoft Q&A says standard-user-only machines can't set it up. Anecdotes show "admin once, then standard user" working. | Documented (one-time admin); Unknown (routine non-admin) | https://learn.microsoft.com/windows/wsl/install , https://learn.microsoft.com/en-us/answers/questions/386535/how-to-setup-wsl2-in-a-multi-user-lab-environment , https://github.com/microsoft/WSL/issues/9420 |
| W2 | Hyper-V/HCS direct use needs Hyper-V Administrators membership. Lima hcs additionally needs an admin shell each time (L4). | Documented | https://lima-vm.io/docs/config/vmtype/hcs/ |
| W3 | QEMU+WHPX: one-time elevated enablement of Windows Hypervisor Platform, then runs as a user process (Q9). QEMU-on-Windows user-mode (slirp) is the same libslirp code, so restrict and guestfwd should behave the same. guestfwd `cmd:` on Windows is untested. | Documented (feature); Unknown (Windows slirp parity) | https://www.qemu.org/docs/master/system/whpx.html |
| W4 | podman machine uses WSL on Windows (optional `--user-mode-networking`). Every non-WSL provider "always depend[s] on gvproxy". It has no network-restriction options. | Documented | https://docs.podman.io/en/latest/markdown/podman-machine-init.1.html |

---

## 5. The pattern "no or restricted NIC; all egress through a host user-space allowlisting proxy; control over vsock or serial"

| # | Finding | Disposition | URL |
|---|---|---|---|
| P1 | **Docker Sandboxes (`sbx`, standalone CLI; Docker Desktop's `docker sandbox` deprecated)** implements exactly this pattern on all three OSes. It runs a microVM per sandbox on the native hypervisor (macOS Hypervisor.framework on Sonoma+ Apple Silicon, Windows Hypervisor Platform on Windows 11 x64 (enabled once from an elevated terminal and reboot), Linux KVM with kvm group). "Outbound TCP is proxied through the host" with deny-by-default policy and host-side credential injection. UDP is blocked unless an experimental feature is on, and ICMP is blocked. The default policy blocks 10/8, 172.16/12, 192.168/16, 127/8, 169.254/16 and the IPv6 loopback, ULA and link-local ranges. Each sandbox has a **private Docker Engine** inside the VM. The product is proprietary, so it serves as prior art, not a component. | Documented | https://docs.docker.com/ai/sandboxes/security.md , https://docs.docker.com/ai/sandboxes/install/ , https://docs.docker.com/reference/cli/docker/sandbox/network/proxy/ , https://docs.docker.com/ai/sandboxes/governance/access-controls/network.md |
| P2 | supermachine (Rust crate) implements an in-VMM egress policy: allow_all, deny_private (loopback, link-local/metadata, CGNAT, multicast, v4-mapped v6), denylist, and CIDR allowlist. It checks IPs, not hostnames. It runs on macOS HVF only, with KVM and WHP in progress. Young and single-vendor. | Documented | https://docs.rs/crate/supermachine/0.7.72/source/src/vmm/egress_policy.rs |
| P3 | Stripe smokescreen is a Go HTTP CONNECT proxy with a hostname ACL. It **resolves, then refuses non-public IPs**, has `--deny-range/--allow-range`, and blocks self-connections. It ships binaries for Linux and macOS. Windows is not listed, though Go makes a build plausible. v1 is stable and v2 is early. | Documented; Unknown (Windows) | https://github.com/stripe/smokescreen |
| P4 | No maintained open-source component bundles "VM + no-NIC + allowlisting egress proxy + vsock control" on Linux, macOS and Windows. The pieces exist separately: hypervisor front-ends (QEMU everywhere, vfkit on macOS, libkrun on Linux and macOS) and proxies (smokescreen, Squid, or our own). | Unknown/negative (none found) | — |

---

## 6. Single cross-OS tool?

- **Lima everywhere:** It runs on all three, but Windows is qemu (default), wsl2 (experimental) or hcs (experimental and admin). It has no LAN or private-range filter on any driver (L7–L9). It does not meet the requirement alone.
- **QEMU everywhere:** It runs on all three with HVF, KVM or WHPX. `restrict=on` + `guestfwd` is the only network mechanism *built into one binary on all three OSes* that blocks all guest-initiated IP except named TCP endpoints (Q1, Q2). It is the **best single-binary candidate**. macOS HVF performance and features are below vz (no virtiofs-on-vz, Rosetta etc.).
- **podman machine:** It runs on all three but uses gvproxy (no filter) or WSL networking. It does not meet the requirement.
- **libkrun/krunkit:** Windows is not yet available (K1).
- **Firecracker:** Linux-only (per brief; not re-researched).
- **Docker sbx:** It meets the requirement on all three but is proprietary and closed (P1).

---

## Bottom line (15 lines)

1. The pf firewall can be removed **only if the guest has no route to anything but our proxy**. Lima's stock NICs (slirp, user-v2/gvproxy, vzNAT) all reach the LAN and the host's LAN IP, and `hostLoopback:false` closes only 127.0.0.1 on vz.
2. Smallest credible common architecture is a **hypervisor-agnostic "closed NIC + host egress proxy + vsock/serial control"** design.
3. The guest NIC is either absent, or attached to a user-space endpoint *we* own that forwards only TCP to one proxy address.
4. QEMU on all OSes: `-netdev user,restrict=on,guestfwd=tcp:10.0.2.100:3128-cmd:<lockstep-proxy-stdio>` (or `chardev` to a Unix/TCP socket). On macOS vz: `VZFileHandleNetworkDeviceAttachment` to a Lockstep user-space L2 stub (an embedded gvisor-tap-vsock stack with a forwarder that only dials the proxy).
5. The host proxy (Lockstep-owned, or smokescreen-like) enforces a hostname allowlist, resolves on the host, refuses loopback, RFC1918, link-local, CGNAT, ULA and the host's own interface IPs, and pins the connect to the vetted IP.
6. DNS is not given to the guest. Clients use `HTTPS_PROXY` (CONNECT by hostname), so the guest never needs a resolver.
7. Control (ssh or agent) goes over virtio-vsock (vz/vfkit, Linux vhost-vsock) or virtio-serial (QEMU on Windows), never over the workload NIC.
8. Docker-in-guest works unchanged (dockerd uses HTTPS_PROXY for pulls). In-guest bridges stay inside the guest.
9. Docker Sandboxes (sbx) is proof the same design ships on macOS, Windows and Linux with native hypervisors (P1).
10. Accelerators: HVF/VZ need no admin. KVM needs kvm group membership (one-time). WHPX needs a one-time elevated feature enable and reboot. No routine prompts after that.
11. **Experiments needed (macOS first):** (a) QEMU restrict=on blocks DNS, ICMP, UDP and TCP except guestfwd, tested with guest root raw sockets.
12. (b) guestfwd `cmd:`/chardev works on QEMU 9/10 on macOS, Linux and Windows. (c) Lima runs with `ssh.overVsock` and no usable NIC, or we drive vz/QEMU directly.
13. (d) VZFileHandle attachment plus a minimal forwarder survives guest-root ARP, IPv6 RA and spoofing attempts. (e) the proxy's rebinding and IP-pinning defence holds against DNS rebinding.
14. (f) WHPX runs as a standard user after enablement. (g) dockerd and compose pulls work through CONNECT-only egress.
15. Until (a)–(d) pass, keep the pf layer or the attestation fail-closed. The no-firewall claim rests on Q1/Q2 code-level evidence plus V1, not on any Lima feature.
