# Architecture-conformance audit: execution infrastructure (phase-6 @ acd333e)

- Date: 2026-12-02. Read-only audit; no repository file changed.
- Scope: the execution path (control helper, Capsule Runtime, host boundary and attestation, provider proxy and
  bridge, preflight, qualification) plus a few app-wide checks.
- Baseline already on record and **not re-reported** here: `docs/reviews/stack-compliance-audit-2026-11-07.md` with
  `docs/gates/stack-compliance/completion-packet.md` (Orville O1–O9, Fleece J1–J6, W2/W6–W8/W10 fixed or excepted;
  W1, W3–W5 and W9 routing and client JS deferred; W11 `file-embed` TH), `docs/gates/type-discipline/progress.md`
  (Increments A–E; M2/M3 deferred to v3), and the departures in `docs/architecture/STACK_PATTERNS.md` §10.
- What the design approves. DECISION_REGISTER (Phase 3 bootstrap) approved "a **narrow** host helper … fixed
  versioned allowlist … a narrow exception, not a general privileged service". `docs/architecture/dev-capsules.md`
  §1 names `control-helper (bash)` and `capsule-runtime (bash)`. **Bash for these processes is therefore approved.**
  The drift reported below is about their *scope*: Supervisor-grade decisions, protocol definitions and state
  machines moved into them, and parallel implementations followed. No approval for Python in trusted components
  was found anywhere in `docs/governance`, `docs/prd`, `docs/plans`, `docs/adr` or `docs/architecture`.

Sizes (wc -l): `scripts/control-helper` 2111, `scripts/capsule-runtime` 1167, `scripts/capsule/helper-capsule.sh`
788, `scripts/capsule/boundary-lib.sh` 266, `scripts/capsule/host-boundary-effective` 319,
`scripts/capsule-preflight` 348, `scripts/capsule/d6-sec-qualify` 921, `scripts/lib/qualification-lib.sh` 675,
`scripts/lib/check-d11-host` 1159. Python: `scripts/runner/provider/egress-proxy` 1106,
`scripts/runner/provider/capsule-bridge` 296, `scripts/capsule/guest-exec` 255.

---

## A. Critical-path corrections

These touch the host-boundary and admission work that Phase 6 is blocked on (D-11 run 2 FAIL; R2 owner decision).
Each one either removes a second implementation of a gate decision or makes the coming redesign smaller.

### CP-1: The admission decision is implemented twice; production uses the bash copy

- **Where.** `scripts/capsule/boundary-lib.sh:41-64` (`bl_attestation_decision`) restates
  `src/Lockstep/Kernel/HostBoundary.hs:69-80` (`parseAttestation`). The header says so: "exactly
  Lockstep.Kernel.HostBoundary.parseAttestation … proven equal on the shared case table". `boundary-lib.sh:65-95`
  (`bl_boundary_attest`) re-creates `Lockstep.Effects.HostBoundary.attest`/`Effects.Process.runDirect` limits by hand:
  10 s through `scripts/lib/bounded`, 4096 bytes per stream, NUL/non-ASCII refusal "which Text decoding would read
  differently", and `env -i PATH=… LC_ALL=C`. `scripts/capsule/helper-capsule.sh:118-124`
  (`capsule_admission_decision`) is "THE admission decision". `src/Lockstep/Effects/HostBoundary.hs:7-16,121-135`:
  in the deployed (container) Supervisor, `attestThroughRunner` only relays the helper's `decision` field.
- **Current state.** The gate decision is made in bash. The Haskell Kernel function is used only for the direct
  (non-container) path and by tests. `scripts/lib/check-r5-admission` and `HostBoundaryTest` exist to prove the two
  copies agree on one fixture table (`test/fixtures/host-boundary/attestation-decisions.txt`).
- **Existing alternative.** The pure Kernel function plus `runDirect`, exposed as a `lockstep` CLI subcommand
  (`Foundation/Cli.hs`, as `db status` and `operator sign-in` already are). The helper would call that and relay
  its one line.
