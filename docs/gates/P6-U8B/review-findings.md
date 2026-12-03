# Update 8B — independent review findings and dispositions

Three independent read-only reviews were run on 2026-11-28. Each was a fresh agent; it was given the code and the
handoff, not the Implementer's conclusions:
- **S**: the security of the v4.2 candidate and its installer;
- **H**: the D-11 harness and the operator scripts;
- **R**: R5 admission.

A fourth review (re-review) checked the corrections; see §4. Severity is the reviewer's.

The dispositions are:
- **fixed**: changed, with a regression test where one could be written;
- **open**: reported, not changed (reason given);
- **accepted**: a residual put to the owner in `decision-packet.md`.

## 1. Security review (S)

| ID | Sev | Finding | Disposition |
|---|---|---|---|
| S1 | HIGH | The reply pass `from 127.0.0.1 port 47400:47431 to 127.0.0.1` was stateless with any flags. Any uid-401 socket bound to a source port in the range could open a connection to any loopback service. | **Fixed.** The rule is now `flags A/A`: replies only, never a connection's first SYN. The attestation accepts only that form; `check-host-boundary-effective-u8b` Q3 refuses the old form. |
| S2 | HIGH | Root ran and installed owner-writable files after checking them at one moment. Bash reads a script incrementally. | **Fixed.** The installer is one compound command, read before it runs. Every package file is copied into a root-only stage and verified there (manifest digest, and git blob equal to the package commit's). Only that copy is executed or installed. Test: `check-d6-sec-update8b-install` U19 (an origin file swapped mid-install is not installed). |
| S3 | MEDIUM | Root wrote into the owner-owned evidence directory (symlink and file swap). | **Fixed.** Root writes only into `/var/db/lockstep-update8b/run-*` (0700). The owner's directory is made by the owner and gets a copy, made as the owner. Test: U19. |
| S4 | MEDIUM | The F-D11-1 drop is not shown per rule; SYN_SENT fits a dropped reply better than an RST'd SYN. | **Partly addressed.** The installer records the child's per-rule counters before and after its smoke test, and both pass rules are installed. A per-rule attribution of the v4.1 drop needs root; it stays inferred (`control-channel-analysis.md` §1). |
| S5 | LOW | nat/rdr in the child was unchecked. | **Fixed.** The installer refuses a parse with lines other than the table and the six rules, and translation rules in the child before or after the load (U17, U18). The attestation does not yet refuse an lo0 `rdr`; that would need root to install. **Open, LOW.** |
| S6 | LOW | A latched enforcement state made the revert fail with certainty. | **Fixed.** The precondition `lockstep-pf-enforce --check` must pass (U16). |
| S7 | LOW | Revert robustness: no marker after a crash; the exit-2 text was not factual. | **Fixed.** An `UNFINISHED` marker refuses a rerun (U15). The exit-2 message states the child digest, the release and the daemons. |
| S8 | LOW | Control-port checks: only at start; `free_ssh_port` takes no lock. | **Open, LOW, fails closed.** A concurrent provision picks the same port; the second start is refused by `ssh-port-in-use`. Host-key pinning is trust-on-first-use (residual 3). |
| S9 | INFO | Guest-root reachability: no capture; IPv4 only. | **Accepted residual 4.** D-11 V19 measures it under v4.2, now against a live listener, with the route verified. |
| S10, S11 | INFO | The attestation's exact-match check, and the "Table does not exist" case. | No change needed. Both fail closed. |
| — | — | `host-boundary-effective` is run from the owner-writable tree. | The installer now runs the **staged** copy. The product attestation's trust root stays the owner's checkout (existing design). |

## 2. Harness review (H)

| ID | Sev | Finding | Disposition |
|---|---|---|---|
| H1 | HIGH | Results were written tab-separated and grepped with spaces, so stage 6 could never run. | **Fixed.** Callers test `d11_last`. Guard: `check-d11-lib` L23. |
| H2 | HIGH | `run` could exit 0 on the smoke's VERDICT line; `signed_run` was undefined in stage 7. | **Fixed.** A synchronous `verdict.txt` plus the exit status. `signed_run` is always defined and returns 1 without a helper. |
| H3 | HIGH | The stage-7 restore could fail silently once the sudo timestamp expired. | **Fixed.** `enforce_in` runs `sudo -v` first and prints a loud RECOVERY line, in the trap too. The preflight bound inside the window is cut to 300 s, and V12b runs before V12. |
| H4 | MEDIUM | A denial passed on "refused" without a live listener. | **Fixed.** `deny_lan` needs a persistent listener reachable from the host before and after the probe, and the child's block counters rising above an idle window. V8b adds live 127.0.0.1 listeners. |
| H5 | MEDIUM | Counters were attributed by time window. | **Mitigated.** The rise is compared with an idle window of the same length. pflog capture is not used. **Residual, LOW.** |
| H6 | MEDIUM | V19 had false-pass paths. | **Fixed.** `ip route get` must show `via 192.168.5.2 dev eth0`, and the listener must be live. `error` is INCONCLUSIVE. There is no forced corroboration. |
| H7 | MEDIUM | The gateway path to the control range was not probed. | **Fixed.** V8b tests 192.168.5.2:47431 against a live owner listener on 127.0.0.1:47431. |
| H8 | MEDIUM | V9 could reach A's own address. | **Fixed.** When A and B have the same address, the result is MEASURED. V9b (cross-project refusal) and V9c (workspace isolation) are added. |
| H9 | MEDIUM | V3u/V14 did not show the traffic left the guest. | **V3u fixed:** block-counter corroboration, otherwise INCONCLUSIVE. **V14 open:** ICMP stays the accepted residual. |
| H10 | MEDIUM | `bounded` used `kill -0`, which gets EPERM for sudo's commands. | **Fixed.** Liveness from `ps`, zombies excluded, and a grace of `BOUNDED_GRACE` (5 s). `check-bounded` K11 and K12. A test with a real sudo is not possible model-free. |
| H11 | MEDIUM | Staging gaps. | **Fixed.** Stage 1 names stage 2's scenarios. Stage 7 runs only when sudo is given, otherwise NOT_RUN. V11b does not start while V11's daemon is out. Stage-5 duplicate NOT_RUN lines remain (cosmetic). |
| H12 | MEDIUM | The inverted lo0 grep passed when pfctl failed. | **Fixed.** `lo0_state` reports filtered, skipped or unreadable (BLOCKED). |
| H13 | MEDIUM | Plan coverage gaps. | **Fixed:** V7b stop/start persistence, V9b, V9c, V18b (capsule B's public network), V11m (loss-window exposure and guest activity, MEASURED), V17 MANUAL again, and V10 rechecks of the release and sudoers. **Open:** an established connection's survival across the loss, and post-boot guest networking (MANUAL, via the smoke test). |
| H14 | LOW | V6b probed `::1`, the guest's own loopback. | **Fixed:** removed. |
| H15 | LOW | `Invalid argument` counted as unreachable. | **Fixed:** it is now `error`, which is INCONCLUSIVE. |
| H16 | LOW | The smoke test's S7 had no nonce; S4's port regex was wrong. | **Fixed.** |
| H17 | LOW | V15a and V5 statuses. | **Fixed.** The key is verified after the write; V5 runs under `set -e`. |
| H18 | LOW | d11c was not in the trap. | **Fixed.** |
| H19 | LOW | `bounded` zombie race; `printf \| grep` under pipefail. | **Race fixed (K12).** The pipefail SIGPIPE fails safe (not-executed). |
| H20 | LOW | Operator issues. | **Fixed:** `qualify --post-reboot` records a failed attestation as V10's result. **Open:** stage 1's `sudo -k` is needed to prove the rule is passwordless, at the cost of one more prompt. Nothing combines the attended run and the reboot run into one verdict; the owner reads both. |
| H21 | LOW | The first baseline smoke summary was wrong. | **Fixed:** `SUPERSEDED.txt` explains it. |

## 3. R5 review (R)

| ID | Sev | Finding | Disposition |
|---|---|---|---|
| R1 | HIGH | The deployed Supervisor never attests. It runs in the `lockstep-service` container; nothing sets `LOCKSTEP_UNATTENDED_HELPER_STATE`; the container cannot read the Mac's snapshot. | **Open; reported (U8B-14 PARTIAL).** The minimal fix touches the typed runner protocol, the Supervisor's run loop, the helper and the launcher, and cannot be positively qualified before v4.2 is installed. It is the next increment. Design (the reviewer's): an authenticated runner request `attest`, answered by the helper's `capsule_run_admission`; an in-container client named by `LOCKSTEP_HOST_BOUNDARY_ATTEST`; `scripts/service` setting both variables in unattended mode. `parseAttestation`, `boundaryDecision` and `heldPass` stay unchanged. Until then, the host-side execution boundary (the helper) refuses every unattended capsule run without a passing attestation, so execution fails closed, but the Supervisor sees `capsule-boundary-refused`, not `host-boundary-lost`. |
| R2 | MEDIUM | The shell decider was more permissive than the Supervisor: stderr volume, trailing newlines, characters versus bytes, NUL. | **Fixed.** Files instead of `$(...)`; 4096-**byte** limits on both streams; NUL, control and non-ASCII bytes are unverified; `LC_ALL=C`. Scenarios `loud-stderr`, `loud-stdout` and `nul-output` are held to `unverified` on both sides (shell and Haskell). |
| R3 | MEDIUM | The table's escapes differed between the sides. | **Fixed.** Only `\n` is an escape, on both. |
| R4 | MEDIUM | An attended v2 preflight said WARN while the helper refused. | **Fixed.** A v2 configuration FAILs the preflight without the attestation. |
| R5 | LOW | The live (role) run gate is covered only statically. | **Open, LOW.** Both gates call the same function, and E checks the wiring. |
| R6 | LOW | A stale announcement outlived the helper. | **Fixed.** `control-helper` removes it at exit. |
| R7 | LOW | The guest starts before admission. | **Open, LOW, documented.** A start gives the guest only the uid-401 network, which the policy confines. Work admission is per run. |
| R8 | LOW | The `LOCKSTEP_HOST_BOUNDARY_ATTEST` override is honoured in production. | **Accepted.** Only the owner sets it, and the owner's account is the trust root. The Supervisor reads the same variable. |
| R9 | LOW | `$(...)` waited for lingering writers. | **Fixed** with R2. |
| R10, R12 | INFO | Process context; Haskell style. | hlint: no hints. No change. |
| R11 | INFO | The library was sourced conditionally. | **Fixed:** sourced unconditionally. |

## 4. Re-review of the corrections

Recorded in `review-rereview.md`.
