# Return: Phase 06 Update 9A — qualification execution closeout

| Item | Value |
|---|---|
| Basis | `b31b88d` |
| **Final revision** | code `011c184` (commits `8d48a10`, `ec128c8`, `011c184`); this record is the commit after it |
| Privileged package | **Unchanged**: package commit `8ad26e5`, runtime release `u8b-8ad26e5`.<br>• `git diff --quiet b31b88d 011c184` over every package file and the manifest finds no difference.<br>• The preparation at `011c184` reports `PASS manifest` and `package commit: 8ad26e5`.<br>• The installed v4.1 still attests (`PASS host-boundary-effective`). |
| Files changed | `scripts/lib/qualification-lib.sh`, `scripts/lib/check-d11-host`, `scripts/capsule/d6-sec-qualify`, `scripts/capsule/host-state-baseline`, `scripts/lib/check-qualify-noninteractive` |

## 1. Corrections (§1)

**Executable identity.** A launchd agent (`distnoted`, `lsd`, `cfprefsd`) is exempt only when two things both hold:
- its exact argv matches;
- the running process passes macOS's own dynamic code-signing validation, `codesign --verify -R='anchor apple and identifier "com.apple.<agent>"' <pid>`. This needs no privilege.

**Fail closed.** Each of the following refuses the attended `start` or defers the fault:
- an unresolvable boundary user;
- an incomplete process table (`ps` fails, or launchd pid 1 is missing);
- an unreadable or unjudged line;
- a `codesign` that cannot verify.

The baseline facet is UNAVAILABLE in these cases, never empty.

**Revalidation.** The harness judges every process of `_lockstep_capsule` at these points:
- before V11's flush;
- again after the authentication;
- before V11b's re-skip;
- again after its authentication.

Only these are exempt:
- the verified agents;
- D-11's own capsules, in Lima's two exact shapes;
- verified Apple Virtualization VM services, at most one per running D-11 instance.

Anything else defers the fault. The table at each gate is kept as `work/fault-gate-*-boundary-processes`.

**Restrictions preserved.** These still refuse or defer: a foreign host agent, a look-alike, an unverified VM service, an extra VM service, active Lockstep work.

**Defer, never weaken.** In the attended `start`, a run whose only shortfall is the deferred fault is BLOCKED: exit 4, "do NOT reboot", never eligible. A declined sudo stays FAILED. `q_d11_disposition`, `q_final` and the inventory are unchanged.

**§2 (administrator authorization).** Nothing was added: no sudoers rule, privileged service, credential retention or timestamp maintenance. The noninteractive mode is preserved.

## 2. Regression evidence (`.local/evals/phase-06-update9a/`)

**Preparation at `011c184`** (`prepare-3/`): **13 of 13 PASS**. Among them:

| Check | Result |
|---|---|
| `check-qualify-noninteractive` | **180 checks, 0 failures**, on bash 3.2.57 |
| `check-qualification-lib` | PASS |
| `check-d11-lib` | PASS |
| `check-d6-sec-update8b-install` | PASS |

`check-forbidden-facilities` finds none.

**New tests:**
- **L4a:** identity verified, unverified, the wrong identifier, and `codesign` down.
- **L4b:** `ps` failing or partial.
- **L4c:** the real `host_quiet_refusal`, extracted and run against stand-ins.
- **L4d and L4e:** the fault exposure, including a foreign capsule, an extra, unverified or spoofed VM allowance, an embedded shape, and another state directory.
- **L4f:** the real `codesign` on Darwin, positive and negative.
- **L4g:** the gate under `pipefail`.
- **L4h:** the split's fail-closed paths.
- **L10:** a declined sudo is never a deferral.
- **S2a:** the placement of each gate.

**Live, read-only** (`live-identity.txt`):
- The process table is complete.
- The three uid-401 agents verify as Apple's `com.apple.distnoted`, `com.apple.lsd` and `com.apple.cfprefsd`.
- There is no workload, and nothing is exposed.
- A wrong identifier is rejected (exit 3).
- A running VZ VM service verifies as `com.apple.Virtualization.VirtualMachine`.

## 3. Independent review

`docs/gates/P6-U9/review-update9a.md` has the details.
- **Review:** 1 HIGH and 1 MEDIUM, both fixed; 6 LOW, 5 fixed.
- **Re-review:** no HIGH or MEDIUM; 3 LOW, all fixed.
- **Residuals:**
  - `codesign` has no time bound (a hang stalls the run but passes nothing);
  - V11b relies on stage 7's restoration proof (noninteractive mode only).

## 4. Owner command

```sh
scripts/capsule/d6-sec-qualify start
```

Run it at the desk: it asks for sudo, then the two observations. It never reboots.

- **If its `NEXT:` line says to reboot:** reboot, then run `scripts/capsule/d6-sec-qualify resume <ID>`.
- **If it ends BLOCKED (exit 4) because D-11 deferred its fault:** `NEXT:` names the process. Stop it, then start again. Do not reboot.

Phase 06 and D-11 are not accepted. Caesura has not been started.