- **Consequence.** Every change to the decision (R5, 8B, 8C, 9C) has to be made twice and proven equal. Behaviours
  the Haskell side gets free (Text decoding, byte limits) are hand-emulated in shell. The case table proves the two
  copies agree, not that the production path is correct.
- **Disposition.** Fix now, with the R2/pf-at-boot redesign. Delete `bl_attestation_decision`, the
  hand-written `bl_boundary_attest` limits and `check-r5-admission`. Keep one table-driven Haskell test.
- **Scope.** M.

### CP-2: The effective-policy attestation (security evaluation) is regex/awk over `pfctl` text

- **Where.** `scripts/capsule/host-boundary-effective:148-281`:
  - section extraction with awk (`:148-150`);
  - "quick pass" detection by grep (`:184`);
  - nested-anchor and translation-rule analysis (`:191-247`, awk `tloop_hit` `:223-231`);
  - skipped interfaces (`:249-253`);
  - exact pass-rule strings (`:268-271`);
  - required table ranges (`:273-281`);
  - then binding checks through `boundary-lib.sh` (`:289-315`).
- **Current state.** The product's security decision runs in bash as a parser and evaluator of pf's printed
  ruleset. Six fixture suites, one per update, guard it (`scripts/lib/check-host-boundary-effective{,-review,-u4,
  -u6a,-u7,-u8b}`, 856 lines, all in `scripts/lib/check-step:53-81`).
- **Existing alternative.** Keep the root helper (`pf-attest-helper`) as OS tooling that *collects* the snapshot.
  Do the evaluation in a pure Haskell module: parse into a typed `PfSnapshot`, then a total function to `Attestation`
  beside `Kernel.HostBoundary`, unit- and property-tested with the same fixtures.
- **Consequence.** Each Phase 6 update (3, 4, 6A, 7, 8B, 8C, 9C) added another rule-shaped regex and another
  fixture suite. Text-matching security rules fail open on formats nobody anticipated. The R2/pf-disabled-at-boot
  redesign will add more.
- **Disposition.** Fix now as an owner decision: the redesign that follows D-11 run 2 lands in Haskell. Do not add
  further evaluation rules to the bash script in the meantime.
- **Scope.** L (the port). The decision itself is S.

### CP-3: The API-key billing proxy and its budget ledger are kept, although auth is subscription-only

- **Where.**
  - `scripts/runner/provider/egress-proxy:9-24,31-66`: Messages-API admission, pricing, budget, and a durable
    `Ledger` class at `:222`, `cost` at `:292`, `reservation` at `:305`, and `serve`.
  - `scripts/control-helper:1706-1875`: `execute_live_run`, the API-key path behind `live_native=0`.
  - `scripts/control-helper:1330`: the `"API key (charged at the configured prices)"` mode.
  - `scripts/control-helper:1364-1404`: `choose_mode`, the offline API-key test.
- **Current state.** A second, dormant provider path, with its own append-only money/token ledger outside
  PostgreSQL. Production uses `passthrough` (native subscription) only.
- **Existing alternative.** Native mode alone (S1-SD1 / C-P4.L.N). The owner's rule: "live runs use the
  subscription token, never an API key".
- **Consequence.** About 900 lines of trusted Python and bash plus their live checks stay in the qualification
  matrix, along with a forbidden credential mode and a second ledger.
- **Disposition.** Remove. Keep `describe` and `passthrough` until CP-related ports reach them.
- **Scope.** M.

### CP-4: `Kernel.Capsule` claims the Supervisor speaks the runtime's vocabulary; it does not

- **Where.** `src/Lockstep/Kernel/Capsule.hs:1-57`: "The Supervisor speaks to it only in these words".
  `roleOperations` `:132`, `profileResources` `:177`, `parseHostOutcome` `:269`, `retryClass` `:285` and
  `parseRuntimeReply` `:400` have **no caller in `src/` or `app/`**. Only `parseCapsuleName`/`capsuleNameText` are
  used (`Effects/Provider/Claude.hs:52`, `app/lockstep/Main.hs:141`). `test/capsule/Main.hs:57,93-115` greps
  `scripts/capsule-runtime`'s text to check the enums. Meanwhile the helper parses runtime replies with its own
  regexes (`helper-capsule.sh:274,281,485`), reads the runtime's private record file directly
  (`helper-capsule.sh:277,467`: `sed … exec-limit … records/$cap_name`), and uses sed for status fields (`:350-353`).
