# R5 review 1: what changed, and the evidence

The response to PR #5's first review (2026-12-14). No live model call was made for any of it, no
money was spent, and nothing was done for Caesura. Every behaviour below is covered by a test
that runs offline against the scripted provider fixture, real PostgreSQL and real Git.

## The supported provider boundary (owner decision, 2026-12-14)

The owner accepted this as R5's supported boundary when asked during the review:

- **Claude Code**: subscription, or **Anthropic Console metered** (opt-in). A metered account
  needs a daily spending limit. Each invocation is bounded with `--max-budget-usd` and reserved
  before dispatch. An unknown cost stops the account until a person authorizes it again.
- **Codex**: **subscription only.** Codex's metered sign-in is an API key, which Lockstep never
  takes. Codex reports tokens but no cost and cannot bound one invocation's spending, so metered
  Codex stays refused and shown as unavailable.
- The advisor and other unsupported native options stay unavailable. They are not imitated.

## What each finding changed

| Finding | Change | Test |
|---|---|---|
| B1 credential binding | A new account's sign-in volume is bound to the installation's and the account's durable identity, and a mismatched existing volume is refused. The main account's legacy volume and ledger are kept. The sign-in method actually in use is confirmed against the record before every dispatch, including after a restart; an unknown or wrong method fails closed. An account never signed in is not connected. Sign-in and sign-out take the account's admission lock and are refused while it has an invocation open. The sign-in gate clears only on a confirmed sign-in with the right method. | `signInAuthority`, `methodChecked`, `boundVolumes` |
| B2 Bard admission | The Bard takes the folders lock as a reply does, keeps to what it reserved, and its admitted call is never settled by the idle loop. | `bardShared` |
| B2 usage reports | Codex usage is final only when every turn reported it validly. Otherwise it is partial (a lower bound) or unknown, the answer is unused, and the account waits. A malformed Claude Code report is no report. A refusal before the CLI started cost a known 0; one after it started without a cost is unknown. The account panel shows known, reserved and unknown spend. | `codexUsageHonest`, unit B2 tests |
| B3 configuration | An explicit model or effort the provider lacks is refused at save and at claim, and only an inherited one is substituted (and said). An explicit fallback Off overrides an inherited fallback. A fallback that is metered, another provider's, the account itself or gone is a problem at save and at claim. Replies, plans and briefings follow the same fallback policy as runs. | `fallbackEverywhere`, RoutingTest B3 (3) |
| B4 review | A mark or comment names the result and the change it was made on, and one made from a stale page is refused. The file page places only comments made on the result it shows; older ones are listed as history. A mark is carried to another result only for an identical change (blobs, modes, status and old path). The walkthrough tells a revalidation (no Reviewer called) from a new review, and links the run it revalidates. | `reviewBoundAndDelivered`, unit `marksBeyondBlobs` |
| B4 delivery | A download re-checks, under the project's lock, that its result is still the Work Unit's current accepted one, and that the bytes are the prepared ones, before it is offered. Every offer is counted; a download may be retried. Whether it arrived is the person's word ("I received it in full"), never assumed. | `reviewBoundAndDelivered` (including a correction committed while a download waits for the lock) |
| B4 source archive | The source archive is the commit's tree, read blob by blob and checked against each object id, and written with the `tar` and `zlib` libraries. `export-ignore`, `export-subst` and end-of-line attributes change nothing. Modes and links are kept, and a submodule is refused. | `exactArchive` (real Git, extracted by the system's tar) |
| B5 Bard | See below. | `bardBoundaries` |

### B5: the Bard's capture

- **Fits, never cut.** Each project's new events are given whole, in order, as many as fit in the
  60,000 characters. The briefing covers the project only up to the last event given. What was
  left out (later events, the end of a long document, whole projects past the room there is) is
  said, to the Bard and on the briefing page and its text file. A check-in never moves past it.
- **One snapshot.** A briefing is captured in one REPEATABLE READ transaction, so the event
  boundary and the state it shows are from the same moment. An event committed after the
  boundary was read is not covered and stays outstanding.
- **Atomic events.** Recording an event, and a notice with its event, is a transaction of its
  own when the caller has none, as at the Engine's wait.
- **Sources.** For each project, the capture gives its approved requirements and plan, its
  agreed decisions, its state, and the checks Lockstep ran for the results the events name. Each
  section and each event carries its Lockstep page (run, Work Unit, documents or project). The
  page links each event too.
