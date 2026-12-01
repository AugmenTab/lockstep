# Update 9B: independent review

Two independent reviews, both read-only and unprivileged. Each reviewer also ran `check-qualify-noninteractive` (PASS).

| Pass | Commit | Result |
|---|---|---|
| Review | `db8bbfe` | 1 HIGH, 0 MEDIUM, 5 LOW |
| Re-review | `a12b5c9` | 0 HIGH, 0 MEDIUM, 2 LOW (wording) |
| Final | `76254ad` | everything fixed except L4, which is a residual |

## Review of `db8bbfe`

| ID | Finding | Disposition |
|---|---|---|
| H1 | When the installer left no log, `q_install_outcome` reported "not run; nothing was changed" for **any** exit status. The installer publishes its log to `--out` only when it finishes, so a kill or a deadline (124, 137), or a `set -u` abort in the middle of a change, also leaves no log. The same false claim existed before this update. | **Fixed** in `a12b5c9`. "Not run" now requires both of these: no evidence directory (the installer creates it before any change), and exit 1 (from sudo) or 64/65 (the installer's own early checks). Anything else is `uncertain`, with a note that the installer may still be running. Tests B10 cover this. The re-review confirmed the reasoning against the installer's code: before `--out` is created, the only writes are root's working directories, and after it, every orderly exit publishes the log. |
| L1 | The RESULT/REFUSED grep was not anchored to the start of the line. | **Fixed.** It now matches only the installer's own `HH:MM:SSZ` lines, so output embedded in the log is ignored (B10). |
| L2 | The attended "not run" advice was the same whatever the exit status. | **Fixed.** The advice now depends on the status. |
| L3 | The `final` text for `uncertain` differed between the attended and noninteractive paths. | **Fixed.** |
| L4 | On a host that has a real v4.2 installed, the fixture's N1–N4 tests stop at "another package's v4.2". This skips the root, lapse and install-outcome integration paths. | **Residual.** Those decisions are unit-tested (L, B). A fixture override in the lifecycle would add a test seam to a security script. |
| L5 | The operator-procedure table did not say which exit codes apply in which mode. | **Fixed.** |

## Re-review of `a12b5c9`

- **Result:** no HIGH or MEDIUM. The re-review found no status-and-evidence combination that is reported as less severe than it is.
- **Stage handling:** the `uncertain` stage is handled wherever a stage is consulted. It cannot reach `pending-owner`, `awaiting-reboot` or eligible.
- **Bootout advice:** `installer_boundary_refusal` names the bootout only when every boundary process is a verified agent, and it never runs it.
- **Two LOW findings:** the "not run" reason should point to `lifecycle.log` in the noninteractive mode, and the `uncertain` row in the table needed rewording. Both were fixed in `76254ad`.
