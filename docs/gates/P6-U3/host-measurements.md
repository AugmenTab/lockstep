# Phase 6 Update 3 §4 — bounded host-network measurements (M1, M2, M2b, M3, M5, M7)

- Authority: `.local/plans/phase-06_update3.md` §4 (owner-authorized, nonprivileged, unattended).
- Overriding operating rule (owner, standing): no command may raise an approval prompt while the owner is away. A
  command that names a host path outside the repository does (observed 2026-11-16, see Incidents). Every measurement
  below that would need one is recorded **BLOCKED**, not attempted.
- No `sudo`, no `pf` change, no user creation, no installation, no listener left running.

## Setup (attended: the owner stayed up and approved each prompt, 2026-11-16)

One disposable capsule `u3m1` (project `u3-measure`, profile `small`: 2 CPU, 4 GiB, 30 GiB) provisioned with the
Capsule Runtime in a fresh state directory `.local/u3-measure` (its own `LIMA_HOME`), Lima `vz` with user-mode
networking and `hostLoopback: false`, the current template. `brigid1`, `brigidv` and every other capsule were not touched.
Host LAN address `192.168.1.197` (`en0`); default gateway `192.168.1.254`. Afterwards the capsule was **stopped**. It
was not destroyed: the runtime refuses `destroy` for a capsule not marked disposable (C-P5.2 L6), and the guard was
not worked around. **Implementer's slip:** it should have been provisioned with the profile `small,disposable` (as
`check-capsule-vm` does). The record was not edited after the fact. **Owner action:** destroy `.local/u3-measure` when convenient.

## M1 — guest → host-LAN traffic ownership

A listener `nc -l 192.168.1.197 18321` (finite: killed right after), a guest connection over `/dev/tcp`.

```
limactl 27620 tab 19u IPv4 TCP 192.168.1.197:63815->192.168.1.197:18321
nc      30890 tab  4u IPv4 TCP 192.168.1.197:18321->192.168.1.197:63815
```

- Process: PID 27620, `/opt/homebrew/bin/limactl hostagent … lockstep-u3m1` (the per-VM hostagent), **UID 501 (`tab`,
  the owner)**.
- IPv4; source = the host's own LAN address; effective route `route -n get 192.168.1.197` → **`lo0`**.
- **Confirmed:** a guest → host-LAN connection is a local host connection from the hostagent, under the uid that runs
  `limactl`. A `pf` rule on a bridge interface would never see it; a `user` rule can, only if the hostagent runs as
  a dedicated uid.

## M2 — public egress, UDP, DNS

| Path | Observed | Host process / uid |
|---|---|---|
| Guest TCP to `example.com:443` (connect only, no data) | `TCP 192.168.1.197:63819->104.20.23.154:443 ESTABLISHED` | hostagent, UID 501 |
| Guest UDP (the guest's own NTP) | `UDP 192.168.1.197:57314->185.125.190.56:123` (two sockets) | hostagent, UID 501 |
| Guest DNS (resolver `192.168.5.2`, 30 lookups of `example.org`/`ubuntu.com` with caches flushed) | all answered; **no** port-53 socket owned by the hostagent or any process of UID 501 (`lsof -i :53` empty) | not the hostagent: answered through the host's system resolver (`mDNSResponder`, another uid), which unprivileged `lsof` cannot see; **attribution of the upstream query: UNKNOWN** |

**Conclusions:** a dedicated hostagent uid *would* distinguish capsule TCP and UDP traffic (every guest TCP/UDP flow
is a hostagent socket). Guest DNS is **not** distinguishable by uid: the upstream query leaves as the system
resolver's. So DNS cannot be limited per capsule by a `user` rule, and the "pass DNS only to the resolvers" rule in the
draft is not where guest DNS actually leaves. What remains is resolving names (including private LAN names the host's
resolver knows), not connecting to them: any connection after resolution is TCP/UDP from the hostagent and is
covered.

IPv6: the guest has only a link-local IPv6 address and no IPv6 route (`ip -6 route` = `fe80::/64` only); AAAA answers
are returned but the guest cannot use them. Guest IPv6 egress: **none observed** with this template. The host rule
should still cover IPv6 (`self`, `fc00::/7`, `fe80::/10`, `::1`) in case Lima adds IPv6 forwarding later.

## M2b — ICMP

| Guest `ping` to | Result |
|---|---|
| host LAN address `192.168.1.197` | 6/6 replies |
| LAN gateway `192.168.1.254` | 4/4 replies |
| `192.168.1.1` (no such host; the host itself gets "Host is down") | 0/6 |
| public `1.1.1.1` | 6/6 replies |

During the pings the hostagent held two **`ICMP *:*` sockets (UID 501)**: it relays guest echo through unprivileged
ICMP datagram sockets. Every reply showed `ttl=64` whatever the distance, consistent with the relay answering for the
destination.

**Conclusion:** guest ICMP reaches the host and every LAN device. A `user`-scoped `pf` rule cannot cover it (pf
evaluates `user` only for TCP and UDP, `pf.conf(5)`). This confirms the risk the design's §4 correction anticipated.
Disposition options are in `d6-sec-package.md` (a host-wide ICMP rule, which also affects the owner's own pings, or an
accepted residual: reachability/echo only, no TCP/UDP service).

## M3 — dedicated-user feasibility

See `d6-sec-package.md` §M3 (a documentation and source review; nothing was created).

## M5 — capsule-to-capsule reachability

**NOT_RUN.** It needs a second VM; the owner chose to run only M1–M2b while awake.

## M7 — read-only `pf` inspection

| Command (as the owner's user, no `sudo`) | Result |
|---|---|
| `/sbin/pfctl -s info` | exit 1: `pfctl: /dev/pf: Permission denied` |
| `/sbin/pfctl -s rules` | exit 1: `pfctl: /dev/pf: Permission denied` |

**Finding:** the unprivileged user cannot read pf's status, rules, anchors or tables at all: the control device is
`root:wheel` mode `0600` (`crw-------`). Consequences:

1. Boundary attestation (`scripts/capsule/host-boundary`) cannot read the effective policy as the owner's user. It must
   either run through a root-owned, read-only attestation helper installed with D6-SEC, or fail closed. Today it fails
   closed (unreadable ⇒ `FAIL host-boundary`), which is the required behaviour for unattended runs.
2. D6-SEC must include that read-only helper (see `d6-sec-package.md`), or unattended execution can never pass.

Incident: one further read-only listing of `/dev/pf` and `/etc/pf.*` (to explain the denial) raised an approval
prompt; the owner flagged it. The permission fact above comes from that one listing; nothing else was run outside the
repository afterwards.
