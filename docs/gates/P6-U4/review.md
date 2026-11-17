# Review — C-U4 (Phase 6 Update 4)

- Two independent read-only reviewers (no edits, no builds), 2026-11-17, on the working tree against `788234f`:
  **R-U4-A** DG-08 (Haskell); **R-U4-B** security review of the attestation, the root helper and the image pin
  (it also ran the five model-free fixture checks: all 0 failures). The Implementer accepts nothing.
- R-U4-A: no High. R-U4-B: no High; **R-U3-2 closed** ("every filter anchor called before Lockstep's is flattened and
  inspected … read failures are recorded and refused") for the planned configuration.

## Findings and dispositions

| # | Sev | Finding | Disposition |
|---|---|---|---|
| R-U4-1 | Medium | A Done given before a later revision changes the gate prerequisite's text still releases the phase (Ticket stays `done`; `FixDone` has no invalidation). Same for a new gate whose prerequisite was already Done. | **Owner decision DG08-U4-1.** The approving owner sees the change in the reconciliation, so no unauthorized path; but it is a signoff of other content. A fix needs a re-signoff path for a Done task (none exists). Not changed. |
| R-U4-2 | Medium | The dispatcher now read the plan (and decoded the document) once per unit per pass | **Fixed:** `Tasks.projectTaskReader` reads the links once per pass (`Dispatch.dispatchFacts`). |
| R-U4-3 | Low | `gateCycle` was quadratic-plus on list scans | **Fixed:** one `Map` adjacency and `Data.Graph.stronglyConnComp`. |
| R-U4-4 | Low | Approval did not re-check `gateCycle` (a revision proposed before U4 could be approved) | **Fixed:** `decidePlan` refuses `gate-cycle`. |
| R-U4-5 | Medium | The root helper trusted an existing output directory (symlink/rename of the temp file → root `chmod`/`mv` through a link) | **Fixed:** the directory must be the helper's own, real, not group/other-writable, the snapshot path not a link; check H6 (2 cases). |
| R-U4-6 | Low/Med | Unchecked writes: a truncated snapshot could lose the trailing `unreadable` mark or the `lo0 (skip)` line | **Fixed:** body assembled in memory, the first failed read written right after the header, one write with a size check, `mv` only after. |
| R-U4-7 | Low | The snapshot is several pfctl reads, not one view | **Fixed (detection):** the main ruleset is read again at the end; a change is `unreadable`. |
| R-U4-8 | Low | `limactl start` could make a missing disk from the floating v1 image | **Fixed:** a start (provision or lifecycle) that would make the disk requires the pinned image (`disk-missing-image-…`); T10. `brigid1`/`brigidv` both have their disk. |
| R-U4-9 | Low | Existing pf states survive a policy restore | **D-11:** V11 now kills states to private ranges after the restore (`pfctl -k`); listed in the install procedure. |
| R-U4-10 | Low | The table is checked as a superset of a shorter list; ff00::/8 etc. not required; table contents not digest-bound | **Residual, recorded.** Requiring more ranges or a table digest changes the frozen record format (`host-boundary` B5 refuses an extra line) and the frozen R-U3 fixture: needs a future amendment. D6-SEC §3 installs the full table; D-11 V6/V6b measure. |
| R-U4-11 | Low (measure) | A plain (non-`pass`) NAT rule might defeat `user` matching on macOS pf | **D-11 measurement** (the install adds no NAT rule; Internet Sharing adds NAT on bridge interfaces). Proposed attended control in `d11-qualification.md`. |
| R-U4-12 | Low | `LOCKSTEP_TEST_SNAPSHOT_OWNER` relaxes the root-owner check | **Residual:** the Supervisor's `attest` passes only `PATH` and `LC_ALL` (U3 review), so it cannot reach production; removing it would change frozen fixture checks. |
| R-U4-13 | Low | `image_check` ignores `kernel:`/`initrd:` sub-locations | **Residual:** templates are repository files (the trust root); none has them. |
| R-U4-14..19 | Low | gate cycle through a person's own task dependency; withdrawn units fall outside the gate; `gatesRemoved` conservative false positives and a withdraw-and-re-add blind spot (still owner-approved); test hygiene (`k` helper recursion mirrors the frozen U2 helper) | **Recorded** in DG-08 notes; no change. Each still needs the owner's plan approval or leaves units held (fail closed). |

Untested assumptions the attended D-11 must confirm (R-U4-B): `pfctl -a <missing anchor> -s rules` exits non-zero;
a top-level `anchor "*"` fails closed in the helper.