- **Current state.** A typed shadow model that production never runs, checked by a test against a script's
  source text.
- **Alternative.** Either the Supervisor (or a Haskell helper, see D-1) drives the runtime through these types, or
  the unused part is removed and §12 of `dev-capsules.md` is corrected.
- **Consequence.** The tests prove a parallel model rather than the production path. Reviewers are told a typed
  boundary exists where it does not.
- **Disposition.** Fix now (cheap). Delete the unused exports and the grep test, or record them as the target of
  D-1.
- **Scope.** S.

---

## B. Deferred debt

### D-1: Supervisor-level logic accreted in the "narrow" bash helper

- **Where.** `scripts/capsule/helper-capsule.sh:422-545` (`execute_capsule_run`):
  - verification orchestration: restore the `verify` snapshot, start, exact push (`:459-470`);
  - the restart policy under a lost boundary (`:509-513`);
  - the protected-file (frozen-test) restore and accounting (`:385-408`);
  - outcome classification (`:485-527`);
  - crash recovery of orphaned runs and stale invocations (`:291-328`).

  `scripts/control-helper:539-792`: the install/upgrade state machine in a key/value record (`record_get`/
  `record_set` `:589-612`, `upgrade_state` `:606`). `:1281-1360`: provider-mode policy.
- **Alternative.** A Haskell helper subcommand of the same binary, built on the existing
  `Foundation.ControlProtocol`/`RunnerProtocol`/`InstallProtocol`/`LifecycleProtocol` and `Effects.Process`, keeping
  only thin OS invocations (`limactl`, `docker`, `sudo -n`) as argv.
- **Consequence.** Engine semantics (what verification means, when a capsule may restart, which files are
  protected) live outside the Kernel/Application layers and outside their tests.
- **Disposition.** Defer. Migrate when the helper is next restructured, and stop adding decisions to it now.
- **Scope.** L.

### D-2: Every wire format has a bash parser and a Haskell parser, with no shared definition

- **Where.**
  - Control results: `control-helper:222-251` writes them, `Foundation/ControlProtocol.hs` reads them.
  - Request parsing: `control-helper:986-1107` against `ControlProtocol`.
  - Capsule status: `helper-capsule.sh:348-377` against `Application/CapsuleStatus.hs:68-108`.
  - Capsule line: `helper-capsule.sh:330` against `Effects/Provider/Claude.hs:305-315`.
  - Others: `lockstep-capsule-boundary 1`, `lockstep-provider 1`, the version 1 and 2 capsule configurations
    (`boundary-lib.sh:99-135` and `helper-capsule.sh:236-253`, two readers of the same file).
- **Consequence.** About ten ad hoc line formats, each specified twice. Drift shows up as a gate failure, not a
  compile error.
- **Disposition.** Defer; it disappears with D-1. Meanwhile document each format once.
- **Scope.** M.

### D-3: HMAC-SHA256 hand-written in bash, with a non-constant-time compare

- **Where.** `scripts/control-helper:175-207`: ipad/opad built with `printf '\\x%02x'`, hashed twice with `shasum`.
  `:1038`: `[ "$(… | hmac)" != "$mac" ]`.
- **Alternative.** `crypton` HMAC plus `BA.constEq`, as `Foundation/ControlProtocol.hs:185-191,289` already does.
  In shell, `openssl dgst -sha256 -mac HMAC`.
- **Consequence.** A crypto primitive reimplemented, and the comparison is not constant-time. The risk is low on a
  local 0700 channel, but it is still a reimplementation.
- **Disposition.** Defer to D-1. If D-1 slips, switch to `openssl`.
- **Scope.** S.

### D-4: JSON handled with sed, printf and regex in bash, and once through a throwaway Python container

