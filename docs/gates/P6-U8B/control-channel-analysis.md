# Update 8B — F-D11-1: control-channel failure analysis and remediation choice

Handoff: `.local/plans/phase-06_update8b.md` §5. Evidence: `.local/evals/phase-06-u8b/`. Lima source: tag `v2.3.0`
(github.com/lima-vm/lima). Everything below says whether it was **observed** (on this Mac, today), **read in
source**, or **inferred**.

## 1. The failure mechanism (U8B-01)

### What was observed

**Boundary capsule under the installed v4.1 policy.** Source: `smoke-baseline-v41-run2/`, `f-d11-1-netstat-v41.txt`,
`f-d11-1-ps-v41.txt`; the smoke test was run at 16:43Z and again at 16:55Z.
- The installed runtime is release `7ccdcdb0…`, started through the narrow sudoers rule. It provisions the
  disposable capsule `u8bsmoke` as uid 401.
- The VM starts. Its host agent runs as uid 401: `limactl hostagent … lockstep-u8bsmoke` (pid 16120).
- `netstat -anv` shows that same pid in two states at once:
  - `127.0.0.1.57082 LISTEN`, the host agent's forwarded SSH port;
  - `127.0.0.1.57213 → 127.0.0.1.57082 SYN_SENT`, then again from 57217. The connections never become ESTABLISHED.
- After 602 s (Lima's start timeout) the provision fails: `capsule-runtime 1 provision failed reason=vm-start-failed`.
- When guest commands were attempted (first, defective, smoke run), they failed with
  `ssh: connect to host 127.0.0.1 port 57082: Operation timed out`. D-11 run 1 recorded the same message on 2026-11-25.

**Owner-uid control, the same Mac, the same moment.** Every running Lima instance of the owner
(`lockstep-brigid1/-brigidv/-vmq1/-vmv1` and the E1 VM) shows the identical pattern ESTABLISHED. Examples:
- `ssh:52801 127.0.0.1.56355 ↔ limactl:52789 127.0.0.1.50470`;
- `ssh:8144 ↔ limactl:7252`.

**E1, a disposable owner-uid VM with the capsule template's isolation settings** (`e1-ha.stderr.log`,
`e1-lsof-control-channel.txt`):
- Lima first tries SSH over vsock: `Failed to start vsock forwarder (systemd is older than v256?)`. It then logs
  `SSH server does not seem to be running on vsock port, using usernet forwarder`.
- Every ssh the host agent runs is `/usr/bin/ssh -F /dev/null … -p 50470 127.0.0.1`. That covers the requirements
  checks, `user session to be ready`, the persistent ControlMaster and the boot-scripts wait.
- `lsof` shows the ControlMaster ssh ESTABLISHED to the host agent's `127.0.0.1:50470` listener.

### What was read in source (Lima v2.3.0)

**SSH over vsock (`pkg/driver/vz/vm_darwin.go`, `vsock_forwarder.go`).**
- It is on by default for vz with Linux guests.
- It is used only if the guest accepts on vsock port 22; Lima configures nothing in the guest for that.
- Even then the host side is `lc.Listen(ctx, "tcp", hostAddress)` with `hostAddress = 127.0.0.1:<sshLocalPort>`,
  relayed to guest vsock 22 by the host agent. Lima's PR #3979 kept the TCP listener by design.
- So vsock changes only what sits **behind** `127.0.0.1:<port>`. The ssh clients still dial that TCP port.

**The ssh clients (`pkg/sshutil`).**
- Every invocation is built with `-F /dev/null`, so no per-user ssh configuration (`ProxyCommand`, …) can redirect it.
- Host keys are pinned on first contact (`hostkey.go`: `StrictHostKeyChecking=yes` once `ssh.known_hosts` exists).
  The E1 log shows this: `Pinning the SSH host key …`.

**The user-mode network (`pkg/networks/usernet`).**
- It is gvisor-tap-vsock, in-process in the host agent; the guest NIC is a socketpair.
- With `hostLoopback: false`, its NAT maps the gateway and `0.0.0.0` to `0.0.0.1`.
- The guest agent connects over vsock 2222, and the host agent's control API is a Unix socket. Neither is TCP.

