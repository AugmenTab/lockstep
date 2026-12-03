# Update 8C — the deployed Supervisor's host-boundary attestation (F-U8B-1, review R1)

## 1. The problem (R1, HIGH)

The deployed Supervisor runs inside the `lockstep-service` container (Linux). It never attested:
- nothing set `LOCKSTEP_UNATTENDED_HELPER_STATE` for it;
- the container cannot read the Mac's root-owned policy snapshot.

The host helper's per-run gate still refused every unattended boundary run without a passing attestation, so
execution failed closed. But the Supervisor saw `capsule-boundary-refused` instead of `host-boundary-lost`. It did not
hold its own work, and it did not record the right security disposition.

## 2. The design (the reviewer's, as built)

```
service container (owner uid)                          host helper (owner uid, macOS)
EngineWorker.boundaryFromEnvironment                   control-helper handle_runner
  └ attestThroughRunner RUNNER CONFIG-DIGEST  ──req──▶   attest-boundary: MAC, freshness, replay, argv none
      (Effects.HostBoundary)                            └ execute_attest
                                                           └ capsule_admission_decision   (helper-capsule.sh)
                                                               ├ capsule_boundary_check    (the path: config,
                                                               │                            record, user, release,
                                                               │                            state, host agents, exchange)
                                                               └ bl_boundary_attest        (host-boundary-effective
                                                                                            --unattended, as before)
  ◀──signed answer── outcome ok; challenge, decision, config-sha256, rules-sha256, runtime-release, boundary-uid
  helperAttestation → Attestation → boundaryDecision (unchanged) → heldPass (unchanged)
```

**The request.** It is the runner channel's existing seven-line signed form (`lockstep-runner-request 1`):
- `op attest-boundary`;
- `expect attest-<32 hex>`: a fresh random challenge;
- `argv none`.

It names no run directory and carries no argument vector. The helper refuses one that does (`malformed`), and one that
names a run (`expect run-…`, `bad-expect`).

