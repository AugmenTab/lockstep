# R5 review 2: what changed, and the evidence

The response to PR #5's second review (6343925756, on 7d1ecf3; 2026-12-14). It covers only the
remaining B1, B2 and B5 boundary fixes. B3 and B4 stay closed. No live model call was made, no money
was spent, nothing was done for Caesura, and nothing new was built beyond what these findings
need. Every behaviour below is covered by a test that runs offline. The tests use the scripted
provider fixture, or the real invoker with a stand-in CLI, against real PostgreSQL and real Git.

## B1: credential changes

| Finding | Change | Test |
|---|---|---|
| Auth change identity and lifecycle | Each sign-in or sign-out is an invocation with its own name. That name is recorded on the account (`auth_change`) in the same locked transaction that checks nothing runs on it, hands it to the provider and sets the sign-in gate. The gate holds through the whole login, code and logout: nothing is admitted on the account until it is lifted. | `authChangeIdentity` (through the Settings actions, real invoker, held stand-in CLI), `signInAuthority` |
| No new credential process while one is unconfirmed | A new sign-in or sign-out begins only once the last one has ended, confirmed by its settled receipt, or once it never existed. Settings cancels a running one first and waits for its confirmed end, and refuses otherwise. Nothing is cancelled or removed under a running one any more (`replaceInvocation` is gone). | `authChangeIdentity`: a sign-in ends the held sign-out (settled `cancelled`) before it begins |
| Stale or crossed status | Check again is refused while a sign-in or sign-out runs. The gate is lifted only by a successful, method-matching check made after the last sign-in or sign-out ended, with that one still the last (`settleSignIn account after confirmed`). Each check reads its own invocation's answer, never the status file's latest. | `authChangeIdentity`: a held check from before a sign-out never lifts its gate; two checks at once each keep their own answer |
| Code bound to its challenge | The code form carries the sign-in's name. A code goes only to that sign-in, while it runs and is still the account's current one; any other is refused before anything reaches the CLI. | `authChangeIdentity`: a code for the sign-out and for an unknown sign-in are refused; the right one reaches the CLI, and its own check lifts the gate |
| Recovery and disconnect | Neither clears the gate or the recorded change. Only `beginAuthChange`, `settleSignIn`, an expired sign-in and a new account write the gate. | `authChangeIdentity`, `signInAuthority` |
| Exact Console method | A metered Claude account is signed in only with the Console's own pair: `authMethod "api_key"` with `apiKeySource "/login managed key"`. Both strings were read offline from the pinned 2.1.312 binary. An environment key, a key helper, an OAuth token, a third-party method or an unknown method is refused. The invoker refuses it before a run, and the Kernel (`signInMatches`) refuses it for Settings. | `methodChecked` (unknown method, environment key, exact Console pair), unit `methods` |
| Positive status needs a successful exit | Claude's `auth status` and Codex's `login status` count only when the CLI exited 0. The invoker's `sign_in_problem` and `codex_login`, and `ProviderAccount.signedInOf`, all require it. | `methodChecked` (exit 1 with a signed-in answer: refused, never started), unit `statuses` |
| Legacy main volume | The launcher decides once, in the installation's state (`main-sign-in`), whether the shared R4 volume `lockstep-provider-auth-main` is this installation's. It is only for the usual installation with pre-R5 sign-in state, and only while the volume is unbound. Any other installation's main account gets `lockstep-<instance>-auth-main`. A volume that cannot be inspected starts no runtime. | `boundVolumes`: a second installation with the old volume present gets its own |

## B2: settlement and spending

| Finding | Change | Test |
|---|---|---|
| Recovery classifies endings as live settlement does | Recovery and live settlement share `recoveredUsage`. A refusal confirmed before the CLI started cost a known 0. A missing start marker alone is never taken as zero. | `recoveredRefusal`: an interrupted refusal of a metered request before start is final, cost 0; one after start is unknown and holds the account |
| Cost over the per-invocation bound | A reported cost above what the invocation was authorized to spend is recorded as an overrun (`OverLimit`), and its answer is not used. The account is held until a person authorizes spending again in Settings. This applies to runs, Conversation replies and Bard briefings alike, and the panel says so. | `costOverrunHeld`: a Planner and a Bard each over their bound; the account is held, another account's work goes on, and authorizing spending again releases it |

## B5: legacy briefings

A briefing captured before cover rows existed cannot show that nothing was left out. It stays
readable and is labelled "Coverage not confirmed", with its recorded boundary marked as not
confirmed. It cannot be checked in, by the page or by the action (`legacyRefusal`), and no
checkpoint moves; the person is asked for a fresh briefing. Test: `bardBoundaries` (legacy-record
regression).

## Evidence

The targeted results and the full check on the tested head are in the PR comment that names that
head.
