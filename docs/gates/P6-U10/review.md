# P6-U10 independent review of the investigation packet

- **Reviewed:** `docs/gates/P6-U10/investigation-packet.md` against `.local/plans/phase-06_update10.md`, with the appendices, `docs/architecture/dev-capsules.md`, `Kernel/HostBoundary.hs`, `scripts/runner/provider/egress-proxy`, and Phase 6 §15 and §17.
- **Method:** read-only. One documentation check against the QEMU invocation manual (`-netdev user`, `-sandbox`, `-nodefaults`). Nothing was run or installed.
- **Reviewer stance:** adversarial. A point is raised only where the packet states something more strongly than its evidence, or where a handoff requirement is missed.

## Verdict: ACCEPT WITH CHANGES

**What holds up:**
- The direction is sound: structural confinement instead of repairing a mutable host firewall, and one backend for all three platforms.
- Simplified Lima is eliminated on a measurement (E-L P3 reached the host LAN), which is the right kind of evidence.
- The packet is honest that X1 is unrun.

**What must change before the owner decides on O1–O4:**
- The guestfwd design as written is probably not workable.
- One security regression is not disclosed: removing uid 401.
- Several security claims need to be demoted from fact to X1 pass criteria.
- The Docker Sandboxes elimination over-reaches.

## Findings

### HIGH

**H1. The guestfwd chardev form cannot serve a proxy.** Location: §0, §4.3 step 1, §7 diagram.
- **Problem:** the packet uses `guestfwd=tcp:10.0.2.100:3128-tcp:127.0.0.1:Q`, which is the chardev form. The QEMU manual says a chardev given to guestfwd is "used throughout QEMU's lifetime". That means one host connection, opened once at QEMU start, carries every guest connection to that address.
- **Consequences:**
  - Concurrent CONNECTs (apt, `docker pull`, compose) would share one byte stream.
  - X1 step 4 ("restart the proxy, egress resumes without guest changes") cannot pass without chardev reconnect semantics.
  - QEMU start may fail when the proxy is not yet listening.
- **The alternative has its own problem:** the per-connection form is `-cmd:` (a process is "spawned for each connection"). On Windows it is untested (research W3). It also conflicts with `-sandbox on`'s spawn restriction (see H2).
- **Required change:**
  - State the forwarding form explicitly.
  - Make "N parallel CONNECTs through one guestfwd" and "proxy restart" X1 pass criteria.
  - Name the fallback if neither form works: `-cmd:` running a stdio shim, or `-netdev stream` to a Lockstep endpoint.
  - Remove "Structural... no route" wording that implies the forwarding mechanics are already settled.

**H2. Removing uid 401 leaves an undisclosed security regression in QEMU/slirp exposure.** Location: §0 "Removed", §7, §8, M2 ("Runs as the owner uid").
- **Problem:** today the Lima host agent and VM run as `_lockstep_capsule` (uid 401). The proposal runs `qemu-system-*`, including libslirp, which parses every guest packet in host user space, as the **owner's uid**.
  - libslirp has a real memory-safety CVE history: CVE-2019-6778, CVE-2020-7039, CVE-2020-8608, CVE-2021-3592..3595.
  - QEMU on macOS has no process sandbox, unlike vz's XPC service.
  - A guest-to-QEMU escape would therefore land directly in the account that holds every repository, the keychain and the PostgreSQL credentials.
- **Gap in the packet:** it lists "guest-root isolation: Doc" but never names the VMM itself as attack surface. Research L11 shows that surface is live even for Lima.
- **Required change:** add a §7 "residual risk" paragraph that states this regression. Then either:
  - propose the cheapest mitigation per platform: Linux `-sandbox on` (seccomp; check its compatibility with `-cmd:` in H1) and keeping the QEMU version pinned and current; on macOS, accepting the risk explicitly; or
  - make it an owner decision (a new O-item) whether a dedicated unprivileged uid is worth its one-time admin cost.

**H3. "No route exists" and the fail-closed claims are stated as fact before any evidence.** Location: §0 "Why it holds", §1 last paragraph, §7 items 2–3, §10.1, §13 ("R7 closed by construction").
- **Problem:** these are written as established properties. The only evidence is documentation plus a 2011 code patch (research Q2, which itself marks DNS, ICMP and IPv6 under restrict as Unknown). Q3 records a history of restrict/hostfwd/guestfwd regressions.
- **Specific gaps:**
  1. **IPv6.** User networking enables IPv6 by default ("If neither is specified both protocols are enabled"). Whether libslirp's restricted-mode SYN check covers IPv6 is not established. The launch line has no `ipv6=off`.
  2. **Unfixed launch profile.** `tftp=`, `smb=`, `bootfile=`, additional `-netdev`/`-nic`, default devices and a QMP/HMP monitor are not forbidden. A monitor can `netdev_add` an unrestricted NIC at runtime, so auditing argv alone would miss it.
  3. **The attestation is self-reported.** `network=restricted-proxy` comes from the runtime that launched the guest. Handoff §8 says "A backend must not receive authority simply because it reports itself ready."
