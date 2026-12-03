# Update 8C — independent review findings and dispositions

**The reviews.** Three independent, read-only reviews ran on 2026-11-28. Each was a fresh agent, given the handoff and
the code, not the Implementer's conclusions:
- **A**: the attestation transport, authentication and authority, control-port allocation, policy attestation, and
  residuals (handoff §10 items 1, 2, 7, 8);
- **L**: the qualification lifecycle, verdict logic, boot binding, package integrity and manifest finalization, and
  the D-11 changes (items 4, 5, 6);
- **P**: positive and negative product admission, the preservation of R5, R5 and R7 (item 3).

The corrections were then re-reviewed (`review-rereview.md`). Severity is the reviewer's.

**Outcome:**
- **No HIGH finding remains open.**
- Review A found no HIGH. It states explicitly that **R1 is resolved in code**. Its real-Mac positive qualification
  stays **BLOCKED** until v4.2 is installed.
- Review L found two HIGH findings, L1 and L2. Both are fixed.

The dispositions are:
- **fixed**: changed, with a regression test where one can be written model-free;
- **open**: reported, not changed (reason given);
- **residual**: listed in `residuals.md` and `decision-packet.md`.

## A — attestation transport and security

| ID | Sev | Finding | Disposition |
|---|---|---|---|
| A1 | LOW | `scripts/service` set nothing (attended) when `DIR/capsule/` existed without its configuration. | **Fixed.** The boundary is then required, with digest `missing` (`check-service-boundary` S0b). That the decision is made at service start is residual 16. |
| A2 | LOW | ±2 s across two clock domains (the Mac's and the Docker VM's). | **Fixed.** `clockSlack` is 30 s. Replay is prevented by the id and challenge. |
| A3 | LOW | The refactored per-run gate passed on only line 3 of the decision; an empty one would admit. | **Fixed.** The path detail is flattened to one line, and a fallback text is used when it is empty. |
| A4 | LOW | `translation-loopback` missed rules with no interface, pool and table targets, and IPv4-mapped loopback. | **Fixed** (Q8 +4). Residual 14 states its bounds. |
| A5 | INFO | `on ! lo0` and `no … on lo0` exemptions were refused falsely. | **Fixed** (Q8 +2 that still attest). |
| A6 | LOW | Stale-lock takeover race in the runtime. | **Residual 13.** It fails closed through the single-holder checks. |
| A7 | INFO | `port_answers` sees only what uid 401 can reach. | No change; the "after" listener-identity check decides. |
| A8 | LOW | Synchronous attestation load in the helper loop. | **Residual 12** (latency only). |
| A9 | INFO | A timed-out request's late answer stays in `results/`. | **Fixed.** The client also withdraws its unanswered request (U8C-C4). |
| A10 | INFO | `try SomeException` also swallows asynchronous exceptions in `attestThroughRunner`. | **Open, INFO.** It fails closed (unverified); the worker's own loop still rethrows asynchronous exceptions. |
| A11 | INFO | Freshness is only the snapshot's (≤ 60 s). | **Residual 10.** |
| A12 | INFO | A symmetric key proves only a key holder. | **Residual 11.** The documents say so. |
| T1 | LOW | The replay test was timing-only. | **Fixed.** The request must be consumed and journalled `replayed`. |
| T2 | LOW | `none_set` was vacuously true without the stand-in. | **Fixed.** The stand-in's argument file must exist and name `run`. |
| T3 | INFO | Nothing runs inside the real service container model-free. | **Open.** It is shown on the Mac by V21, V12c and V12d, which are blocked until installation. |

## L — qualification lifecycle and evidence

