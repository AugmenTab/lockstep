# Update 8B — owner decision packet (one decision, one command)

**Decision asked:** approve D6-SEC v4.2 (Candidate C1) and run it with the one command below.

**Recommendation:** approve.

Everything else in Update 8B is done, or waits only on this. See `docs/gates/P6/return-packet-update8b.md`.

## 1. Why a decision is needed

D-11 run 1 failed because the installed v4.1 policy blocks the boundary user's own Lima control channel (F-D11-1).
Lima 2.3.0 reaches the guest only through ssh to `127.0.0.1:<port>`, a TCP listener in the capsule's host agent,
whether or not it uses vsock. Both the client and the listener belong to uid 401, which v4.1 blocks from reaching
127.0.0.0/8.

Evidence, analysis and the alternatives are in `docs/gates/P6-U8B/control-channel-analysis.md`. No variant that
avoids a loopback pass is possible without patching Lima. Making the boundary usable therefore needs a **live
firewall change**, which only the owner can authorize (handoff §4, §5.2).

## 2. What changes on the host

All of it comes from one reviewed, integrity-bound installer: `scripts/capsule/d6-sec-update8b-install`, package
`docs/gates/P6-U8B/package-manifest.md`.

| What | From | To |
|---|---|---|
| `com.apple/100.lockstep` rules | 4 uid-401 blocks | 2 narrow passes, then the **same** 4 blocks |
| The passes | — | uid 401 only, `on lo0`, TCP only, `127.0.0.1` ↔ `127.0.0.1`. One is to ports 47400–47431 (the ssh client). The other is from those ports and **ACK-bearing packets only** (`flags A/A`): the host agent's replies, never a new connection. Stateless. No UDP. |
| `/etc/pf.anchors/com.lockstep.capsule` | v4.1 file | the v4.2 file (`docs/gates/P6-U8B/files/com.lockstep.capsule`) |
| `/etc/lockstep/pf-enforce.conf` | rules digest `bbbc46f5…` | the new rules digest (the table is unchanged; `lockstep-pf-enforce` is unchanged) |
| `/usr/local/libexec/lockstep-pf-attest` | Update 8A helper | F-D11-2 fix: ALTQ notices are benign, and a flushed child reports `anchor-absent` |
| Capsule Runtime release (`/usr/local/libexec/lockstep`) | `9f17d9d` (`7ccdcdb0…`) | `u8b-<rev>`: a fixed control port per boundary capsule, checked before and after every start, and the runtime works from `/`. The previous release is kept at `lockstep.previous`. |
| Owner's record (`.local/u8b-helper/capsule/host-boundary`) | v4.1 digest | v4.2 digest |

**Not changed:**
- pf's main ruleset, its options, enable state and `lo0` filtering;
- Apple's and InternetSharing's anchors;
- the sudoers rule, the account and the shared tree;
- the enforcement script and the LaunchDaemons;
- the owner's Lima VMs, containers and Brigid capsules.

The owner's existing capsules still render `localPort: 0`, so they stay current and are not touched.

## 3. What it protects and what it does not (the residual risks to accept)

**Still blocked:** every uid-401 TCP/UDP connection to the host's addresses (`(self)`) and to the private table,
including loopback, except the 32 control ports on 127.0.0.1. So the guest cannot reach host services, the LAN,
link-local addresses or the gateway's services.

**The new residuals**, from the analysis (§2):
1. The boundary user's own processes can reach `127.0.0.1:47400–47431`.
   - Only the installed runtime (through the narrow sudoers rule) and its Lima run as uid 401.
   - One capsule's runtime can reach another capsule's SSH port. That still needs the boundary user's Lima key, which
     no guest holds.
   - Any other process that binds a port in the range later (for example an owner process) is reachable by uid 401.
     The runtime checks the port only before and after each start. Keep 47400–47431 free of other services.
2. The reply rule passes ACK-bearing packets from the range to any 127.0.0.1 port.
   - Because a SYN never passes it, nothing can **open** a connection from the range (security review S1, fixed).
   - What is left is ACK/RST/data packets towards an existing loopback connection, which TCP sequence checks reject
     unless the sender already knows that connection.
   - Only uid-401 host code could even send them. The guest cannot: E2 showed that guest root cannot get traffic to
     host loopback at all through Lima's user-mode network.
3. A listener squatting a capsule's port is refused before the start (`ssh-port-in-use`), and after the start
   (`ssh-port-not-the-host-agents`).
   - Lima pins the guest's host key on first contact, so a later substitution is refused.
   - The first-boot trust-on-first-use window remains.
4. Guest root reaching host loopback is impossible today (E2). D-11 V19 repeats this check under v4.2 against a
   listener inside the range. Any Lima upgrade must re-run it.
5. Unchanged from Update 8:
   - ICMP (D6-SEC-3) and host-mediated DNS (D6-SEC-4) stay accepted residuals.
   - Whether guest DNS works under uid 401 is first measured by D-11 V13.
   - Policy-loss exposure up to ~30 s plus 15 s is measured, not prevented (V11).

**Rejected alternatives:**
- vsock (insufficient in Lima 2.3.0);
- a ProxyCommand (impossible, `-F /dev/null`);
- a separate control identity (needs patched Lima);
- a broad loopback exception (forbidden).

## 4. The one command

```sh
scripts/capsule/d6-sec-update8b-run
```

`sudo` asks for the administrator password once. Then:

> **Corrected by Update 8C:** "once" was wrong. The installation prompts once; D-11's `sudo -k` (the passwordless
> test) and any expired timestamp prompt again (typically 3–6 ordinary prompts in all). The owner's procedure is now
> `docs/gates/P6-U8C/operator-procedure.md` (`scripts/capsule/d6-sec-qualify`).

1. **Preparation** (unprivileged): the checks, and the package against its manifest.
2. **Installation**, which first refuses unless the host is exactly the Update 8 installation:
   - pfctl's parse (`-n`, nothing loaded) of the new rules must print exactly the forms the attestation accepts;
   - nothing may listen on the reserved ports;
   - no Lockstep process may be running.

   It then installs, and verifies: the attestation passes, the enforcement check passes, and the host and VM networks
   work. Finally it runs the **capsule-control smoke test** on a disposable boundary capsule.

   On **any** failure it reverts to the Update 8 installation and checks that the attestation passes again (exit 1).
   It never falls back to another design. If even the revert does not verify, it exits 2 and names
   `d6-sec-rollback`.
3. **D-11**, staged and attended: the full suite starts only after its own smoke test passes.
4. **Evidence**, collected with SHA256SUMS.

**Before running it:**
- `./lockstep stop` (and `scripts/service stop`);
- commit the Update 8B package. The installer refuses an uncommitted manifest; the Implementer's commit is listed
  in the return packet.

**To see everything without changing anything:** `scripts/capsule/d6-sec-update8b-run --plan`.

**After it, separately and deliberately:** reboot the Mac, then run
`scripts/capsule/d6-sec-update8b-qualify --post-reboot` (V10).

## 5. If you decline

The installed v4.1 policy stays as it is: fail-closed, attesting PASS, and boundary capsules unusable. D-11 cannot
qualify, R5's positive admission and Caesura stay blocked, and nothing else changes. Rolling back fully is still
`sudo scripts/capsule/d6-sec-rollback` (Update 8, §F).