- **Where.**
  - `control-helper:555-562` reads the database JSON config with `sed 's/.*"KEY":"…"/'`, although
    `Foundation/Config.hs` holds the Fleece schema.
  - `capsule-runtime:1031` writes JSON with `printf`.
  - `capsule-runtime:1040`: a regex over the first 120 bytes demands Python's exact `json.dumps` spacing.
  - `control-helper:1686-1701` (`native_tokens`) starts a `docker run … python3 -c 'import json'` just to sum the
    CLI's `usage`.
- **Alternative.** `json-fleece` in the service, which already receives the run's stdout. The rest goes with D-1.
- **Disposition.** Defer. `native_tokens` can move to the service now.
- **Scope.** S–M.

### D-5: Python in trusted components, an unapproved language

- **Where.** `scripts/runner/provider/egress-proxy` (in the credential-bearing provider container),
  `scripts/runner/provider/capsule-bridge` (the MCP server, the CLI's only tool source),
  `scripts/capsule/guest-exec` (inside the guest VM).
- **Consequence.** A third language and runtime on the trust boundary, outside hlint, Henforcer and the type
  checker. v2 was the move away from Python (DG-01b).
- **Disposition.**
  - `guest-exec`: keep, but record an exception. The guest is untrusted and has python3 by design
    (`dev-capsules.md` §4).
  - `egress-proxy`: shrink to passthrough after CP-3, then decide to port or record an exception.
  - `capsule-bridge`: record an exception or port it (a static Haskell MCP stdio server).
- **Scope.** M (the decision and records). L for the ports.

### D-6: Five separate process-deadline and watchdog implementations

- **Where.** `src/Lockstep/Effects/Process.hs` (`runDirect`), `scripts/lib/bounded`, `control-helper:473`
  (`run_bounded`), `capsule-runtime:1062-1085` (a polling loop with `sleep 0.1`), and `guest-exec`.
- **Disposition.** Defer. They collapse under D-1. The guest one stays.
- **Scope.** M.

### D-7: Execution state kept in shell-managed files beside PostgreSQL

- **Where.**
  - Helper: `helper/journal`, `helper/seen` (an unbounded replay list), `helper/upgrade.current`,
    `runner-journal`.
  - Runtime: `capsules/journal`, `invocations/*/ledger`, `records/*`, the ssh-port lock (`capsule-runtime:238,
    444-456,1061`).
  - Proxy: `provider/ledger` (CP-3).
  - Capsule status: the `runner/capsule-status` file.
  - The capsule↔project binding exists only in the owner's `capsule/config` (`lockstep-project UUID`,
    `boundary-lib.sh:12`). The service matches it by string (`Application/CapsuleStatus.hs:122-127`).
- **Assessment.** Journals local to the trust boundary are **appropriate**: the helper must survive without the
  database. Capsule assignment and status, though, are Supervisor-owned facts held outside Orville.
- **Disposition.** Keep the journals. Defer moving the capsule registry and binding into the database (a
  Persistence table plus an Application module).
- **Scope.** M.

### D-8: The project's own digest facility is bypassed

- **Where.** `Foundation/Digest.hs` ("one digest type and one hex encoding for the application"), but
  `convertToBase Base16 (hashWith SHA256 …)` is written inline at `Application/Engine.hs:256`,
  `EngineCandidate.hs:101`, `Backlog.hs:129`, `CommandCenter.hs:163`, `Effects/HelperRunner.hs:322`,
  `Foundation/FolderProtocol.hs:104`, `ControlProtocol.hs:196` and `Persistence/Fields.hs:112`, among others.
- **Disposition.** Defer. A mechanical replacement with `sha256Hex . sha256`.
- **Scope.** S.

### D-9: Superseded scripts and per-update test suites are still in the build

- **Where.**
  - `scripts/capsule/host-boundary`: the unprivileged attestation, which this Mac refuses (`capsule-preflight:259`).
    It still runs in `check-step:53-54` with `check-host-boundary{,-review}`.
  - Install variants side by side: `d6-sec-install-part1`/`part2` (v4) and `d6-sec-update8b-install` (v4.2).
  - The per-update `check-host-boundary-effective-*` suites.
