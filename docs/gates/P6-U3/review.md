# Review — C-U3 (Phase 6 Update 3)

- Reviewed: `de29565..55d0ebe` against `contract.md` and the handoff §2.1, §3.1, §5.2, §5.3.
- Reviewer: an independent read-only agent (no edits, builds or tests), 2026-11-17. The Implementer accepts nothing.
- Found sound by the reviewer:
  - **No transaction can start after a "never started" cancellation.**
    - Both paths take the per-hand-over lock first.
    - The settlement and the task's cancellation are written in one database transaction.
    - A start that was waiting reads the committed settlement.
    - Pending work orders are filtered.
  - **No deadlock cycle.** Cancel takes the work-order lock, then the tasks table. Start takes the work-order lock,
    then the engineer, then the FK row share.
  - **The frozen `cancelBeforeStart` still holds.**
  - **The cancellation rule matches its unit tests.**
  - **The boundary decision fails closed**: `parseAttestation`, `attest`, and the missing or relative script path
    in `boundaryFromEnvironment`. `LOCKSTEP_TEST_SNAPSHOT_OWNER` cannot reach the production check, because `attest`
    passes only `PATH` and `LC_ALL`.
  - **The scripts are bash 3.2 compatible.**

## Findings and dispositions (R-U3)

| # | Severity | Finding | Disposition |
|---|---|---|---|
| R-U3-1 | **High** | `anchor-bypassed` misses a `pass quick` rule with nothing between `pass` and `quick` (`pass quick all`, `pass quick on lo0 all`) | **Fixed**: any `pass` rule containing the word `quick`. Remediation check RED → GREEN. |
| R-U3-2 | **High** | A `quick` rule *inside* an earlier anchor (`com.apple/*`) also decides first; the attestation never looks inside | **Stopped for the owner (A-U3-2).** The fix (the root helper writes each earlier anchor's flattened rules; the attestation refuses `anchor-uninspected` or `anchor-bypassed`) makes the frozen U3 fixture check's E1 fail, because E1's snapshot has `com.apple/*` before Lockstep's anchor and no contents. Amending a frozen check needs your word. Interim: D6-SEC §3 now **places Lockstep's anchor before `com.apple/*`**, so no anchor decides first. The script records the gap in a comment. No live exposure: the attestation is not configured anywhere yet, and with no snapshot it fails closed (`snapshot-missing`). |
| R-U3-3 | Medium | The anchor line was matched by substring: `scrub-anchor "com.lockstep.capsule"`, or a conditioned `anchor … in on en0`, counted | **Fixed**: the exact line `anchor "com.lockstep.capsule" all`. Remediation check RED → GREEN. |
| R-U3-4 | Medium | A predictable shared temporary file (`/tmp/lockstep-hbe.$$`, since `attest` clears `TMPDIR`) could be pre-created by another user | **Fixed**: the rules are held in memory; no file is written. Remediation check. |
| R-U3-5 | Medium | The boundary was checked once before all clarifications and drafts (N+M role invocations) | **Fixed**: re-attested before each clarification and each draft (`stoppingOrHeld`). Remediation test `draftHeld`. |
| R-U3-6 | Low | A refused never-started settlement was reported as if settled; a missing admission was refused `superseded` | **Fixed**: nothing reported, tried again next pass; `not-admitted`. |
| R-U3-7 | Low | Any settlement refused the start as `cancel-settled` | **Fixed**: `cancel-settled` only for `canceled`, `hand-over-superseded` otherwise. |
| R-U3-8 | Low | A negated entry in `<lockstep_private>` would go unnoticed | **Fixed**: any `!` entry is `table-incomplete`. Remediation check. |
| R-U3-9 | Low | `BoundaryHoldTest` changed the verdict only between passes, so the per-step check was not exercised | **Fixed** by a new test, `stepHeld`, with a counting stand-in. The frozen test is unchanged. |
| R-U3-10 | Low | `GateDRecoveryTest.rejectionAfterStart`'s "never accepted" was vacuous (f2 had no scripts) | **Fixed** by a new test, `rejectionWithScripts`. The frozen test is unchanged; its halt-code assertion still shows the effect. |

Also fixed while testing R-U3: macOS `head -n 0` printed an error when Lockstep's anchor was the first rule (output
only; the result was right).

## Remediation evidence

- `scripts/lib/check-host-boundary-effective-review`. RED against the reviewed script (`hbe-at-55d0ebe`): 6 of 8 fail
  at their defect; the `pass log quick` case and the control are guards. GREEN: 8/8. The frozen
  `check-host-boundary-effective` is still 34/34.
- `test/integration/Lockstep/UpdateThreeReviewTest.hs` (3), results in the contract's freeze record (R-U3).

## A-U3-2 — the amendment R-U3-2 needs (owner)

`scripts/lib/check-host-boundary-effective` (U3-frozen, `ab300606…`): E1's fixture snapshot gains a
`== anchor-contents com.apple/*` section (empty, or Apple's rules without `pass … quick`), and new cases are added:
an earlier anchor whose contents are missing → `anchor-uninspected`; one with a `pass … quick` → `anchor-bypassed`;
an unexpanded nested anchor → `anchor-uninspected`. No existing assertion is weakened. The script change replaces the
"KNOWN GAP R-U3-2" comment in `scripts/capsule/host-boundary-effective` with this (written and syntax-checked, then
withdrawn before commit because it fails the frozen E1):

```bash
while IFS= read -r name; do
  [ -n "$name" ] || continue
  grep -q -x -F "== anchor-contents $name" "$snapshot" || refuse anchor-uninspected "the earlier anchor \"$name\" is not in the snapshot, so it may decide first"
  inner=$(section "anchor-contents $name")
  if printf '%s\n' "$inner" | grep -q -E '^anchor[[:space:]]'; then
    refuse anchor-uninspected "the earlier anchor \"$name\" calls another anchor the snapshot did not expand"
  fi
  hit=$(printf '%s\n' "$inner" | quick_pass)
  [ -z "$hit" ] || refuse anchor-bypassed "a rule in the earlier anchor \"$name\" decides first: $hit"
done << EOF
$(printf '%s\n' "$earlier" | sed -n 's/^anchor "\([^"]*\)".*/\1/p')
EOF
```

The root helper (D6-SEC §3) then writes, for every anchor called before Lockstep's, `== anchor-contents NAME` with
`pfctl -a NAME -s rules` for NAME and each of its sub-anchors (`pfctl -a NAME -s Anchors -r`), flattened.
