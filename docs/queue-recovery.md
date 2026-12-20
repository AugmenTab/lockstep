# Queue recovery

## Private review

The first restore creates a project-bound `delta.json` with no changes. Run `scripts/queue-evidence rehearse .local/snapshot` again after editing it. Each preview is a private JSON file with the proposed links, source, history and eligibility of every ID. Unknown phases remain null. No edge follows merely from the order of a conversation.

For each addition supply `unit`, `requires`, `revision`, `kind` (technical or human-approval) and a nonempty `reason` citing reviewed source material. Confirm every reference by ID against the manifest. Only mark `reviewed` true after reviewing the exact proposal. Rehearsal then injects a late failure, compares rollback, applies the addition in a locked transaction, compares the exact expected fields, restarts the isolated database, and checks replay. Save the receipt with the matching preview. The container has no dispatcher or network and is discarded. A receipt describes the disposable copy only.

Keep active or accepted work and waiting questions held. If the recorded contract is unchanged, review resumption separately. A changed contract requires explicit cancellation of that run, confirmation of its end and a fresh attempt on the same ID. Never use project Stop as a repair. For a later cutover, first review the full delta, inhibit dispatch across restart, back up and compare again. Rehearse any changed baseline anew. This tool deliberately has no live write mode. Keep starting work a separate owner action.

From the launcher checkout run `scripts/queue-evidence capture reset Caesura .local/snapshot` with a new private directory. Keep the dump, digest and JSON private. Preserve the repository independently with `git bundle create /private/path/refs.bundle --all` in the verified checkout and verify with `git bundle verify /private/path/refs.bundle`. Check accepted and basis objects separately before relying on these refs.

Run `scripts/queue-evidence rehearse .local/snapshot` for a second digest-checked restore with no network, app, host mounts or reused database. Compare two exports with `scripts/queue-evidence compare BEFORE.json AFTER.json`. Expect zero differences. Confirm the project, repository and exact original IDs independently. Never restore over live state during rehearsal.

Follow engineering_run.unit_id in inserted_at order to work_unit, then source_message_id and source_proposal_index. Join invocation.engineering_run_id by run ID for routing, outcome and usage. Compare project_event history with dependency endpoints. Current edges alone cannot establish claim-time state. The observed snapshot had 42 conversation units, zero edges and 52 runs. The first four recorded starts used Claude Planner. Two later failed Codex Implementer calls reported a non-Lockstep MCP server. No original stream was established. Keep dispatch inhibited before any cutover, take a fresh backup and review every delta.
