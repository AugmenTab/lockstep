# Caesura (P6.12) — attended exploratory trial: recovered inputs, budgets and launch (Update 11 §6, O4)

Not Gate D. Attended only: the owner monitors and can stop it. Never launched unattended.

## 1. Recovered from the Phase 06 records

| Input (phase-06.md §17.1) | Record | Status |
|---|---|---|
| Caesura PRD | `P6-U4/caesura-launch.md` §18, `P6-U5/caesura-readiness.md` | **MISSING**: never supplied; §17.1 forbids inventing it |
| Approved architecture / constraints | same | **MISSING** |
| Target repository and Git basis | same | **MISSING** |
| First meaningful milestone | same | **MISSING** |
| Greenfield Profile | C-P6.6 | `lockstep-engineering` |
| Workload | `P6-U4` §20 | 3–6 genuinely dependent units, at least one chain of 3; `max-units` 6 |
| Budget | `P6-U5` (option 2) | enforced: 6 units, 2 Implementer attempts/unit, 2 corrections/attempt, per-request output tokens (provider config), 600 s read-only / 1200 s writing role runs, capsule command limit by profile; **operator-enforced**: 8 h wall clock; aggregate tokens advisory only (no API-key budget; subscription) |
| Stop conditions | `P6-U4` §21 | budget/wall clock reached; any `host-boundary-lost`; 2 consecutive role failures on one unit; provider login expired; any push/deploy request |
| External effects | `P6-U4` §21 | off: no push, PR, deploy or publication |
| Provider | O5, stabilization S1 | the owner's subscription session; no API key fallback |

The Caesura image `caesura:latest` exists in the owner's local Docker. It is not evidence of an approved PRD and was
not inspected.

## 2. Execution environment (qualified in this update)

- Backend: QEMU restricted-proxy (`scripts/capsule/qemu-backend.sh`). Capsule configuration version 3: the boundary
  is **required** by `scripts/service` and attested per run through the runner channel.
- D-11R attended class: PASS (`d11r/`). The unattended/reboot class is not qualified (O3), so this cannot be Gate D.
- Model-free accepted Work Unit through the production path: see `return-packet.md`.

## 3. Launch (once the inputs exist)

The capsule pair is provisioned ahead of time in the runtime state `.local/u11/rt` (project `caesura`), with its
verification snapshot. The owner's current helper configuration (`.local/control/capsule/config`, Brigid, version 1)
is replaced only at launch, and is restored after the trial.

1. Place the PRD and architecture (UTF-8 Markdown) at `.local/u11/caesura/prd.md` and `.local/u11/caesura/architecture.md`,
   and the repository folder registered with Lockstep as the project's folder.
2. `scripts/capsule/caesura-attended-launch` (prints each step; refuses unless the inputs, the D-11R result, the
   capsule pair and the subscription login are present).
3. In the browser: Plan → review the drafted graph, gates and envelope → **Approve once**. Monitor Progress and
   Decisions; stop with `scripts/service stop`.
