# R5 review 3: what changed, and the evidence

The response to PR #5's third review (6354915882, on 8766124; 2026-12-15). It covers only the
remaining B1 crash-consistency residual. B2 through B5 and the other B1 fixes stay closed. No live
model call was made, no money was spent, no owner credential was changed, and nothing was done for
Caesura.

## B1: a sign-in change's authority is durable before it is handed over

The finding: `beginAuthChange` wrote the sign-in or sign-out request to the exchange inside the
transaction that recorded it, before that transaction committed. The invoker could start the
request while a crash or rollback lost the record, which left a credential-changing process that
nothing tracked.

The change splits the handoff in three. Each step reuses the account's row lock and the existing
exchange protocol.

| Step | What it does |
|---|---|
| `beginAuthChange` | Refuses while an invocation may run on the account, or while its last change is not closed. Otherwise it records the new change's name (`auth_change`), marks it open (`auth_change_closed_at` empty), sets the sign-in gate, and commits. Nothing has been published yet. |
| `publishAuthChange` | With the row locked, writes the request only while this change is still the account's last and still open. A change already abandoned or replaced is refused, so it is never published late. It records nothing itself. A failure, or an interruption after the request was written, leaves the change open and the gate set. |
| `closeAuthChange` | With the row locked (so nothing is being published at that moment), closes the last change: when its receipt confirms it ended, or when its request is absent, meaning it was never published, or it ended and was removed. A change whose request is there and whose end is not confirmed stays open, because it may run. |

How Settings uses the three steps:

- **Check again** first closes the last change. It is refused while that change may run.
- **Sign in** and **Sign out** first end a running change, cancelling it and closing it once its
  end is confirmed. Then they begin the new change and publish it.
- **A code** goes only to the named sign-in, after the close step. An abandoned sign-in is
  closed there and never receives the code.
- **The gate** is lifted only by a confirming check of the account's last change, and only once
  that change is closed (`settleSignIn`).

The ordinary lifecycle from review 2 is unchanged: interleavings, code binding, exact method, and
the legacy volume.

## Test

`authHandoffDurable` uses the existing fixture, the real invoker, the real Settings actions and
a held stand-in CLI. No owner credential is changed and no paid call is made.

**Interrupted before publication.** The sign-in is begun and committed, then the service
restarts.
- The change survives as the account's last, still open, and holds the account.
- A check from before it does not lift the gate.
- Check again closes the change as abandoned, and only then lifts the gate.
- A late publication of the same change is refused. Nothing is handed over, and no request
  appears.

**Interrupted after publication.** The sign-out's request is written, then the handoff throws
before it returns. The stand-in CLI runs, held, and the service restarts.
- The change survives, still open, and holds the account.
- A stale check does not lift the gate.
- Check again is refused, saying the change is still running.
- Another change is refused and nothing is published.
- A run waits for the sign-in, and nothing is sent to the model.
- A person's new sign-in cancels the interrupted sign-out and confirms its end before it begins.
  Its own check lifts the gate, and the waiting work goes on.

`authChangeIdentity` and `signInAuthority` still pass. The second now begins and publishes
through the two calls.

## Evidence

The targeted results, the stress and license results, and the full check on the tested head are
in the PR comment that names that head.