- **Required change:**
  - Define the mandatory launch profile in the packet: `-nodefaults`, exactly one `-netdev user,restrict=on,ipv6=off` with no `tftp`, `smb` or `bootfile`, and no monitor (or a monitor that only the runtime holds, queried with `query-*` as part of the audit).
  - Add IPv6 with `ipv6=on` left at its default as an explicit X1 probe, so the reason for `ipv6=off` is measured.
  - Rephrase §0, §1 and §7 as "designed to; confirmed only if X1 passes".
  - In §10, say that D-11R's independent probes (guest-side denial tests) are what qualify the guarantee. The `inspect` field only shows that the qualified configuration is the one running.

### MEDIUM

**M1. The hostfwd SSH control contradicts the research and lacks client hardening.** Location: §0 "Control", §7.
- **Problem:** research bottom line 7 says control goes "never over the workload NIC". hostfwd SSH runs over the same slirp netdev as the workload. "Inbound-only" is only true if the host SSH client cannot open reverse channels.
  - The user's `~/.ssh/config` could enable ForwardAgent or RemoteForward, which would give guest root a path back to the host.
  - The hostfwd port on 127.0.0.1 is reachable by every local process.
- **Required change:** choose one channel rather than "SSH or virtio-serial". If SSH stays:
  - require `-F` pointing to a Lockstep-owned config, with `ClearAllForwardings yes`, `ForwardAgent no` and pinned host keys;
  - add a guest-initiated reverse-forward attempt to X1 step 2.

**M2. The hostname allowlist is a new, unrequested restriction, and CONNECT-only egress breaks engineering capability.** Location: §1 "Controlled outbound", §7, M1.
- **Problem:** dev-capsules.md §7 allows all public egress today. Handoff §3 requires denial of host and private addresses, not a hostname allowlist. The packet adds one silently, which goes against handoff §3: "do not invent additional requirements".
- **Capability impact:** CONNECT-only egress also fails for:
  - apt's default `http://` archive URLs;
  - git over SSH;
  - container RUN steps and compose services that do not inherit `HTTPS_PROXY`;
  - any non-HTTP TCP.

  That hits §3.1 "install necessary guest dependencies" and Docker/Compose support.
- **Required change:**
  - Make the default policy "any public destination, refuse private, loopback and host addresses", matching the incumbent. Offer an allowlist only as a per-project option, as an owner decision.
  - State plain-HTTP forwarding as a requirement.
  - Add in-guest container builds that do network I/O to X1 step 3.

**M3. The Haskell proxy rewrite is not weighed against reuse.** Location: §11 D-5, M1, O5.
- **Problem:** the handoff's first principle is "prefer adopting a suitable maintained capability". Research P3 found smokescreen, which already does resolve-then-refuse-non-public, deny and allow ranges, and self-connect blocking. The existing Python `passthrough` mode (`egress-proxy:903-1012`) already does CONNECT with an allowlist and a ledger, but has no private-range refusal. Neither option is compared.
- **Required change:** add a three-line comparison with a reason. Reasonable reasons would be: the proxy becomes the security boundary, so it belongs in the Haskell substrate; or smokescreen has no Windows build and is a Go dependency. Then:
  - Let X1 use the existing passthrough proxy plus a private-range check. Building a separate "short allowlist CONNECT proxy" is throwaway work.
  - Decouple M1 from X1. As written, M2 depends on both, which is correct, but O2 bundles "a small CONNECT proxy" without saying which one.
  - The private-range refusal must also cover IPv4-mapped IPv6, NAT64, 0.0.0.0/8 and multicast. "The host's own addresses" must be re-enumerated at connect time, because DHCP, VPN and InternetSharing change them.

**M4. The Docker Sandboxes elimination over-reaches in places.** Location: §0, §3 "Eliminations".
- **Problem:** some of the reasons given are not hard constraints in the handoff, and some contradict the packet itself:
  - **(a) Redistribution.** The packet also has users install QEMU from their package manager (§6), so "could never ship it" applies equally to the recommendation.
  - **(b) MCP gateway.** `--static-mcp none` and `mcp.forceLocalGateway=true` are documented (research §9). The remaining question is whether the gateway process can be absent. That is Unknown, not a conflict.
  - **(c) Pre-1.0 churn.** A preference, not a hard constraint.
  - **(d) Subscription `/login` in the VM.** The packet itself says the CLI stays outside. That makes it a non-issue, not a conflict.
  - **(e) "No mandatory external control plane".** This phrase does not appear in handoff §3. It appears only as an investigation item in §6.
