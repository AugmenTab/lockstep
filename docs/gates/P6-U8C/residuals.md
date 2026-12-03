# Update 8C — bounded security hardening (§8) and the residuals that remain

## 1. Resolved in this increment

| Item | What changed | Evidence |
|---|---|---|
| **S5** translation rules and loopback | `host-boundary-effective` refuses `translation-loopback` for any `nat`, `rdr` or `binat` rule, in the main ruleset or a snapshotted translation anchor, that acts `on lo0` (or `on ! lo0`), or that translates to `127.x`, `::1` or lo0's own address. Such a rule would make another destination look like the control channel, because the child's pass rules match the translated packet. The Mac's own translation rules, which are for its bridges, still attest. | `check-host-boundary-effective-u8b` Q8 (8 cases); u6a, u7, base and R5 suites unchanged and passing |
| **S8** control-port allocation | `capsule-runtime`: the port is chosen and recorded under one lock (`locks/ssh-ports`, a stale holder is taken over). Only capsule **record** files hold ports: a run's `.run.out`, which a guest writes, never does. A port something already answers on is skipped. Every start checks that exactly one record holds its port (`ssh-port-conflict`). | `check-capsule-boundary` U8B-P2 (now on a stopped capsule's own port), U8C-P5, P6, P7 |
| **V19** the passed range | V19 now also probes the capsule's **own** control port: its host agent's live listener, verified listening, from guest root with loopback routed out. It probes both capsules' control ports through the gateway too. The live-listener control (47431), the delivery probe with eth0 evidence, and B's port are kept. | `check-d11-host` stage 6 (runs on the Mac at qualification) |
| **H13** established connection across the loss | **V11e**: a connection the guest opens during the loss must carry nothing after the restore. PASS or FAIL when one was opened; MEASURED when none could be. | `check-d11-host` stage 7 |
| **H13** post-boot guest networking | V10 runs a disposable capsule's smoke test after the boot; its guest's DNS and IP must work | `check-d11-host --post-reboot` |
| Cleanup and fault-stage recovery | The lifecycle records an interruption (`stage interrupted`). It refuses a new start while any qualification is unfinished. `abandon` first shows the enforcement check and any remaining D-11 or smoke capsule. D-11's own trap still puts the fault back. | `d6-sec-qualify`; `check-qualification-lib` R5 |

## 2. Open, with their exact limits

1. **The reserved range is not exclusive.**
   - The runtime's checks (records, lock, before/after each start, the host agent's own listener) make an accidental
     collision fail closed.
   - **Nothing makes the runtime the only process able to bind 47400–47431.** Any later owner or uid-401 process that
     binds a port there is reachable by uid 401 (decision packet residual 1).
   - D-11 V19 reports this as MEASURED, not as a property.
2. **Trust-on-first-use of the guest host key.** Lima pins the key at first contact; the first-boot window remains (8B
   residual 3).
3. **R5 (LOW): the live role-run gate.**
   - `execute_capsule_live_run` calls the same `capsule_run_admission`, before any exchange, runtime or provider
     container for the run. That shared decision is now exercised directly through the helper's attestation answer
     (U8C-A1–A4) and the run-write and run-readonly gates (U8B-R1–R3).
   - A real live run's gate needs the native-auth provider path (a logged-in auth volume, the provider image), which no
     model-free fixture has. It stays covered by its call site only.