### The mechanism

These links are established; none of them rests on narrative alone:
1. The installed runtime starts the VM under uid 401 (observed: uid 401 host agent).
2. Lima exposes the guest's SSH as a TCP listener on `127.0.0.1:<port>`, in the uid-401 host agent. Observed, and in
   source.
3. Lima's own control (the host agent's ssh, `limactl shell`/`copy`, the ControlMaster) connects to it over TCP,
   **from a uid-401 socket**. Observed for the owner uid, read in source; the uid-401 SYN_SENT was observed.
4. v4.1 drops it. `block return out quick proto tcp from any to <lockstep_private> user = 401` matches: `127.0.0.0/8`
   is in the table, lo0 is filtered, and the socket is uid 401. The SYN is never answered (observed: SYN_SENT
   persisting, timeouts).
5. Provisioning fails at Lima's start timeout, and every guest command fails, so every dependent D-11 scenario could
   not run (observed).

**Still inferred:** that pf's block-rule counters attribute these drops to rule 2. Reading them needs root (D-11 V1c
does it).

### The control channel, piece by piece

| Part | Transport | Identity | Supplied by |
|---|---|---|---|
| Owner → helper → `sudo -n` → installed runtime | process exec | owner, then uid 401 (narrow sudoers rule) | Lockstep, macOS sudo |
| Runtime → `limactl start/shell/copy` | process exec, Unix socket `ha.sock` | uid 401 | Lima |
| ssh client → guest SSH | **TCP 127.0.0.1:port** (lo0) | uid 401 client socket; uid 401 listener | Lima (always TCP in 2.3.0) |
| Host agent listener → guest sshd | gvisor netstack in-process (or vsock 22 when the guest supports it) | uid 401 | Lima / gvisor-tap-vsock |
| Host agent ↔ guest agent | vsock 2222 | uid 401 | Lima |
| Guest-originated traffic → host sockets | the host agent's own sockets (gvisor forwarder) | **uid 401** | Lima / gvisor-tap-vsock |
| Enforcement | pf child rules, `user = 401` | — | macOS pf, Lockstep v4.x |

So pf can only tell trusted control from untrusted guest traffic by **destination**, never by uid. Both share uid 401
and the host agent.

## 2. Alternatives (U8B-02)

| Candidate | Result | Evidence |
|---|---|---|
| **A** SSH over vsock (`ssh.overVsock`) | **Not sufficient.** It is enabled by default but falls back here: the pinned guest has systemd 255 (noble 255.4-1ubuntu8.x; the vsock sshd generator needs 256). A guest socket unit could work around that, but the host side remains a TCP listener on 127.0.0.1, so the uid-401 ssh client is blocked either way. | E1 log; Lima source; Launchpad noble systemd versions |
| **A′** a ProxyCommand to a non-TCP path | **Not possible without patching Lima.** Every ssh is `-F /dev/null`. | `pkg/sshutil/sshutil.go` |
| **B** separate identity for control traffic | **Not possible without patching Lima.** The host agent runs its own ssh for requirements and provisioning, as its own uid. Running the host agent as another uid would move guest traffic off uid 401, which is the identity the boundary matches. A relay or broker would be new privileged infrastructure for no gain over C1. | E1 log (ssh run by the host agent), source |
| **C** broad uid-401 loopback exception | **Rejected** (handoff §5.2). | — |
| **C1** narrow, fixed-range exception (recommended) | **Viable; needs owner approval** (a live firewall change). | E1, E2, and below |

### C1 in detail (D6-SEC v4.2)

- **Runtime.** Each boundary capsule gets a fixed SSH port from the reserved range 47400–47431, recorded as
  `ssh-port` and rendered into `ssh.localPort`.
  - The range sits below macOS's ephemeral range (49152–65535).
  - Before every start the port must be free. After the start, its listener must be the capsule's own host agent:
    `lsof` as uid 401 can see only uid-401 processes, so a listener of anyone else's is refused.
  - Lima pins the guest host key on first contact.
  - The owner's attended (repository-runtime) capsules render `localPort: 0` as before, so their template stays
    "current" and they are not touched.
