# R2 live provider usage (Claude Code Max subscription via lockstep-provider-auth-main)

Budget: 3,000,000 tokens (all kinds), stop at 1,000,000 without meaningful progress.

| # | when (UTC) | what | model | input | cache write | cache read | output | total | running total |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 2026-12-08 15:50 | format probe: stream-json result carries structured_output + usage | claude-haiku-5-5 | 2 | 3,117 | 0 | 74 | 3,193 | 3,193 |
| 2 | 2026-12-08 15:52 | `claude auth status --json` (no model call) | — | 0 | 0 | 0 | 0 | 0 | 3,193 |
| 3 | 2026-12-09 03:52–04:05 | live run 1, unit "Count lines, words and characters" (Planner, Contract revision 2, Implementer, Reviewer); technically accepted 7fe95277 | opus | — | — | — | — | 178,822 | 182,015 |
| 4 | 2026-12-09 04:07–04:20 | live run 2, unit "Most frequent words" on unit 1's result (Planner; Implementer ×3, Reviewer ×3: the Reviewer asked for changes twice); technically accepted 05e9c5ca | opus | — | — | — | — | 372,991 | 555,006 |
| 5 | 2026-12-09 05:10–05:16 | live run 3, unit 2 corrected by the person from the review page (a valid --top N over 4300 digits was refused); result revision 924ab85e on basis 05e9c5ca; then accepted to Done | opus | — | — | — | — | 212,696 | 767,702 |
| 6 | 2026-12-09 ~05:40 | live run 4, a disposable adopted repository (`~/lockstep-demo/r2-20261209-adopted`) after the owner allowed writes: unit "Word count script"; technically accepted 14004227 on lockstep/development; the owner's HEAD, main, uncommitted change and untracked file byte-identical before and after | opus | — | — | — | — | 64,172 | 831,874 |
| 7 | 2026-12-09 | review response: the restricted provider path through the egress boundary, one call answering "OK" (`carry-forward.md` section 4) | claude-haiku-5-5 | 2 | 2,470 | 0 | 4 | 2,476 | 834,350 |
| 8 | 2026-12-10 07:17 | re-review confirmation through the production service (new disposable project `~/lockstep-demo/r2-20261210-rereview`), unit "Greeting script": Planner ×2, test first in the verifier (failed first), Implementer, independent check passed, Reviewer approved; technically accepted 04b446f0 on lockstep/development; then accepted to Done by the person from the review page | opus | — | — | — | — | 44,555 | 878,905 |

Total live usage: 878,905 of the 3,000,000 authorized tokens; every unit that was run reached
technically accepted (no 1M-without-progress stop). Planner, Implementer and Reviewer tokens per
invocation are on each run's evidence page.

Run 1 notes: the first attempt waited in Planning because OpenSSH in the service container refused
uid 501 ("No user exists for uid 501"); no tokens were used. Fixed in the launcher (passwd entry),
restarted: the run came back as Needs attention ("Lockstep stopped while this run was in Planning")
and was resumed from the page. The Reviewer rows of runs 1–3 show an attempt number one too high
(fixed in af75c2f; run 4 shows the right one). Only totals are recorded per run: the per-kind
columns are blank because the service records input/output/cache tokens per invocation, not here.

Findings: init event lists tools StructuredOutput + mcp__lockstep__read only (built-ins off);
apiKeySource "none" (subscription OAuth); status: loggedIn true, authMethod claude.ai,
subscriptionType max.