4. **R7 (LOW): the guest starts before admission.**
   - The helper starts the configured capsule at its own start (`init_capsule`, `caprt start`), before any
     attestation. Admission bounds only **new work**.
   - Consequences beyond the 8B note:
     - a boundary guest runs with the uid-401 network as soon as the helper starts, whether or not the policy is in
       force at that moment;
     - code a previous run left in the guest's persistent workspace or system (for example a service an Implementer
       run installed as guest root) can run and use the network at any time, including during a policy-loss window.
   - The host policy still confines it: uid 401 cannot reach the host, the LAN or private ranges. During a loss, the
     window is the measured V11/V11m exposure (about 30 s plus 15 s).
   - A helper whose capsule mode turns off *after* `init_capsule` started the capsule (template stale, verification
     capsule not ready, no host agent) leaves that guest running (review P14a).
   - **Changed (review P14b):** after a run, the helper restarted a VM the runtime had stopped without any admission.
     In version 2 it now restarts it only while the boundary admits; otherwise the next run starts it after its own
     admission.
   - Otherwise unchanged (no architecture change in this increment). Mitigations available to the owner: disposable
     capsules for unattended work, and reprovisioning after untrusted runs.
   - **Still open, explicitly tracked (amendment §4).** The first unattended qualification uses disposable capsules
     only: `u8c-admission` (V21) refuses a capsule or verification capsule whose record is not `disposable yes`. This
     restricts the qualification; it does not resolve R7. Unrestricted unattended execution in persistent capsules is
     **not** authorized by a passing qualification and needs its own decision.
5. **H5 (LOW):** pf's block counters are attributed to a probe by comparison with an idle window, not by pflog.
6. **ICMP (D6-SEC-3) and host-mediated DNS (D6-SEC-4):** accepted residuals, unchanged.
7. **A policy lost while a role runs:** the Supervisor's and the helper's checks are made at execution boundaries. A
   run already in progress finishes its invocation, up to its own limit. This is unchanged from the Update 3 contract,
   and it is not a kill switch.
8. **The helper is the attestation's only witness for the Supervisor.**
   - The Supervisor trusts a signed answer from whoever holds the runner key: the owner's account (the existing trust
     root, 8B R8).
   - A compromised owner account can forge any answer. That is outside the boundary's threat model: the boundary
     confines the **capsule** user.
9. **An unanswered attestation holds for up to about 15 s** (`attestWaitTicks`) per check, while a SIGKILLed helper's
   requests stay unanswered. This fails closed, but it is not fail-fast. The Supervisor withdraws each unanswered
   request, so a restarted helper has no backlog.
10. **Freshness is the snapshot's (review A11).** A pass is only as fresh as the root helper's snapshot, which may be up
    to 60 s old (`--max-age`). A policy lost less than 60 s before a check can still pass that check, at the Supervisor
    and at the per-run gate alike. This is unchanged from Update 3, and V11 measures the detection delay.
11. **The signature proves a key holder, not the helper (review A12, P12).** The runner key is symmetric, and the
    service container holds it. A signed `attest-boundary` answer therefore proves that a holder of the runner key
    wrote it: the helper, or the service itself. A compromised service can lie only to itself, because the helper
    re-gates every run. Qualification evidence never treats such a file as the helper's testimony; V21's evidence is
    the helper's own log and journal.
12. **Load (review A8).** Every check is a synchronous attestation in the helper's runner loop (`host-boundary-effective`
    plus a process listing). That means at least two per engine pass (2 s), plus one per step, clarification and
    draft. A cancel can wait behind one attestation, which takes at most 10 s. This affects latency only.
13. **Stale-lock takeover in the runtime (review A6).** Two waiters taking over a dead holder's lock at once can both
    proceed. The post-write single-holder check and the start check then refuse; this fails closed.
14. **S5 bounds.** The attestation now refuses translation rules on lo0, with no interface, to loopback (including
    IPv4-mapped), and to a pool or table. Translation rules inside anchors are seen only when the root helper
    snapshotted them (`nat-contents`); the installer refuses translation in Lockstep's own child.
15. **R5 detail (review P13).** In `execute_capsule_live_run` three things come *before* admission: the argument
    check, the native-auth check, and a provider-image `claude auth status` container (network none, read-only; no
    capsule effect). During a loss, a live run can therefore be refused as `not-authenticated` or for its arguments,
    rather than as `capsule-boundary-refused`.
16. **The service decides "required" once, at its start** (review A1). A capsule configuration created or changed
    afterwards takes effect at the next service start. Until then, a v1-started service sees the helper's per-run
    refusals.

## 3. Not done, by scope

No new privileged service, no change to the selected architecture, and no live installation or disruptive
qualification. Real macOS qualification of everything above is **BLOCKED** until the owner authorizes and runs the
procedure (`operator-procedure.md`).