- **All projects.** "Catch me up on everything" (`/bard`, linked from Home and from each project's
  Bard) captures one briefing across the person's projects. It keeps a cover for each project,
  and its check-in moves each project's checkpoint to its own cover and no other. Check-ins of
  one person are taken one at a time, so two first check-ins at once leave one checkpoint. A
  briefing of all projects is given the installation's configuration and Skills, since no one
  project's Engineer speaks for all.
- Failed and cancelled briefings are never a check-in (unchanged, now tested). The Bard stays
  tool-less, and check-ins stay per person.

## The R4 B3 tests' folder-answer interleaving

The intermittent failure was R4 B3 "reads only the authorized repository"
(`conversationReadGuard`). It swaps the project's `.git` for a copy and later restores it. The
harness's simulated launcher answers folder requests every 0.3 s. When an answer landed while the
copy was in place, it found a different repository and failed the project's setup for good, so
the restored repository could not be read again. Two harness changes, with no change to the
product or to any assertion:

- The read-guard test holds the launcher's answers while the copy is in place. It tests the read
  guard alone; an answer that finds a replaced directory is `confirmationAfterTheAnswer`'s case.
  The other project's run is still released during the swap, but its acceptance is awaited after
  the restore, because writing its result needs the folders answered.
- Holding the answers now waits for an answer already under way. Before, holding only set a flag,
  so a watcher pass that had already read "not held" could still answer inside the window.
  Holding is now a lock the watcher keeps while it answers. This also closes the same window in
  `confirmationAfterTheAnswer` and the other tests that hold answers.

The R4 identity rule is unchanged: a different repository is still refused.

## Stress and licenses (this head, 2026-12-15)

- **Stress** (`stack test lockstep:lockstep-stress`): passed. A 384 MiB tree is written and
  compared within a 96 MiB heap, and the one changed file is found (4.0 s).
- **Licenses** (`scripts/licenses`): "no unapproved linked license". The two new libraries are
  `tar` 0.6.4.0 (BSD3) and `zlib` 0.7.1.1 (BSD3). `zlib` links the system's `zlib1g`
  (1:1.2.13.dfsg-1, zlib license). The only linked exception is still `iso3166-country-codes`
  (LGPL, accepted in ADR-0003). `c2hs` (GPL-2), `tomland` and `validation-selective` (MPL-2.0) are
  build-time only.
- **R4 B3 folder tests**: `conversationReadGuard` and `confirmationAfterTheAnswer` passed 5 of 5
  runs in a row each, after the harness change below.

## Runtime overhead and host reserve (measured, no model call)

Measured on the owner's Mac (10 CPUs, 64 GiB; Docker's VM 10 CPUs, 39 GiB) on the R5 demo
installation, idle, 2026-12-15 01:30Z (`docker stats`):

| Container | Memory | CPU |
|---|---|---|
| provider runtime, main (Claude Code) | 12.5 MiB | 0.27% |
| provider runtime, codex1 (Codex) | 12.4 MiB | 0.28% |
| egress boundary, main | 6.4 MiB | 0.01% |
| egress boundary, codex | 6.3 MiB | 0.01% |
| service | 29.9 MiB | 1.0% |
| PostgreSQL | 24.8 MiB | 0.25% |

Each provider account adds about 19 MiB at rest (its runtime and egress boundary). A CLI's memory
during an invocation was **not measured**: that needs a live call, and none was made. The scheduler
budgets development and verifier VMs only. The runtimes are not in that budget; they are covered
by the host reserve, which on this Mac is 3 CPUs, 16 GiB and 20 GiB of disk (a quarter of CPUs and
memory, at least 2 and 4 GiB).

## Not run

- **Novice usability test: not run.** No person other than the owner has used R5. The live demo
  was driven by the implementer and the owner.
- No repeat of the live demonstration, by the review's instruction.

## Limitations kept from the live demo

- One refused Bard request on `codex1` was recorded as unknown usage before its fix. It stays
  disclosed, and its renewal was set to the grant's remaining Codex tokens.
- The Tally revalidation cascade cost about 340k Claude tokens. Contract governance was kept.
- Not shown live: marks carried to a later result, a second same-provider account, a fallback,
  and metered use. They are covered by tests only.
