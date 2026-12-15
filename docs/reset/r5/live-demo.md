# R5 live demonstration (2026-12-14)

Run on the owner's machine under the live grant: subscriptions only, no metered use, at most 1.2M
tokens (Claude ≤ 800k, Codex ≤ 400k, set as the accounts' allowances), stop and report at 500k.
The owner did the Codex device sign-in. Two new projects, in their own authorized folders:

- **Tally** (`~/lockstep-demo/r5-tally`): every activity on the main Claude Code subscription.
- **Notes** (`~/lockstep-demo/r5-notes`): every activity routed to the Codex account `codex1` in
  the project's Settings. Codex does not offer the inherited `opus`, so its own default,
  `gpt-6.3-astra`, is used, with that reason shown on every activity.

## Usage

| Account | Calls | Tokens | Ceiling |
|---|---|---|---|
| main (Claude Code, subscription) | 20 | 668,733 | 800,000 |
| codex1 (Codex, subscription) | 11 | 219,797 | 400,000 |
| **Total** | **31** | **888,530** | 1,200,000 |

Tokens include cached input the model re-read (most of the total). No invocation had a spending
limit, none was metered, and nothing was charged. Claude Code reports a notional cost even on a
subscription; Lockstep recorded it and, as designed, neither shows nor enforces it.

The 500k report point was reached at 538,871 (18:44Z). The owner said to continue within the
ceilings, then, after the revalidation below, to finish everything.

| Account | By role (tokens) |
|---|---|
| main | conversation 20,529 · planner 385,206 (10 calls) · implementer 168,834 · reviewer 94,164 |
| codex1 | conversation 17,815 · planner 70,095 · implementer 44,671 · reviewer 81,982 · Bard 5,234 |

## What was shown

- **Two Engineers at once on two accounts.** Tally on Claude and Notes on Codex ran at the same
  time (Home: 2 of 2 Engineers working, 2 of 4 invocations; the Engineers page names each
  activity's account and model). Screenshots: `live-engineers-two-accounts.png`,
  `live-home-two-running.png`.
- **Conversation to plan to work, on both providers.** Talk, captured requirements, approved
  requirements, a proposed plan, Approve & start.
- **Codex's isolation, read from a running Implementer's argv.** Only Lockstep's tools
  (`mcp_servers.lockstep.default_tools_approval_mode="approve"`, `approval_policy="never"`), Codex's
  own sandbox read-only, its shell and every other native tool disabled, web search disabled,
  `--ignore-user-config --ignore-rules`, the chosen Skills appended to its instructions.
- **Review.** A comment anchored to `tally.py` line 66, both files marked reviewed, one correction
  (apply the comment; build `dist/tally.py`). The comment followed the Work Unit to its later
  results as feedback and was resolved once applied. The marks did not carry forward, correctly:
  the correction changed both files.
- **Grouped acceptance.** Each project's two results were accepted together in one decision.
  Screenshots: `live-review-group-notes.png`, `live-review-group-tally.png`.
- **Try and local delivery.** Both artifacts were downloaded through the page into
  `.local/r5-try/` and matched their SHA-256 (`notes.py` 52feb9a0…, `tally.py` 42d521f0…), then
  run: Notes adds, lists oldest first and searches case-insensitively; Tally counts, prints
  `--top 3` with ties in alphabetical order, refuses `--top 0` with a usage error (exit 2) and
  reports a missing file in one line. Notes' source archive was delivered, unpacked and its 6
  unit tests passed; the delivery is recorded as sent with the same digest.
- **Bard and check-in.** A catch-up of Notes, written by the Bard on Codex (5,234 tokens), read
  from Lockstep's own records, then checked in: Home's Catch me up no longer lists Notes.
  Screenshots: `live-bard-briefing.png`, `live-home-after-checkin.png`.

## A revalidation cascade (Tally)

The correction's Planner rewrote `test_tally.py`, a file the first, accepted Work Unit's Contract
protects. Lockstep re-planned that unit on the new head, as designed, and its new Contract proposed
dropping all four accepted checks. Lockstep held it for a person
(`live-tally-weakening-question.png`); the answer asked to keep every check, and the next revision
did, adding one stricter case. `--top` was then revalidated with no model call. The cascade cost
about 340k Claude tokens, most of the Claude total. See the Caesura readiness note for the
planning convention that avoids it.

## Bugs the demo found, fixed with regression tests

| Found | Fix | Test |
|---|---|---|
| Codex's coloured sign-in output: no sign-in link | escape sequences removed from what is read | ProviderPanelTest |
| The Codex sign-in panel refreshed under the person, so the code could not be copied | it stands still once the address shows; one progress line refreshes | ProviderPanelTest (3) |
| A signed-in Codex account said "not signed in" | the status child is given Codex's own home | InvokerTest |
| The setup wizard offered "(not available yet)" providers; Home had a stale Provider row | removed | — |
| The run Evidence named the installation's model for a Codex run | each activity's model as the run fixed it | RoutingTest |
| The invoker refused every tool-less request: the Bard could not run on either provider | an empty tool list runs with no tool server | InvokerTest |
| A refused request counted as unknown usage, holding its account's next briefing | a request refused before the CLI started used nothing, and that is known | ProviderPanelTest |

To clear the record the last bug had already left on `codex1`, its allowance was renewed in
Settings, at the same time set to 185,437 (the grant's remaining Codex tokens), so the ceiling
held.

## Not shown live

- Review marks carried forward to a later result: the correction changed both files, so none
  could. Covered by unit and integration tests.
- A fallback account and metered use: neither was in the grant. Covered by integration tests.
