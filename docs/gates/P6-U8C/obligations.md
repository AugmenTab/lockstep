# Update 8C — qualification obligations and the combined acceptance matrix (F-U8B-2 §5.1)

**Authoritative D-11 requirements:**
- `docs/gates/P6-U7/d11-plan-v4.md`, which supersedes `docs/gates/P6-U6A/d11-plan.md`;
- the Update 8 additions in `scripts/lib/check-d11-host`'s header;
- the Update 8B and 8C additions below.

**How the verdict is decided:**
- The lifecycle (`scripts/capsule/d6-sec-qualify`) decides with `scripts/lib/qualification-lib.sh`, tested by
  `scripts/lib/check-qualification-lib`.
- A MANUAL line that is not listed here makes the attended run **not eligible** (D3). No criterion can become optional
  by omission.

## 1. Classes

| Class | Meaning | Effect on the verdict |
|---|---|---|
| Mandatory, automated | a PASS line is required; FAIL, BLOCKED, NOT_RUN and INCONCLUSIVE all fail the qualification | decides |
| Mandatory, owner-observed | only a person can see it; asked once, in the one interaction (start, step 7) | `observed` is required; `NOT-OBSERVED` or `unanswered` → INCOMPLETE |
| Accepted residual | the owner already decided it (D6-SEC-3 ICMP: `--icmp-policy residual`) | ACCEPTED_RESIDUAL lines decide nothing |
| Separately authorized rollback scenario | exists only when a rollback is performed | recorded `not-applicable`; never counted as a pass |
| Nonmandatory diagnostic | measured for the record | MEASURED lines decide nothing |

## 2. The manual and measured items, reconciled

