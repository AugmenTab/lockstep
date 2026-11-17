# Phase 6 Update 3 §2.3 — reconciliation of the Update 2 frozen-test amendment identities

- Authority: `.local/plans/phase-06_update3.md` §2.3. Records only: no test or product file was changed for this item.
- Written by the single Implementer, 2026-11-16, at `phase-6` `de29565`. The Implementer accepts nothing.

## Finding

**Identifier collision in one record only. No amendment was applied outside its authorized scope.**

The amendment register (`docs/gates/P6/update2-amendments.md`), the owner-decision record
(`docs/gates/P6/update2-decisions.md`), the C-U2 contract's freeze record and the Git history agree. The Update 2
retrospective (`.local/retros/retro-06_update2.md`, "Owner decisions taken during the round") alone attached the label
**A-U2-3** to the decision **OQ-P6.9-2** (stale-proposal rejection) and described it as "Amends `ProposalReviewTest`".
That is wrong in two ways: OQ-P6.9-2 amended no frozen test (it is qualified by the new, separately frozen
`ProposalIntegrityTest.staleRejection`), and A-U2-3 is the owner's separate authorization of the
`ProposalReviewTest.spelling` fixture correction.

## Distinct identities (authoritative)

| Identity | What the owner authorized | Frozen file changed | Recorded in |
|---|---|---|---|
| **A-U2-1** | `PlanTest.parity` correction (R6.2: `core` names `lockstep-engineering`) | `test/integration/Lockstep/PlanTest.hs` | decisions row A-U2-1; register A-U2-1; C-U2 U2-A freeze |
| **OQ-P6.9-1 → A-U2-2** | Stronger recorded-commit evidence: (a) the shared fixture cites a commit a fix recorded; (b) `selfPrivilege` registers `team-checks` | `test/integration/Lockstep/ProposalTest.hs` | decisions row OQ-P6.9-1; register A-U2-2; C-U2 U2-B freeze |
| **A-U2-3** | `ProposalReviewTest.spelling` fixture: `halted` keeps a clean folder; `spelling` cites the recorded basis commit (lower and upper case) instead of the literal `0123…4567` | `test/integration/Lockstep/ProposalReviewTest.hs` | decisions row A-U2-3; register A-U2-3; C-U2 U2-B freeze |
| **OQ-P6.9-2** (no amendment) | A stale, pending proposal may be rejected (terminal, non-authorizing); approving it stays forbidden | none (new frozen `ProposalIntegrityTest.staleRejection`) | decisions row OQ-P6.9-2; C-U2 Q2 |

### Historical alias (kept, not erased)

- **"OQ-P6.9-2 → A-U2-3 … Amends `ProposalReviewTest`"** in `.local/retros/retro-06_update2.md` is a mistaken
  identifier. It is an alias for nothing: read A-U2-3 as the row above, and OQ-P6.9-2 as a decision with no frozen-test
  amendment. The retrospective's text is kept as written; an erratum pointing here was appended to it.

## Verification performed

Digests computed with `shasum -a 256` on files extracted from the commits named (`git show <rev>:<path>`), and on the
working tree at `de29565` (clean).

| File | Before (at `2dd48b2`) | Register "old" | After (at `de29565`) | Register "new" | Changed in |
|---|---|---|---|---|---|
| `PlanTest.hs` | `ba6239f10e5f…d5e1a09d` | same ✓ | `4212d49da487…84b759c7` | same ✓ | `21b39fb` only |
| `ProposalTest.hs` | `f3c389c145bc…091bd975` | same ✓ | `6a66504475dd…ab2b8301` | same ✓ | `159bd3d` only |
| `ProposalReviewTest.hs` | `06e8e6940b8e…271b5494` | same ✓ | `12dbebfda3ca…f779493a` | same ✓ | `159bd3d` only |

Full digests are in `docs/gates/P6/update2-amendments.md`; each matched exactly.

Changed assertions, read from `git diff 2dd48b2 de29565` per file:

- `PlanTest.hs`: one import line; in `parity` only, `core` is given `lockstep-engineering`, the engineering checks
  are chosen, and two counts are added (`greenfield` 1, `bug-fix` 1). Matches A-U2-1 exactly.
- `ProposalTest.hs`: `haltedFix` no longer writes `notes.txt`; new helper `recordedCommit`; `proposal` takes the commit;
  each case obtains a recorded commit; `selfPrivilege` registers `team-checks` 1. No assertion removed or weakened.
  Matches OQ-P6.9-1 (a) and (b) exactly.
- `ProposalReviewTest.hs`: `halted` no longer writes `notes.txt`; `spelling` reads the recorded basis instead of the
  literal. No other line changed. Matches A-U2-3 exactly.

The only other frozen files changed by Update 2 were the shared runners (`test/{unit,integration}/Main.hs`), additively
(registrations), with each new digest recorded in the C-U2 and C-P6.11 freeze records.

## Disposition

Administrative correction only (§2.3: "If the code changes match the owner's substantive approvals, correct the
administrative records only"). No working implementation was reopened. All original owner approvals are preserved
unchanged in `update2-decisions.md`.
