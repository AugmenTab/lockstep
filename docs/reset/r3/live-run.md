# R3 live run: three Engineers on one subscription

The production application ran in a separate demo installation with the owner's
Claude Code Max subscription. No API key was used. The installation was driven
through its real pages in headless Chromium, and the owner signed in to Claude on
its Settings page. The projects were in `~/lockstep-demo/r3-ledger`, `r3-greeter`
(an adopted folder with uncommitted work of its own) and `r3-shapes`.

## Setup

- **Limits:** 3 Engineers at once, 2 verifier VMs, and a budget of 7 CPU, 12,288 MiB and
  128 GiB.
  - On this 10-CPU, 64 GiB Mac, 3 CPU, 16 GiB and 20 GiB are kept for the owner.
  - Each development VM is 1 CPU and 2,048 MiB (a per-Engineer setting).
- **Model:** sonnet for every role, with 300,000 tokens per run.
- **Account concurrency:** 2, raised to 3 from Settings during the run.
- **Ledger:** five Work Units in a fork/join graph.
  - Income total and Spending total depend on Money amounts.
  - Balance summary depends on both of them.
  - Handover notes sits at the top of Ready and needs a person's approval of Money amounts.
- **Greeter:** three units in the adopted folder.
- **Shapes:** two units.

## What happened

| What was asked | What the records show |
|---|---|
| Engineers overlapping in live execution | 23 model invocations began while an invocation of another project was running (from `invocation.inserted_at` and `finished_at`). At most 2 ran at once: with concurrency 3, three never coincided, because much of each run is verification, which calls no model. |
| Several Work Units after one Start | Each Engineer was started once. Ledger accepted 5 units, Greeter 3 and Shapes 2 (plus a correction). |
| Blocked top of Ready skipped | "Handover notes is skipped until Money amounts is finished" while Income total was worked. |
| Technical versus human prerequisites | Income total started while Money amounts was In review. Handover notes started only once Money amounts was accepted to Done from the review page. |
| Fork and join | Balance summary started once Income total and Spending total were both In review. |
| A question aside | Greeter's Farewell wording asked "Goodbye, NAME." or "See you soon, NAME!" while Greeter's other units went on. Answered, it continued in a fresh linked run on the moved head. |
| Correction and revalidation | Shapes' Triangle area was corrected from the review page. It went back to Ready and was redone on the current head, changing only the error message. |
| Bounded waiting | "Waiting for the provider: 2 invocations of the account may run at once." and "Waiting for a verifier slot: every one is in use." Both were shown and both cleared without a person. |
| Pause, stop, resume | Pause said "Pausing once what it is doing now ends…" and paused at a step boundary. Continue went on. Stop cancelled the run ("Nothing from this run was accepted") and put the unit back in Ready. Start ran it again. Pause all and Resume all hold and release every Engineer. |
| Restart recovery | The service was restarted with three runs in flight and both verifier slots held. A run in Verification was paused and continued by itself. A run whose invocation was interrupted mid-call had unknown usage, so it waited for a person to authorize a new allowance (R2's rule). The slots were freed only after their VMs were confirmed stopped. |
| Cross-project isolation | Each repository's `lockstep/development` holds only its own project's files and Supervisor commits. `main` (and Greeter's `work`) are unchanged. |
| Owner's checkout preserved | In the adopted Greeter folder, HEAD (`f364dca`), the `work` branch, the uncommitted `README.md` change, the untracked `scratch.txt` and the files' SHA-256 are identical before and after. The only new ref is `lockstep/development`. |
| Two verifier slots | Both were held at once by runs of different projects. |

## Measured under load

These figures come from 5-second samples of the launcher's `vms.usage` (QEMU resident memory
and CPU per VM), `docker stats` for the containers, and macOS `memory_pressure`. 213
samples had VMs running.

- **VMs at once:** up to 5 (3 development and 2 verifiers), reserving 7 virtual CPUs, which is
  the whole budget.
  - 4 or more VMs ran in 69 samples.
- **Memory:** VMs together used at most 5,463 MiB resident, and 4,239 MiB on average with 4 or
  more VMs.
  - One VM used at most 1,327 MiB of its 2,048 MiB.
- **CPU:** VMs together used at most 326% (100% is one CPU), and 60% on average with 4 or more
  VMs.
- **Disk:** VM disks together used at most 0.5 GiB.
- **Containers:** service, provider, egress and database together used at most 439 MiB and
  91% CPU.
- **Host:** memory free never fell below 93%.

## The 3-to-5 Engineer gap

Three Engineers ran at once. More could not fit beside two verifiers on this host,
because the 3-CPU reserve leaves a 7-CPU budget.

- Two 2-CPU verifiers use 4 of the 7 CPUs, which leaves room for three 1-CPU development VMs.
- With the default 2-CPU development VMs, two Engineers and the verifiers fit.

Four or five Engineers need a larger host, a smaller reserve, or one verifier.

## Usage

The live run used 1,115,390 tokens over 64 invocations, from sign-in to the last
acceptance, out of the authorized 3,000,000. One invocation interrupted by the
restart has unknown usage and is counted as unknown, not as zero.

Four early invocations were refused because the stored sign-in had expired. They
used no tokens.