- **Required change:** rest the elimination on what §3.3 actually requires: the mandatory Docker account and session expiry; org policy overriding local policy; required docker.com reachability (local-first); and the SSA §3.1.6 "not for hardened or highly secure systems" clause. List (a)–(d) as secondary.
  - Also acknowledge the trade-off honestly. sbx would provide a maintained VMM, a proxy and a Windows path that the QEMU route has to build or prove, so "gives nothing QEMU does not" is wrong.
  - Make "reject sbx because of the account requirement" part of O1, so the owner, not the Implementer, decides whether a Docker login is acceptable.

**M5. D-11R drops the scenario that killed v4.2, and has no pass/fail definition.** Location: §13 D-11R bullets, M5.
- **Problem:** host network churn (Docker or InternetSharing churn, the R2 condition) and host IP change are deferred to the unattended row. They are cheap, they test the exact failure class this migration exists to remove, and they belong in the attended D-11R.
- **Further gaps:**
  - D-11R has no scenario IDs and no mapping from D-11's V-numbers to kept/dropped. Without that mapping, "D-11 is not waived" (O3) cannot be checked.
  - "Haskell or small shell driver" leaves the door open to the D-10 drift that the packet itself criticises.
- **Required change:**
  - Add a V-number → D-11R mapping table, with one pass criterion each.
  - Move churn and host-address change into D-11R.
  - Specify the driver as a Haskell test executable over the existing runtime ops, unless justified otherwise in the Contract (§12).

**M6. O4's "attended Caesura" needs a definition, and the Supervisor's attended path skips the boundary check.** Location: §13 steps 4–5, O4.
- **Problem:** `Kernel/HostBoundary.hs:54` returns `Proceed` for `BoundaryNotRequired`, which is the attended mode, whatever the attestation says. Under O4, the only check would be the runtime's own pre-start audit, and nothing would re-check between Work Units.
- **What legitimises O4:** Phase 6 §17.4 already allows an "explicitly authorized, attended exploratory trial... not equivalent to passing the final unattended Gate D criterion". O4 should cite that clause rather than read as a new sequencing exception.
- **What "attended" must mean:** P6.12 proceeds "automatically between eligible Work Units", so the term needs a definition. Otherwise O4 risks reclassifying unattended operation as dogfood, which handoff §10 forbids.
- **Required change:** O4 must:
  - cite §17.4;
  - state that the trial is not Gate D;
  - define "attended" (the owner present for the whole run, with a bounded duration and budget, and kill authority);
  - require `BoundaryRequired` (the new `inspect` check) for this trial even though a person is present;
  - add the P6.11 model-free regression after M2 to the dogfood row, because M2 changes application behaviour.

### LOW

**L1. The removal numbers are inconsistent.** Location: §0.
- **Problem:** "roughly 1,500 production" omits the 1,586 install/rollback lines (§2). The 9,600 qualification figure includes a ~5,300-line guess (inventory.md:112).
- **Required change:** say "≈3,000 production (pf 1,471 + install 1,586), ≈9,600 qualification (estimate)".

**L2. Deliverable 2 is not mapped.** Location: acceptance map.
- **Problem:** handoff §14 deliverable 2 (the universal versus backend-specific responsibility map) has no row. The map exists at inventory.md:145-156.
- **Required change:** add a row, or a sentence in §2, pointing to it.

**L3. Platform-row cells are inconsistent.** Location: §3 table, "Windows support" for QEMU.
- **Required change:** add "guestfwd on Windows untested (research W3)". The Linux row should note that the `kvm` group is one-time admin, consistent with §5.

**L4. The X1 failure route does not cover partial results.** Location: §4.3 last line.
- **Problem:** "A FAIL in step 2 or 4" leaves out step 3 (Docker/Compose through the proxy) and step 5 (cross-capsule). A step-3 failure breaks §3.1 engineering capability and must also return to the owner.
- **Required change:** state the consequence of a failure in any step.

**L5. The §15 invalidation list is missing Phase 4 runner/provider checks.** Location: §15.
- **Problem:** the 4,734 lines of Phase 4 runner/provider checks are affected by the proxy rewrite (inventory.md:155) and should be listed as "re-run after M1".

## Summary of required changes before owner decision
1. Fix or explicitly test the guestfwd concurrency and restart issue (H1).
2. Disclose the owner-uid VMM risk and decide how to mitigate it (H2).
3. Demote the structural claims to X1 criteria, and fix the launch profile: `-nodefaults`, `ipv6=off`, no tftp/smb, no monitor (H3).
4. Choose and harden the control channel (M1).
5. Default egress to "public-only" and avoid a new allowlist requirement (M2).
6. Justify the proxy rewrite against reuse (M3).
7. Re-ground the sbx elimination (M4).
8. Give D-11R a V-number map and include churn (M5).
9. Tie O4 to Phase 6 §17.4 with `BoundaryRequired` (M6).