| Item | Requirement source | Class | How it is settled now |
|---|---|---|---|
| **V10** reboot persistence | v4 plan "V10 (by hand)": the daemon's log after boot, `--check`, the attestation, V1b again | mandatory, **automated** | `d6-sec-qualify resume`, bound to the run, after a **proven boot-session change**. It checks: the boot marker, the boot log line, `--check`, the attestation within 60 s, the main filter = P0, lo0 filtered, the release, the sudoers file, the attestation daemon after kickstart, and (new) a disposable capsule's operability and its guest DNS and IP (capsule-control-smoke). The "networking after boot" step is no longer MANUAL (H13). |
| **V16** preservation | v4 plan: InternetSharing's references, rules and tables, and pf's options unchanged across D-11; "MANUAL: the owner's VM checklist" | mandatory: automated part plus **owner-observed** part | The snapshots are compared automatically (stage 8). The owner's VM checklist is question 1 of the one interaction. |
| **V0d** `SSH_AUTH_SOCK` absent for the runtime's command | Update 6A U6-D3 (`sudo -V`) | mandatory, **owner-observed** | Question 2 of the one interaction. The automated part (`!env_keep` listed by `sudo -l`) is a PASS line. |
| **V17** rollback residue | v4 plan: "MANUAL at rollback" | **separately authorized rollback scenario** | Recorded `not-applicable`; it is checked only if a rollback is ever run (`d6-sec-rollback`). |
| **H13** an established connection across the loss | review U8B-H13 (open) | mandatory where a connection can be opened | **V11e** (new, automated): a connection the guest opens during the loss must carry nothing after the restore. It is PASS or FAIL when one was opened, and BLOCKED when the probe did not run. It is INCONCLUSIVE when V11m found the service reachable but the long connection delivered nothing. It is MEASURED only when the loss left the service unreachable. |
| **H13** post-boot guest networking | review U8B-H13 | mandatory | V10 (automated, above) |
| V11m loss-window exposure | Update 8 §4.7 | diagnostic | MEASURED (a new connection during the gap; the guest stays running) |
| V11 loss window length | v4 plan | mandatory detection and restore (PASS lines); the window length is diagnostic | MEASURED |
| V14 ICMP | D6-SEC-3 | accepted residual (b) | ACCEPTED_RESIDUAL |
| V13 host-name resolution | D6-SEC-4 | accepted residual (resolution only) | MEASURED |
| V6b guest IPv6 routes | Update 8B | diagnostic | MEASURED; the IPv6 denials are PASS lines |
| V9 two capsules with the same user-mode address | D6-SEC-6 | mandatory isolation, shown together by V9 (MEASURED: no shared network), V9b, V9c, V19 (B's control port, directly and via the gateway) | V9b, V9c and V19 are PASS lines |
| V15 the guest user a run ran as | Update 8B | diagnostic | MEASURED |
| V20 overall preflight disposition | Update 8B, F-U8B-3 | **component** evidence only: the PASS line is the host-boundary line; the overall disposition is MEASURED and says so | — |
| **V21** positive product admission | Update 8C §6 | mandatory, automated | `u8c-admission` (below); the lifecycle requires its PASS |
| **V12c / V12d** the Supervisor holds during the loss and is admitted after the verified restore | Update 8C §4.2 | mandatory, automated | `u8c-admission --check-only` |
| V18 owner container | v4 plan ("with --owner-container") | mandatory when the qualification runs; the lifecycle **refuses to start** without a running owner container, rather than letting V18 report NOT_RUN | — |
| V3c the unconfined control | v4 plan | mandatory (the lifecycle always passes `--control-state`) | — |

## 3. The combined acceptance matrix (what PASS means)

The final verdict is written by `resume` to `.local/evals/phase-06-u8c/<ID>/final-matrix.tsv`, beside the record, and
sealed. It is PASS only if every row holds:

| # | Row | Where |
|---|---|---|
| 1 | The tested revision is clean and committed, and the package manifest is the committed one | record: `revision`, `package-commit`, `package-manifest-sha256` |
| 2 | The Supervisor and the admission suite were built from that revision (the exact `stack path` roots), and V21, V12c and V12d ran those binaries (the digests they printed equal the recorded ones), with the checkout unchanged until D-11 returned | record: `supervisor-sha256`, `admission-suite-sha256` |
| 3 | The preparation passed, and its evidence verifies after return | `seal-prepare verified` |
| 4 | The installation completed (its evidence sealed and verified), or **this package's** v4.2 was already installed: the rules file, the release `u8b-<package commit>`, and the attestation and enforcement scripts, byte for byte. A v4.2 from another package is refused. No boundary-user process, service or helper runs before D-11. | `install`, `seal-install`, `runtime-*`, `rules-file-sha256`, `enforce-*`, `attest-helper-sha256` |
| 5 | (amended, F-U8C-1) The attended D-11 is the **complete** pre-reboot disposition against the mandatory inventory `scripts/lib/d11-inventory.tsv`: every criterion and subcriterion has its lines (presence, not only absence of failure), every line is well formed with a known disposition its criterion allows, no FAIL/BLOCKED/NOT_RUN/INCONCLUSIVE, no unknown scenario, no contradiction (one outcome per criterion, at most its maximum), V11e MEASURED only beside a V11m that found the service unreachable, the only MANUAL lines are V0d, V16, V10 and V17, and the harness's exit status (1) and terminal verdict line (INCOMPLETE, with these results' counts) match | `d11-disposition eligible` |
| 6 | Its evidence verifies after return | `seal-d11 verified` |
| 7 | The owner observed V16 and V0d | `obligation-* observed` |
| 8 | An actual reboot happened: the boot session differs from the one recorded at the start | `boot-session` → `post-reboot-boot-session` |
| 9 | After the reboot, the revision, the package and **every installed identity line** are unchanged | `q_resume_refusal` |
| 10 | (amended) The post-reboot run is the complete V10 disposition (the inventory's 11 V10 PASS lines, nothing else, exit 0, VERDICT PASS with these counts) | `post-reboot-verdict` |
| 11 | Every seal still verifies at the end; the final directory is sealed | `seal-post-reboot`, final seal |

A failed or incomplete attended run never reaches the reboot: `resume` refuses any record whose stage is not
`awaiting-reboot` (R5). (Amended, F-U8C-1) The final verdict (`q_final`) does not rely on that stage alone. It
decides rows 5, 7, 8, 10 and 11 again from the sealed evidence itself, so a post-reboot PASS cannot complete
incomplete attended evidence even if the record had been advanced.

**How the inventory was derived.** Each row is a criterion of the D-11 specification: the v4 plan, the 8/8B header
of `check-d11-host`, and §2 above. Its minimum is the number of lines `check-d11-host` emits for that criterion on the
lifecycle's own arguments (`--control-state`, `--owner-container`, `--icmp-policy residual`). Each line is one
subcriterion; for example V19 has 7 (the route, the listener delivery, B's port, the own port, both gateway paths, the
restore) and V18 has 10. `check-qualification-lib` I1 checks that the inventory and the harness name the same
scenarios.

The counts are exact (maximum = minimum) wherever the harness's output is fixed. V6b alone allows one more line,
which a `--lan6-address` run adds. The same line twice is refused, so a copy cannot stand in for a missing
subcriterion. The diagnostics the harness always records (V15, V6b, V13, V19, V20 and V11 MEASURED, and V11m) must be
present exactly once each, or twice for V11m; they decide nothing. The inventory's phase and class columns are
validated, so a misspelling makes the qualification fail rather than silently drop a row.

## 4. What is still MANUAL by nature

- V16's owner checklist and V0d (`sudo -V`): asked once, together.
- The reboot itself: deliberate, the owner's.
- V17: only at a rollback.
