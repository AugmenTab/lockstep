# Queue recovery

## Private review

Read the private review JSON before preparing a delta. The rows preserve the source message and indexed proposal, position, any explicit G phase, captured prerequisite clause, run decisions and per-ID transition. The owner review lists uncertain roots, conflicts and gates together. Candidate edges use explicit numbered references in the captured text. Treat their technical kind as provisional. An earlier outline can use the same numbers for different deliverables. Check the source title, requirements state and external device or signing conditions. Never adopt an earlier graph by ordinal. The first Ready entry is a queue observation only. Read the Engineer decision in Lockstep for the actual continuation, provider hold and next claim.

The retained private rehearsal found 42 conversation Work Units, 52 runs, zero current edges and no approved requirements revision in the database. Of the 42, 26 need attention, 12 are in review and four are in Backlog. There are no Ready units. Only the four Backlog units are candidates for immediate link edits. The earlier outline differs from the captured batches. All inferred links require owner review.

## Later cutover under separate owner authority

1. In the installation controls enable Pause all, confirm no executing or unsettled process and keep the hold across service restarts. Check the Engineer's existing intent and paused continuations. Preserve a fresh database and repository backup before transitions. For each reviewed changed binding use Cancel on that Work Unit, wait for confirmed settlement and verify its original ID in Backlog. For unchanged bindings review the pending question and explicit Resume separately. Do not resume during recovery. Leave accepted results untouched.
2. With dispatch still held, stop application writers while retaining PostgreSQL. Check the launcher identity and take a new capture after any approved transitions. Verify the repository refs and preserve the corresponding bundle. Compare with the prior private manifest and account for every changed field. The additional installation_limit table records the durable hold. Review any migration differences explicitly.
3. Edit the new private delta and review the complete ID list, reasons and kinds. Rehearse on a fresh restore. A reviewed rehearsal requires Pause all in the backup and emits a private guarded transaction after rollback, commit, compare and replay checks. Check its SHA-256 against transaction_sha256 in the matching receipt. The transaction embeds sensitive records. Keep every generated file private.
4. Only after independent authorization, verify the stopped application, exact original container and volume against instance.json, approved file digest, and current backup. The following commands illustrate the sequence. Use the verified instance name and private paths. Never use a rehearsal receipt as proof of a live write.

```sh
scripts/queue-evidence capture "$INSTANCE" Caesura .local/cutover
# Review and explicitly approve the new delta.json before continuing.
scripts/queue-evidence rehearse .local/cutover
shasum -a 256 ".local/cutover/guarded-$APPROVED_DIGEST.sql"
# Separate owner-authorized offline step only, after exact digest and identity review.
docker exec -i "$VERIFIED_DB" psql -X -U lockstep -d lockstep -v ON_ERROR_STOP=1 < ".local/cutover/guarded-$APPROVED_DIGEST.sql"
scripts/queue-evidence capture "$INSTANCE" Caesura .local/after
scripts/queue-evidence compare .local/cutover/manifest.json .local/after/manifest.json --report .local/diff.json
# Independently review changed IDs, endpoints, revisions and timestamps.
scripts/queue-evidence compare .local/cutover/manifest.json .local/after/manifest.json --allow .local/approved-fields.json
```

The first comparison exits nonzero for any change. The transaction checks the entire snapshot before and after the edit under lock. Any mismatch aborts. If the result is uncertain, keep dispatch paused and re-export before deciding anything. A stale transaction cannot apply twice. Archive the comparison and actual timestamps separately. Restart the application under Pause all and verify the held decision and queue again. A prior Running intent may dispatch on release. Explicitly review all projects and continuations before authorizing a separate release and Start. Restore only through the isolated rollback procedure below.

## Rehearsal commands

The first restore creates a project-bound `delta.json` with no changes. Run `scripts/queue-evidence rehearse .local/snapshot` again after editing it. Each preview is a private JSON file with the proposed links, source, history and eligibility of every ID. Unknown phases remain null. No edge follows merely from the order of a conversation.

For each addition supply `unit`, `requires`, `revision`, `kind` (technical or human-approval) and a nonempty `reason` citing reviewed source material. Confirm every reference by ID against the manifest. Only mark `reviewed` true after reviewing the exact proposal. Rehearsal then injects a late failure, compares rollback, applies the addition in a locked transaction, compares the exact expected fields, restarts the isolated database, and checks replay. Save the receipt with the matching preview. The container has no dispatcher or network and is discarded. A receipt describes the disposable copy only.

Keep active or accepted work and waiting questions held. If the recorded contract is unchanged, review resumption separately. A changed contract requires explicit cancellation of that run, confirmation of its end and a fresh attempt on the same ID. Never use project Stop as a repair. For a later cutover, first review the full delta, inhibit dispatch across restart, back up and compare again. Rehearse any changed baseline anew. This tool deliberately has no live write mode. Keep starting work a separate owner action.

From the launcher checkout run `scripts/queue-evidence capture reset Caesura .local/snapshot` with a new private directory. Keep the dump, digest and JSON private. Preserve the repository independently with `git bundle create /private/path/refs.bundle --all` in the verified checkout and verify with `git bundle verify /private/path/refs.bundle`. Check accepted and basis objects separately before relying on these refs.