- **Disposition.** Defer. Retire them once the owner confirms nothing uses `host-boundary` to print the rules
  digest (not verified here).
- **Scope.** S.

### D-10: Qualification lifecycle written as a bash state machine

- **Where.**
  - `scripts/capsule/d6-sec-qualify:107-123` (`rec_get`/`rec_set`). The stage string takes the values started,
    installed, pending-owner, awaiting-reboot, post-reboot, final, recovery-required, uncertain, failed, blocked,
    refused, abandoned and interrupted (`:194-894`).
  - `scripts/lib/qualification-lib.sh` (`q_resume_refusal` `:100`, `q_failure_next` `:661`).
  - `scripts/lib/d11-evidence-lib.sh`.
- **Assessment.** This is an operator **harness**, not product logic, so bash is defensible. It has grown into a
  second resumable workflow engine with stringly-typed states (more than 2,000 lines with its check suite), and
  each Phase 6 update extends it.
- **Disposition.** Keep (appropriate as a harness), but stop growing it. Stages become a fixed, documented
  enumeration.
- **Scope.** S (the freeze). M (a typed rewrite, not recommended now).

### D-11: Readiness re-derived by the preflight in bash

- **Where.** `scripts/capsule-preflight:257-300` and `scripts/capsule/exposure-decision.sh:24-28`.
- **Current state.** The preflight decides host-network exposure and readiness. The Supervisor never runs it, so
  readiness is shown by a second decider. It does reuse `bl_boundary_attest`, which mitigates this.
- **Disposition.** Defer with D-1 and CP-1. Once CP-1 lands, it should call the single Haskell decision.
- **Scope.** S–M.

---

## C. Checked and found appropriate (keep)

- **K-1.** Root OS tooling (`pf-enforce`, `pf-attest-helper`, `install-runtime`, `install-boundary-dirs`, the
  `d6-sec-*` installers, launchd/dscl/sudoers work) in bash: appropriate for installing and collecting from the OS.
  Only the *evaluation* in CP-2 is misplaced.
- **K-2.** `scripts/service` (docker run/stop wrapper) and `scripts/lockstep` (28 lines): thin wrappers, appropriate.
- **K-3.** Migrations as checksummed SQL and the X2–X7 SQL tokens: accepted in ADR-0002 and the stack-compliance
  packet. No new raw SQL outside those modules was seen.
- **K-4.** Dependencies: every library dependency in `package.yaml` is imported in `src/` or `app/`. No unnecessary
  dependency found. `temporary` is test-only.
- **K-5.** Simple Haskell: no `error`, `undefined`, `fromJust`, lens, `unsafePerformIO` or partial `L.head`/`!!`
  in `src/` or `app/`. The only TH is `file-embed` in `Web/Static.hs:42-57` (already recorded as W11). The
  `QuasiQuotes` uses are `string-interpolate`, which is Launchpad's convention.
- **K-6.** `Application/Identity.hs` now uses `Data.UUID.V4.nextRandom`, and `Kernel/Identity.hs` builds on
  `Data.UUID.Types` (the STACK_PATTERNS §10 UUID departure is resolved).
- **K-7.** The web layer (hand routing, the control pane's own WAI app, `app.js`/`control.js`) is already recorded
  and deferred to v3 (W1, W3–W5, W9; type-discipline M2/M3). Not re-reported.

## D. Recommended order

1. CP-1 and CP-2 (as a decision) with the R2/pf-at-boot redesign: one admission decision, in Haskell.
2. CP-3: remove the API-key path. This shrinks the proxy, the helper and the live-check matrix.
3. CP-4: delete or wire `Kernel.Capsule`'s unused vocabulary.
4. Later, as one planned migration: D-1 (a Haskell helper), which absorbs D-2, D-3, D-4, D-6 and D-11. Then D-7
   (capsule registry in the database), D-5 (the Python exceptions or ports), and D-8, D-9 and D-10 as cleanup.
