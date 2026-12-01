# Update 9C — independent review record

**Reviewer:** an independent read-only agent, given the code and the Planner's handoff, not the Implementer's conclusions.
**Scope:** the whole change set over `58ed7f1`.

**What the reviewer checked:**
- the package is unchanged: every manifest file, by digest and by `git diff`;
- the line counts on the all-PASS path match the inventory (V11 6, V12c 2, V20 2, V19 7, V6b 2–3 + 1 MEASURED);
- the fault, detection, refusal and restoration decisions fail closed;
- pipefail and `set -u` hazards;
- variable reuse between V11 and V11b;
- the exposure gate's position;
- the preflight decision;
- the export allowlist against the new evidence names;
- the quoting of the guest commands;
- the control state's allocation.

**Result:** no HIGH finding. Two MEDIUM and eight LOW findings, all fixed below; nothing remains open.

| ID | Finding | Fix | Test |
|---|---|---|---|
| M1 | After a post-reboot failure, NEXT read `post-reboot/results-final.tsv`, which the post-reboot run never writes. It always said "no D-11 results". | It reads `post-reboot/results.tsv`, the file `q_final` reads. | `check-qualification-lib` N8 |
| M2 | `q_failure_kinds` called a delivered V19 probe, a run during the loss (V12b) and an undetected loss "other", which pointed to a harness defect. | These texts are classified as exposures. | N7 |
| L1 | Release could remove the control state although d11c remained (its destroy had failed); the process match missed `--state DIR` followed by a space. | The state is kept while `records/d11c` exists. The match covers `/`, a space, a tab and end of line. | C7 (two new cases) |
| L2 | The timing line could print a detection time for a detection that was not valid, and a restoration interval for a restoration that was not verified. | Each is printed only when it holds; otherwise "none (…)". | review of the line |
| L3 | V6b's host-IPv6 refusal was taken without showing its listener live (the host's own RST would read as a refusal). | The listener is proven live before and after the probe; otherwise BLOCKED. | review of the code |
| L4 | A journal count that fell (rotation) read as "nothing delivered". | `d11_rose` returns `unknown` when the count falls. | `check-d11-lib` E9 |
| L5 | A crashed `lan-exposure` (no verdict line) could still pass by the boundary, with an empty listener list. | "exposed" only with its own verdict line; otherwise an incomplete inventory (FAIL). | `check-preflight-exposure` W7 |
| L6 | No answer from the pre-fault Supervisor check (Docker, the image) was a FAIL. | A hold is FAIL, and no answer is BLOCKED (a missing prerequisite). | review of the code |
| L7 | A failed bootout left the other fault scenarios without any line. | They are NOT_RUN, each named. | review of the code |
| L8 | A trailing empty `--expect` alternative was accepted. | Any empty alternative is refused (64). | `check-qualification-lib` X1 |

**Notes kept for the record (not defects):**
- `log_lines` reads the enforcement log through the calling shell's redirection. That works because the log is 0644;
  if its mode tightened, V11's "new daemon log line" check could look at old lines. This predates Update 9C and is
  unchanged.
- On a masked loss the harness accepts `interface-skipped` as the detection although the run did not skip lo0 itself.
  That is the Planner's decision. The anchor-specific obligation is kept separately by the controlled step, which
  requires `anchor=empty lo0=filtered` from pf and the snapshot, and records a re-skip by another party as
  INCONCLUSIVE.

**Verification after the fixes:** `check-d11-lib`, `check-qualification-lib` and `check-preflight-exposure` pass, and
`bash -n` passes. The full preparation was then rerun at the committed revision; see the return packet.
