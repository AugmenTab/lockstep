# Phase B provider verification

## What happened

Two earlier Caesura Implementer invocations stored a refusal naming MCP server `codex`. Their event envelopes were unavailable. The tool name, arguments, cause and exact chronology of those calls remain unknown. No original queue, auth volume or live provider is required to repeat the tests below.

## Pinned CLI on an isolated transport

Run `scripts/check-codex` with the pinned `lockstep-provider:r5` image already present. The tested image ID was `sha256:6f56ff51249300a92c572d9601b41b22f93b76132c77db3544b977e96e0c0c94`. The script mounts the checked-out invoker and bridge read-only, runs unprivileged with no external network and supplies an empty ephemeral auth directory. The test is the process supervisor inside this container. Do not run its Python file directly on the host.

The actual Codex 0.177.4 executable ran against a local deterministic Responses fixture. It used `gpt-6.3-astra` in the request, with a strict fixture output schema. The fixture adds its loopback transport only after generating the production command. No exchange request can set that transport. The request advertised `mcp__lockstep` in an `additional_tools` input. The CLI also exposed built-in MCP resource helpers even though only the Lockstep server was configured.

All cases below are synthetic invocation names, each on attempt 1.

| Invocation | Observation |
| --- | --- |
| `offline-Planner-ok` | Read, list and search completed on server `lockstep`. |
| `offline-Implementer-ok` | Read, list, search, write, edit and exec completed on `lockstep`. |
| `offline-Reviewer-operation-error` | Each of the three read tools returned an MCP error result. Codex emitted failed status with a result and continued to turn completion. |
| `offline-Implementer-foreign` | A fixture call to the built-in `list_mcp_resources` produced `mcp_tool_call` on `codex`. No Lockstep request arrived. The invoker stopped or rejected the turn and confirmed settlement. |
| `offline-Planner-startup` | Missing channel directories prevented required server initialization before any tool event. The invoker settled a distinct integration failure. |

Call the named operations directly. Resource discovery is unnecessary and prohibited. The adapter starts the required stdio server eagerly, pins its enabled operations, names the permitted namespace in developer instructions and checks the stream independently. A prompt cannot grant authority. The CLI can still emit a forbidden call. The test uses a file responder for operation outputs and checks their return as function-call outputs.

## Service and storage checks

Run `python3 test/provider_stream.py`, `python3 test/queue_evidence.py --database` and `scripts/check --integration`. Use the normal disposable test environment.

* The integration suite uses the real service, database, role requests and schemas, invoker, stdio bridge, commit reader and guest executor. A scripted CLI drives the service exchange. Test directories and separate guest accounts stand in for launched VMs. The Implementer writes, edits and reads back a marker through guest exec. Read-only clients submit a forged exec directly to the service to exercise its independent rejection.
* The migration test uses the queue fixture's work and history with real Orville relations. The exporter rehearsal also tests backup, isolated restore, explicit nullable additions and detection of disallowed changes. Before a real rollout follow [queue recovery](queue-recovery.md), keep dispatch inhibited and compare the complete export. Only the nullable Engineer defaults and provider incident columns are expected from B. Keep the paired pre-upgrade backup and application revision for rollback.
* The scheduler and incident publisher serialize on the installation limits row. Invocation admission locks the configured and selected accounts in stable order. Recovery requires the displayed hold generation, unchanged closed auth generation, confirmed status and an offline configuration and stdio check. It never renews an allowance, retries an invocation or changes Engineer intent. Inspect unknown usage before any manual retry.
* Chromium uses native login and status stand-ins. The clipboard is controlled by the test. No person signs in. Keep device codes, credentials, raw events, tool data and prompts out of reports.

## Remaining boundary

These tests cannot identify the original tool, establish model choice of the correct namespace or establish an authenticated round trip through a launched VM. If separately authorized, use one bounded subscription-only Codex Planner invocation on a disposable project with a known marker, no fallback and no retries. Require one direct Lockstep read, a schema-valid answer, reported usage and confirmed settlement. Stop on a sign-in mismatch, unavailable subscription, unauthorized tool or missing receipt. Retain only invocation and attempt IDs, image and CLI version, role, model, allowed operations, event kind, server, tool, status and settlement. This probe would cover the read path only. No such call is part of this review.