Run `scripts/queue-evidence rehearse .local/snapshot` for a second digest-checked restore with no network, app, host mounts or reused database. Compare two exports with `scripts/queue-evidence compare BEFORE.json AFTER.json`. Expect zero differences. Confirm the project, repository and exact original IDs independently. Never restore over live state during rehearsal.

Follow engineering_run.unit_id in inserted_at order to work_unit, then source_message_id and source_proposal_index. Join invocation.engineering_run_id by run ID for routing, outcome and usage. Compare project_event history with dependency endpoints. Current edges alone cannot establish claim-time state. The observed snapshot had 42 conversation units, zero edges and 52 runs. The first four recorded starts used Claude Planner. Two later failed Codex Implementer calls reported a non-Lockstep MCP server. No original stream was established. Keep dispatch inhibited before any cutover, take a fresh backup and review every delta.

## Export a disposable copy before and after a change

Run these commands from the checkout. Use a new private directory for each rehearsal. The receipt binds the generated name, full Docker ID, project, image and backup digest. Export verifies isolation on each use. The copy runs PostgreSQL alone on tmpfs with networking disabled. It disappears on shutdown. Never attach an application, live mount, credentials or a provider.

```sh
scripts/queue-evidence restore .local/snapshot .local/copy.json
scripts/queue-evidence export .local/copy.json .local/before.json
# Perform the reviewed offline SQL change only on the receipt's disposable container.
scripts/queue-evidence export .local/copy.json .local/after.json
scripts/queue-evidence compare .local/before.json .local/after.json --report .local/actual.json
scripts/queue-evidence compare .local/before.json .local/after.json --allow .local/reviewed.json
scripts/queue-evidence close .local/copy.json
```

Strict comparison exits nonzero on any change. The private report lists paths by table, row ID and field, or by table and edge ID for additions and removals. Each before and after is a singleton array of the exact value. An empty array means absent, distinct from [null]. Prepare the reviewed file independently in this format. An extra or missing change fails. Unit identity replacement fails even when listed. Never publish manifests, receipts or reports.

The repository row retains the ID, folder grant, Git identity, physical key and development head. Run rows retain basis, candidate and accepted commits. For the original capture a separate all-refs bundle was verified and cloned bare. All 12 distinct bases and all 12 distinct accepted commits resolved in the clone. This does not back up uncommitted files or establish historical claim-time dependencies. Two later Codex Implementer failures named MCP server `codex` in the stored outcome. No event envelope was recovered.

Run `python3 test/queue_evidence.py --database` for the disposable PostgreSQL fixture. It extends the repository's R4 service dump with synthetic conversation sources, repeated titles, mixed columns, human and technical edges and a briefing ledger case. It tests the evidence interface separately from application migration tests.

An order change requires a separate exact index delta for every displaced ID in addition to the changed row fields. For example, the private report for one added nullable column contains entries like this redacted one.

~~~json
[{"path":["engineering_run","<run ID>","answer_revision"],"before":[],"after":[null]}]
~~~

Phase A adds this nullable integer through the existing schema migration. Existing rows have no answer revision. Rehearse on a disposable copy before any deployment. For rollback, keep dispatch stopped and restore the matching pre-upgrade database and Git refs together in isolation. Compare to the original manifest before switching back. Do not discard later owner changes.

## Workspace upgrade rehearsal

Use the production Orville migration on a fresh, verified disposable restore. Keep the service and dispatcher absent. The reviewed rehearsal used a migration-only executable linked to Lockstep, with a single connection to the restore's loopback PostgreSQL. It ran in the isolated database container's network namespace with no external network. The only database action in that executable was the following call.

```haskell
O.runOrville pool Lockstep.Database.Migrate.migrate
```

Require `Right ()`. Export before migration, after migration and after a second migration. Compare both outputs with the original using the same per-ID allowlist. For a pre-A snapshot the only permitted changes are absent to null for `engineering_run.answer_revision`, `engineer.defaults`, `provider_account.incident` and `message.thread_ordinal`. Only include fields that were actually absent on the reviewed baseline. Check every original ID, source index, message, dependency and position. Never populate historical ordinals. Manual SQL shape tests alone cannot verify this migration.

The retained original predates inclusion of installation limits in the manifest. The rehearsal included that table from the untouched restore before comparing and required it to match again after an independent fresh restore. No hold was written to that backup. Isolation came from running the migrator alone. The later cutover still requires the durable Pause all procedure above, a fresh baseline including installation limits and separate review of the actual links. Keep the pre-upgrade revision and its matching dump, repository bundle and any uncommitted files together. On rollback verify all of them offline before restarting under the hold.

Before enabling provider work, review the [provider checks](provider-verification.md) with the owner. Separately authorize any authenticated qualification on a disposable project. Check the selected account, model, VM, read-only tools, invocation settlement and Stop before considering release. A scripted account or offline CLI test cannot establish authenticated operation.

## Local Engineer controls

The queue header uses the same engineerActions fragment as Engineers. Its forms carry the displayed intent revision and a local return address. The server chooses a known route, reads the current state again on refusal and returns normal HTML. HTMX selects the project-specific controls and related status elements only. The active card and activity panel submit the shared Stop form by ID. A poll yields to Stop. A conflict shows the refreshed controls and a retry message. Without JavaScript, the form still submits and a successful change returns to the originating tab. Keep editable fields and the conversation outside every target.
