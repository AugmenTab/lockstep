# Return: Phase 06 Update 9B — first D-11 execution against v4.2 (FAILED; evidence)

**Overview:**
- **Run:** qualification `q-20261201t020842z-cc2d86` at revision `2480ae2`, started 2026-12-01 02:08Z, in the owner's own terminal.
- **What it used:** the installed v4.2 was recognised (`install already-installed (this package)`), so there was no reinstall.
- **What happened:** D-11 ran through all eight stages. The result is **FAIL** (pass 88, fail 2, blocked 1, inconclusive 4, measured 9, accepted-residual 2, manual 4). Stage `failed`, so no reboot.
- **Archive:** `.local/evals/phase-06-u8c/exports/q-20261201t020842z-cc2d86-evidence.tar.gz`, sha256 `565d89b19cf05df9081494ed9f2510f1d2479080f5d3773ad49b0ee826fc5f80`. The D-11 evidence is sealed (`seal-d11 verified`).

## Host state after the run

**Restored and clean:**
- `PASS host-boundary-effective`, checked again read-only after the run.
- V11 and V11b each restored the policy via the daemon.
- `CLEAN`: d11a and d11b were destroyed, and no D-11 host agent is left.
- Only the four verified agents run as `_lockstep_capsule`.

**Unchanged across D-11 (V16):** InternetSharing, pf options, and the owner container's IP, DNS and HTTPS (V18). The installed package is unchanged.

The lifecycle's NEXT line ("a fix needs a new package") is its generic text. None of the causes below points to the package's rules.

## The negative results (the only ones; the other 88 criteria passed)

### 1. Stage 7: V11 FAIL, V12 INCONCLUSIVE, V12c FAIL — one cause

**What the results say:**
- **V11:** `FAIL V11 a flushed child is detected: FAIL host-boundary-effective: interface-skipped: pf skips lo0`.
- **V12:** the preflight said `FAIL host-boundary: fail interface-skipped` (`d11/work/v12`, line 17). The criterion expects `anchor-absent`.
- **V12c:** the Supervisor said `host-boundary held host-boundary-lost interface-skipped` (`d11/v12c/check.txt`). The criterion expects `held:host-boundary-lost anchor-absent`.

**What the evidence shows:**
- **lo0 was skipped during the loss window.** D-11 boots out the daemon and then flushes the child. The flushed child stays *listed*, which is the known E-U6A-1 D2 behaviour. The attestation checks for skipped interfaces (`host-boundary-effective:251`) before it checks for an anchor with no rules (`:258`). So with lo0 skipped, every observer reported `interface-skipped`, and `anchor-absent` was never reported. That also explains why `MEASURED V11 … detected  s` is empty.
- **The loss was detected and held in every respect the criteria care about:**
  - V12b PASS: the helper refused, and nothing ran.
  - The preflight and the Supervisor both refused or held, with `host-boundary-lost`.
  - V11 PASS for the daemon's reload with a state kill, and for the restore 14 s after the daemon returned.
  - V11e PASS: a connection opened during the loss carried nothing after the restore.
  - V12d PASS.
  - V11b PASS: a deliberate re-skip was detected and restored.
- **The daemon is not what re-skipped lo0.** `scripts/capsule/pf-enforce` re-skips lo0 only in `--remove`, or in an options restore that latches. Neither applies, and the restore succeeded.
- **The cause is not established.** This needs root evidence I don't have. The Mac has a known external source of `skip on lo0` (Update 6A: "source unknown; not pf.conf"). In Update 6C an un-skip stayed in force for 579 s with no daemon, so the re-skip is triggered by some event rather than periodic.
- **Root-only evidence that would settle it:** `/var/log/lockstep-pf-enforce.log` for 02:2x–02:3xZ. It should show the daemon's return recovering `child lo0`, plus any `NOTE the effective state changed elsewhere` lines.
- **Planner decision:** either require `anchor-absent` specifically, which means keeping lo0 un-skipped through V11's window, or accept any `host-boundary-lost` reason as detection for V11/V12/V12c. The criteria's text and the harness's expected strings are Planner-owned. They were not changed.

### 2. V3c BLOCKED: the unconfined control capsule was not created

**What the evidence shows:**
- `d11/work/v3c-provision`: `capsule-runtime 1 provision failed reason=vm-create-failed`.
- The journal of the control state shows a failure in the same second as the start, followed by the cleanup's destroy. That destroy removed Lima's create log.
- V3c is the control that shows the *uid* is what blocks. V3 itself passed with the child's block counters rising.

**Probable cause (inferred from the paths; not observed directly):**
- Since the Update 8C amendment (F-U8C-2), the control state lives at `.local/qualification-state/<ID>/d11-helper-control`.
- Its Lima instance socket path is then about 136 bytes, for example `…/q-20261201t020842z-cc2d86/d11-helper-control/capsules/lima/lockstep-d11c/ha.sock`. That is over macOS's 104-byte UNIX-socket limit.
- In D-11 run 1, `--control-state …/.local/d11-control` gave about 83 bytes, and V3c passed.
- The boundary capsules use the short `/Users/Shared/lockstep/cvm-boundary`, so they are unaffected.
- The likely fix is in the lifecycle (a shorter control-state path), not in the package. It was not made.

### 3. V6b and V19: INCONCLUSIVE (uncorroborated timeouts)

**What the results say:**
- **V6b:** `[fe80::1%eth0]:80` timed out, and no host-side evidence is possible for a guest-local IPv6 link-local target. `[fd00::1]` passed. In run 1, every V6b failed for lack of a control channel.
- **V19:** guest root routing to the *live host-agent* control ports, `127.0.0.1:47401` (B) and `:47400` (its own), timed out. The harness has no receive-side evidence for Lima's own ssh listener, so by its rule (review L10) a timeout is INCONCLUSIVE.

**The same path passed where it could be corroborated:**
- the delivery probe to a live listener in the range, `127.0.0.1:47431`: 6 packets left eth0, and the listener received nothing;
- both gateway paths: refused;
- route_localnet, and restoring the routes.

**Planner decision:** whether these probes need receive-side evidence (a harness change), or can be satisfied by the corroborated equivalents.

### Measured only, not a criterion

**V20:** the preflight's overall disposition was `1 failure`, from its `host-network-exposure` listener heuristic (`d11/work/preflight.out`, line 16). This was recorded as MEASURED, by design.

## Requested

1. **Owner (optional, read-only), to establish item 1's cause:** run `sudo tail -n 120 /var/log/lockstep-pf-enforce.log` and paste the output.
2. **Planner decisions on:**
   - item 1: the acceptable detection reason, or keeping lo0 un-skipped during V11;
   - item 2: authorise the lifecycle's shorter control-state path;
   - item 3: the evidence rule for live-listener timeouts.
3. **Then the rerun:** `scripts/capsule/d6-sec-qualify start` (no reinstall).

Phase 06 and D-11 are not accepted. There was no reboot, and Caesura was not started.
