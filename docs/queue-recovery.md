# Queue recovery

## Private review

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

## Local Engineer controls

The queue header uses the same engineerActions fragment as Engineers. Its forms carry the displayed intent revision and a local return address. The server chooses a known route, reads the current state again on refusal and returns normal HTML. HTMX selects the project-specific controls and related status elements only. The active card and activity panel submit the shared Stop form by ID. A poll yields to Stop. A conflict shows the refreshed controls and a retry message. Without JavaScript, the form still submits and a successful change returns to the originating tab. Keep editable fields and the conversation outside every target.