**Authentication and replay.**
- Both directions use the runner key: the helper makes it, and only the helper and the service hold it (0600, in the
  helper's private state). The key is the authentication. The boundary user cannot read it (B15).
- A request older than 120 s, or more than 10 s in the future, is refused as `stale`.
- An id already seen is never answered again. The replay record is `attest-seen`: it keeps only the last 300 s, because
  attestations come every engine pass. The run ids stay in `runner-seen`.
- The answer must carry this request's id (as every runner result does) and this request's challenge.
- It must have been made between the moment it was asked and the moment it was read, with 30 s either side (two clocks: the Mac's and the Docker VM's; review A2).
- The client reads at most 16 KiB of a result (`resultLimitBytes`). It removes each attestation answer it has read.

**Binding to the installation and the helper.**
- `scripts/service` passes `LOCKSTEP_HOST_BOUNDARY_CONFIG=sha256:<digest>`, the digest of the owner's capsule
  configuration (`DIR/capsule/config`), read at service start.
- A `pass` from a helper serving any other configuration is `helper-identity-mismatch`.
- That configuration names the boundary user, the runtime release and the policy's rules digest. The helper itself
  refuses to admit if the configuration changed after it started.
- The helper's identity is the runner key. The key is symmetric and the service holds it too, so a signed answer proves
  that a key holder wrote it, not specifically the helper (review A12/P12). That is enough for the Supervisor, and the
  helper re-gates every run. A replacement helper with the same state reuses it (`channel.key`), and the
  test U8C-C4 shows it is then admitted again. A helper started with a new key cannot answer for the old one.

**No new authority.**
- The handler runs the admission decision and writes one signed result. It starts no container and no runtime, does
  not touch the exchange, and writes nothing a run reads.
- U8C-A2: an attestation that names a prepared run's directory, with an argument vector there, leaves no run journal
  entry, no exchange and no file in the tree.
- No Docker socket, path, shell or privileged runtime of the Mac's reaches the container. The container already had
  the runner directory; nothing else is mounted.

**The decision, afresh every time.** The Supervisor asks at every check point:
- the start of each engine pass;
- before each step of a fix;
- before clarifications and drafts.

Nothing is cached, and the helper also decides afresh each time. The per-run gate (`capsule_run_admission`) now calls
the same `capsule_admission_decision`. Its messages are unchanged.

**The dispositions the Supervisor takes** (`host-boundary-lost <code>` through the unchanged `boundaryDecision`):
- it returns them in the pass's report;
- the deployed worker logs each one when it changes (`engine pass: host boundary: held, CODE`), and logs its end
  (review P3).

They are not written to the database.

| The helper's answer | Supervisor |
|---|---|
| `decision pass`, this configuration | Proceed |
| `decision pass`, another configuration | `host-boundary-lost helper-identity-mismatch` |
| `decision fail CODE` (the attestation's code, e.g. `anchor-absent`, `interface-skipped`, `snapshot-stale`) | `host-boundary-lost CODE` |
| the path does not hold (`capsule_boundary_check`) | `host-boundary-lost capsule-boundary-refused` |
| capsule mode off / version 1 | `host-boundary-lost capsule-boundary-unconfigured` |
| capsule mode asked for but unavailable | `host-boundary-lost capsule-mode-unavailable` |
| refused (stale, bad MAC, malformed), no answer, forged, oversized, wrong id, challenge, operation or time, unknown decision | `host-boundary-lost unverified` |

**Configuration** (`scripts/service`, `boundary_args`):
- A version 2 configuration (or any configuration that is not version 1) in the helper's state, when the helper's
  runner channel is mounted, sets:
  - `LOCKSTEP_UNATTENDED_HELPER_STATE=<runner dir>`;
  - `LOCKSTEP_HOST_BOUNDARY_TRANSPORT=runner`;
  - `LOCKSTEP_HOST_BOUNDARY_CONFIG`.
- The decision comes from the owner's file, not from the helper's announcement. A helper whose capsule mode is
  unavailable therefore leaves the Supervisor holding, never attended.
- A configuration that is a link is required with the digest `unreadable`, which no helper matches.
- `LOCKSTEP_HOST_BOUNDARY_ATTEST` (the script path) is not used in the container.

**Unchanged:** `parseAttestation`, `boundaryDecision`, `heldPass`, `attest`, the script path used on the host (the
preflight and `check-d11-host`), and every R5 decision-table and real-process test.

**Operator check:** `lockstep boundary check`, which `scripts/service cli boundary check` runs in the service's own
container configuration, runs `boundaryFromEnvironment` once. It prints:
- `host-boundary proceed` (exit 0);
- `host-boundary held CODE` (exit 1);
- `host-boundary not-required` (exit 3) without an unattended configuration, so that attended use is never taken for an
  admission.

## 3. Evidence (model-free)

| Test | What it shows |
|---|---|
| `test/unit/Lockstep/Effects/HelperAttestationTest.hs` (6) | the request bytes, MAC computed independently with `openssl`; every answer class in §2's table |
| `test/integration/Lockstep/SupervisorAttestationTest.hs` (5) | **the real helper** answers, signed, verified by the real client: `capsule-boundary-unconfigured`, `capsule-mode-unavailable`; an adversarial stand-in holding the key: forged (another key), altered, oversized, stale, future, wrong challenge, wrong id, wrong operation, refused-but-says-pass, other configuration, malformed, empty; no helper (bounded, 15 s); **through the real engine and PostgreSQL**: admitted and work runs; a policy lost after admission holds with `anchor-absent` and records nothing; a stopped helper holds `unverified`; a replacement helper's pass runs the work to acceptance |
| `scripts/lib/check-capsule-boundary` U8C-A1–A4, C1–C4 (29) | **the real helper in version 2** (real uid separation, setuid sudo stand-in, installed release, real attestation over a root-owned snapshot): signed pass bound to the configuration, policy and release; no command authority; forged, stale, replayed refused; decision afresh after loss, path change, restore; then **the real Supervisor binary** (`lockstep boundary check`) as the service runs it: proceed; `anchor-absent`; proceed again; `helper-identity-mismatch`; no digest; unknown transport; not-required; no key; helper stopped (within the bound); a replacement helper |
| `scripts/lib/check-service-boundary` (11) | `scripts/service`'s container arguments for none, version 1, version 2, malformed, link, and no runner |

The fixture now runs in the build step (`scripts/lib/check-step build`), because it needs the Supervisor binary just
built.

## 4. On the real Mac (BLOCKED until v4.2 is installed)

D-11 now includes, through the deployed configuration:
- **V21**, the positive product admission (`scripts/capsule/u8c-admission`, suite `lockstep-u8c-admission`);
- **V12c**, the Supervisor holds during the authorized loss;
- **V12d**, it is admitted again after the verified restore.

They run only in the qualification lifecycle, after installation (`operator-procedure.md`).
