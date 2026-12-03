# Review — C-U5 (Phase 6 Update 5)

- Two independent read-only reviewers (no edits, no runs), 2026-11-23, on the working tree against `1a07d81`:
  **R-U5-A** DG08-U4-1 (Haskell); **R-U5-B** security review of the boundary-user chain, the installed runtime, the
  installer, the attestation and the fixtures. R-U5-B re-reviewed the fixes. The Implementer accepts nothing.
- R-U5-A: no High. R-U5-B first pass: **three High** (B1, B2, B7-as-evidence); after the redesign, re-review: **no High
  remains**, nothing above Low.

## R-U5-A (DG08-U4-1)

| # | Sev | Finding | Disposition |
|---|---|---|---|
| A1 | Medium | Deadlock: the signoff row's FKs to the EXCLUSIVE-locked tasks/projects tables made a Done (holding its transaction row) wait on `lockTasks`, while an approval or a signoff holding `lockTasks` waited on that row or on `lockSignoffs` | **Fixed:** no FK into projects/tasks (the unit stays pinned by `(revision_id, prerequisite_key)` → `plan_units`); `lockSignoffs` last |
| A2 | Medium | A Done could sign off a digest its fix was never handed over under (unit withdrawn, then re-added changed: reconciled as "added", fix not invalidated) | **Fixed:** the Done signs off only requirements whose digest equals the unit's in the revision the scheduler handed the fix over under; test `R-U5-A2`. Residual: a person's own hand-over records no revision, so the effective one stands for it |
| A3 | Low/Med | A change upstream of the prerequisite (one of its own technical prerequisites) is not a change of its digest | **Owner decision** (packet): the decision says "the prerequisite's approved content digest"; folding upstream digests in is a stricter alternative |
| A4 | Low | One idempotency key shared by every signoff form on the page | **Fixed:** one key per form |
| A5 | Low | Upgrade: phases signed off by a Done before this update now hold | **Disclosed** (packet, owner decision); conservative by design |
| A6 | Low | DB does not enforce that the revision is approved, the task matches the unit, project matches the plan; key length | Length CHECK **added**; the rest enforced by the application (recorded) |
| A7 | Low | `doneIn` read a done Ticket past newer live work; a settled request's key binds nothing | **Fixed** (latest fix Done, or done Ticket with no live/accepted/invalidated newer fix); key semantics documented |
| A8 | Low | Test gaps (concurrency of Done with approval/signoff; withdraw/re-add) | withdraw/re-add **added**; the deadlock's cause removed (no concurrent test) |

## R-U5-B (boundary-user chain)

| # | Sev | Finding | Disposition |
|---|---|---|---|
| B1 | **High** | The owner's helper wrote, chmodded and copied through paths inside a directory the boundary user could rename and replace (cancel file, exchange population, `.capsule-out` reads, preflight probe) | **Fixed by redesign:** the exchange is the owner's (0750, `bl_exchange_ok`); runs filled at 0700 then closed; only `.capsule-out` (owner's, 2770) takes the runtime's writes; results come back only as `export` streams; cancel is `mkdir`; preflight probes go to the owner's exchange. Fixture B15, B18–B21 |
| B2 | **High** | Hard links (and swapped files) could make the owner copy its own private files into run output | **Fixed:** the owner never reads boundary-written files by path; `export` reads with the boundary user's rights and requires a single-link regular file it owns. Fixture B20 |
| B3 | Medium | Caller PATH reaches the runtime (macOS sudo has no secure_path); owner-writable `/opt/homebrew/bin` first | **Fixed:** PATH pinned before any external command, system first, Lima last; sudoers `Defaults! env_reset, !setenv, secure_path`. Fixture C13 (stand-in passes the caller's PATH). **Residual:** `limactl` itself is owner-installed Homebrew code run as the boundary user (owner trust root; the rule limits arguments, not that code) |
| B4 | Medium | Group-writable state let the owner's group rewrite VM configurations consistently | **Fixed:** `umask 027`, 0750/0640, Lima 0700; state must not be group-writable. Fixture C1, B15 |
| B5 | Low/Med | Installer's idle check racy; a swapped release mixes with a running call | **Fixed:** also refuses while any helper/runtime runs; `resource_ok` re-checks the manifest digest captured at start. Residual (Low): still check-then-act — stop the service first (§C step 0) |
| B6 | Low | Host agents matched by name only | **Fixed:** matched by this state's instance directory in the arguments; `ps -ww`. A look-alike argv by another local user can only refuse runs |
| B7 | Medium/High as evidence | D-11 negatives passed vacuously; V2b first match by name; the fixture hid B1–B3 | **Fixed:** V0c requires sudo's own refusal; hostile-environment V0c; V2b every match by uid and Lima home; fixture gained B15, B19–B21, C13 and the PATH-passing stand-in |
| B8 | (Implementer, RED) | At `1a07d81` the Supervisor's unattended attestation passed with a version-1 configuration (runtime as the owner): only the preflight checked the execution identity | **Fixed:** execution binding in `host-boundary-effective` (D1–D7) |

Re-review Lows (after the fixes):

| # | Finding | Disposition |
|---|---|---|
| B9 | Preflight reads the boundary-owned `run.out` by path (could leak 3 lines of an owner file into the preflight message, if the boundary user is compromised) | **Residual** (Low; preflight output is the owner's terminal, not a model's); fix: an export of the probe output |
| B10 | No check after extraction; set-id bits kept | **Fixed:** `find ! -type f ! -type d` after extracting; `ug-s` |
| B11 | `ps` without `-ww` | **Fixed** (helper, attestation, installer, D-11) |
| B12 | Exchange's ancestors not checked (owner misconfiguration could put it under a boundary-owned directory) | **Residual** (Low; owner-written configuration; D6-SEC fixes the path under `.local`) |
| B13 | Boundary user can make undeletable subdirectories in `.capsule-out` (disk denial of service) | **Residual** (Low; logged, fails no run) |
| B14 | Installer check-then-act | as B5 |
| B15 | Lima owner-writable | as B3 residual |

Not covered by any fixture (D-11 must measure): macOS `/bin/bash` 3.2 executing the installed-mode paths (parsed with
3.2.57; the repository-mode template fixture passes under it); real sudoers parsing; that Lima's host agent arguments
contain its instance directory; hard-link creation rules on APFS (the design no longer depends on them).