| ID | Sev | Finding | Disposition |
|---|---|---|---|
| **L1** | **HIGH** | "Already installed" accepted *any* v4.2, so it could qualify another package's runtime under this revision. | **Fixed.** `installed_package_refusal` requires the rules file, release `u8b-<package commit>`, and the attestation and enforcement scripts byte for byte. A v4.2 from another package is refused, with the restore step. It is re-checked after an installation. |
| **L2** | **HIGH** | Nothing stopped a non-D-11 boundary capsule from being under the policy-loss fault on the re-run path; the stop commands' results were ignored. | **Fixed.** `host_quiet_refusal` (no uid-401 process, no service, no helper) runs after the stop and again immediately before D-11. |
| L3 | MEDIUM | The owner container was not passed on; the installer's check is fixed to `personal-site-preview-1`. | **Fixed.** It is passed to `qualify` (new `--owner-container`). The installer's container is required when an installation will run. |
| L4 | MEDIUM | A recovery-required outcome counted as closed; the `UNFINISHED` marker was not checked. | **Fixed.** Stage `recovery-required` (unfinished until `abandon`); `start` refuses on the marker. |
| L5 | MEDIUM | Recovery was detected only at the start of a log line, and after the seal check. | **Fixed.** Any `RECOVERY REQUIRED` in the log or results, checked first. |
| L6 | MEDIUM | The record said PASS before the final seal. | **Fixed.** A failed final seal rewrites `final` to FAIL. |
| L7 | MEDIUM | Binaries were chosen by the first glob match, and the digests printed by the container were never compared. | **Fixed.** Exact `stack path` roots at the build; the newest build in the container; V21, V12c and V12d's printed digests must equal the recorded ones. |
| L8 | MEDIUM | HEAD and the clean tree were not re-checked after D-11. | **Fixed.** |
| L9 | MEDIUM | V11e fell to MEASURED when its probe did not run. | **Fixed.** BLOCKED if it did not run; INCONCLUSIVE if the service was reachable but nothing was delivered. |
| L10 | MEDIUM | The documents said D-11 destroys its capsules on interruption; `abandon` looked at processes only. | **Fixed.** The wording is corrected; `abandon` lists remaining records with the destroy command, and the interrupt message names the stage. |
| L11 | LOW | `resume` wrote into a sealed directory before refusing. | **Fixed.** Stage check first; the identity goes to a temporary file. |
| L12 | LOW | The installation evidence was not verified. | **Fixed.** `seal-install` is required, and re-verified at resume. |
| L13 | LOW | A refusal by `qualify` was reported as "evidence not intact". | **Fixed.** Exit 64 or 65 gives "refused". |
| L14 | LOW | B's control-port denial had no live listener. | **Fixed.** Live listeners for both ports, or BLOCKED. |
| L15 | LOW | `harness-sha256` was decorative. | **Removed.** The revision and clean tree, re-checked after D-11, bind the harness. |
| L16 | LOW | An "n" for V16 told the owner to rerun. | **Fixed.** It is a FAIL with "investigate, roll back if v4.2 caused it". |
| L17 | LOW | `abandon`'s enforcement fallback never printed. | **Fixed.** |
| L18 | LOW | No lock between concurrent starts. | **Fixed** (`.lock`). |
| L19 | INFO | Seals do not detect files *added* later; find errors were masked. | **Open, INFO.** Recorded; the outer seal covers what existed. |
| L20 | INFO | The identity omits the sudoers file and the plists; the exit-2 documentation was wrong. | **Partly fixed:** the exit codes are documented per command. Sudoers is checked by V10; the plists are **open, INFO**. |
| L21 | LOW | The admission container was unnamed. | **Fixed.** Named, and removed first in cleanup. |

## P — product admission

| ID | Sev | Finding | Disposition |
|---|---|---|---|
| P1 | MEDIUM | V21's negative ran after acceptance (vacuous). | **Fixed.** The mismatch is held twice **while the task is pending**, with no new invocation; the task then continues to acceptance. |
| P2 | MEDIUM | No loss *inside* a pass (the per-step re-check). | **Fixed.** `throughEngine` loses the policy after the pass's first check: held, no invocation. Live: V12c is a Supervisor check during the loss; V12b covers execution at the helper. |
| P3 | MEDIUM | Host-boundary holds were not logged by the deployed worker. | **Fixed.** Logged on change, with its end. They are not persisted to the database (documented). |
| P4 | LOW | The refusal guard's regex could never match. | **Fixed.** The helper's real wording, plus the journal's `end … refused`. |
| P5 | LOW–MED | A timed-out suite container could outlive its CLI. | **Fixed** (L21). |
| P6 | LOW | The attest-pass log line is written on change only. | **Fixed.** The latest decision in the dedicated helper's whole log must be a pass. |
| P7 | LOW | V21 copies `scripts/service`'s variables instead of using it. | **Open, LOW.** `check-service-boundary` holds the service to the same variables; the binaries are now bound by digest (L7). |
| P8 | LOW–MED | Clock skew. | **Fixed** (A2). |
| P9 | LOW | No assertion that work was pending. | **Fixed.** |
| P10 | INFO | `throughEngine` uses the direct runner. | **Open, INFO.** Combining the Supervisor gate with the helper gate is V21, on the Mac. |
| P11 | LOW | Unanswered requests become a backlog after a restart. | **Fixed** (A9). |
| P12 | INFO | What "bound to the helper" means. | **Residual 11.** The wording is corrected. |
| P13 | LOW | R5: the live gate is still covered statically; three checks precede admission. | **Open, LOW** (residual 15). |
| P14 | LOW | R7: a guest is left booted when capsule mode turns off; a VM is restarted after a run without admission. | **(b) Fixed:** a restart needs a fresh admission in version 2. **(a) residual 4.** |
| P15 | INFO | = A3. | **Fixed.** |
| P16 | INFO | R5 tables, fixtures and `parseAttestation`/`boundaryDecision`/`heldPass` are unchanged. | Confirmed. |

## Earlier findings closed by this increment

| ID (Update 8B) | Disposition now |
|---|---|
| **R1 (HIGH)** | **Fixed in code and reviewed** (`supervisor-attestation.md`). Real-Mac qualification: **BLOCKED** on installation (V21, V12c, V12d). |
| S5 (LOW) | **Fixed** (Q8, 14 cases). |
| S8 (LOW) | **Fixed** (U8C-P5–P7). |
| H13 (open part) | **Fixed** (V11e, V10 post-boot networking). |
| H20 (open part) | **Fixed.** One combined verdict (`d6-sec-qualify`). The extra `sudo -k` prompt remains by design and is documented. |
| R5 (LOW) | **Open, LOW** (P13). |
| R7 (LOW) | **Partly fixed** (P14b); residual 4. |
| H5 (LOW) | **Open** (residual 5). |