- **Policy.** Two stateless pass rules come before the unchanged four blocks, both `on lo0`, TCP, `127.0.0.1` ↔
  `127.0.0.1`, uid 401 only:
  - the client's packets **to** 47400–47431;
  - the listener's replies **from** 47400–47431, ACK-bearing packets only (`flags A/A`, security review S1). From the
    range, nothing can open a connection.

  Inference: the second rule is needed because the listener's SYN-ACK also goes *out* on lo0, from a uid-401 socket
  to 127.0.0.1, and pf state tracking does not cover that reverse "out" traversal. The installer records the per-rule
  counters around its smoke test. No UDP is passed.
- **Attestation.** It accepts exactly those two printed forms and refuses any other pass rule
  (`anchor-pass-too-broad`).
- **Installer.** Before changing anything it has pfctl parse the new rules (`-n -v`, nothing loaded) and refuses if
  the printout differs from those forms.

**E2: guest root versus host loopback.** E2 ran as guest root in an owner-uid VM with the capsule's network settings,
so no pf was involved (`e2-guest-root.txt`, `e2b-guest-root.txt`).
- Guest root enabled `route_localnet`, removed the guest's local loopback routes and routed `127.0.0.1` via the
  gateway. Its connection to the host's `127.0.0.1:50480` timed out, and the host listener **received nothing**.
- With the same routes, the positive control to the host's LAN address arrived.
- The gateway and the `0.0.0.1` mapping were refused.

So the user-mode network did not carry guest traffic to host loopback in this configuration. The only uid-401
sockets that can use the passes are the runtime's own Lima machinery. D-11 V19 repeats this under v4.2 against a
listener **inside** the passed range and against capsule B's control port.

**Residual risks of C1.** These go into the decision packet.
1. Any uid-401 process can reach `127.0.0.1:47400–47431`. Only the narrow sudoers rule (the installed runtime) and
   Lima's processes run as uid 401, so this is the same trust domain. A capsule's runtime can reach another capsule's
   SSH port; that still needs the boundary user's Lima key, which is never in a guest.
2. The reply rule passes ACK-bearing packets from the range to any 127.0.0.1 port. With `flags A/A` no connection can
   be opened from the range. What remains is unsolicited ACK/RST packets towards existing loopback connections, which
   TCP rejects without the connection's sequence numbers. Only uid-401 host code could send them, never the guest (E2).
3. Port squatting before a capsule's first start makes the runtime refuse (`ssh-port-in-use`). Substitution after the
   first start is defeated by the pinned host key; the first-boot trust-on-first-use window remains.
4. A future Lima that delivers guest traffic to host loopback would turn rule 1 into a path for the guest. D-11 V19
   detects this and must stay in the qualification. The runtime also refuses a Lima older than 2.3.0.
5. DNS: guest DNS goes to the gateway, which Lima's gvisor stack answers in-process (`e3-dns.txt`). How the host agent
   resolves upstream (libc/mDNSResponder or its own UDP) was not established. If it is its own UDP to the LAN
   resolver, uid-401 rules block it and boundary DNS fails (D-11 V13/V18 will show it). No exception is proposed for
   it.

## 3. Recommendation (U8B-03 pending review)

**C1 (D6-SEC v4.2), via one consolidated installer** (`scripts/capsule/d6-sec-update8b-install`).
- It is the smallest change that makes the boundary user's own control channel work and keeps every protected
  destination blocked.
- It uses only supported Lima settings (`ssh.localPort`) and needs no new daemon, relay or privileged executable.
- It keeps the trust boundary at "uid 401 = the runtime and its Lima".

A, A′ and B each require a patched Lima. The handoff excludes replacing the virtualization platform.

**An architectural finding for the owner.** Lima 2.3.0 has no non-TCP control transport on macOS, so a uid-scoped
boundary for Lima always has to pass that one TCP hop. If loopback must be closed entirely to uid 401, that needs
either a Lima change (an upstream ssh-to-Unix-socket option, rejected in PR #3979 review), or a privileged per-capsule
broker. Neither is proposed.
