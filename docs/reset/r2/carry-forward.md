# R1 carry-forward evidence (R2)

Live checks below ran on the disposable R2 installation (`LOCKSTEP_INSTANCE=r2`, port 4381), never
on the owner's R1 installation. The only model call was the confirmation in section 4: one Haiku
call of 2,476 tokens on the owner's subscription.

## 1. Docker refusal and symlink retarget

**Tests** (FolderTest, against the real launcher):

- `refusedThenRetargeted`: a directory Docker refused stays bound to its grant. A link retargeted
  before Try again is refused, and the folder is never mounted.
- `vanishedBeforeSharing`: the launcher is held at a synchronization point (`before-share`, step
  5), and the folder is removed. The Docker stand-in then answers with the real daemon's text
  (`invalid mount config for type "bind": bind source path does not exist`). The folder is refused
  with "Docker refused to share this folder … This is not a Docker Desktop sharing setting". The
  other folders are retried and still mounted.
- `retargetedLink`, `vanishedFolder`, `replacementRepository`, `homeAlias`, `projectAlias`.

**How the launcher tells the two refusals apart.**

- "mounts denied" or "not shared from the host" is Docker Desktop's File Sharing. The launcher
  advises changing that setting.
- Anything else is Docker's own refusal. The launcher reports it verbatim, without the "Run
  'docker run --help'" line, and says it is not a sharing setting.
- Only the folders whose source path Docker names are refused.

**Live, real daemon refusal (2026-12-09).** This used real Docker, the real launcher and a
disposable folder under `~/lockstep-demo/r2-refusal-20261209`:

1. A project was created in `.../vanish`, and the launcher was held at `before-share`.
2. The folder was removed.
3. The launcher was released.

`mounts.status`:

```
error  .../r2-refusal-20261209/vanish  Docker refused to share this folder: docker: Error response
from daemon: invalid mount config for type "bind": bind source path does not exist: .../vanish
This is not a Docker Desktop sharing setting: fix what Docker names (a folder that was moved or
removed, say), then choose Try again.
```

The service was running again, mounting the existing Tally folder alongside its own state.

**Accepted limitation (from the review).** A File Sharing denial itself was not staged live,
because that needs Docker Desktop's settings changed. It is covered by the launcher's
classification and the stubbed `refusedThenRetargeted`.

**Symlink retarget, live (2026-12-09, earlier pass):**

1. In `~/lockstep-demo/r2-20261208-links/{a,b}`, the link `proj -> a` was set up, and the project
   was created through the link (commit 1df9cd82).
2. The link was retargeted to `b` and the installation restarted. `mounts.status` said "The folder
   is no longer the one you authorized…", and the folder was not mounted at all.
3. The link was restored and Try again chosen. The folder was mounted again with the device:inode
   it was bound to, and the repository was ready (1df9cd82).

## 2. Interruption

All of these regressions use real processes, with small synchronization points instead of a
fault-injection framework.

**R1's authorization commit (FolderTest).**

- `Lockstep.Effects.Sync` holds the real `lockstep serve` process at a point while
  `LOCKSTEP_SYNC/NAME.hold` exists. A project is being created through the page when the test
  SIGKILLs the process and starts it again; the killed process never answers.
- `killedBeforeCommit` holds at `authorization-open`, inside the transaction. After the restart,
  no project exists, the launcher is asked for no new folder, and the folder is never created.
- `killedAfterCommit` holds at `authorization-committed`, after the commit and before the folders
  are published. The restarted service publishes the folder from the committed records. The
  project exists exactly once and is set up, with a Git repository in its folder.

**A live runtime invocation (EngineTest).**

- In `the service stops while an invocation really runs`, the real invoker runs a stand-in CLI that
  starts `sleep 300 & sleep 301`.
- The service is restarted while that invocation runs. The invocation is then cancelled through the
  provider: `exit.json` says `cancelled`, and the whole process group is gone (signal 0 fails).
- It is recorded as interrupted and settled, and the run waits for a person at Planning.

**Git CAS and recovery (EngineTest `recovery`).**

- `Machinery.reached` holds the acceptance transaction before or after the branch move. The
  service is really restarted, and the transaction really rolls back.
- Both orders are finished from the branch.
- With the Work Unit changed, the run fails, or a person decides; nothing is recorded.

**Live (earlier pass).** Run 1 was stopped with `./lockstep stop` while in Planning. After a start,
the page said "Lockstep stopped while this run was in Planning. Nothing was accepted. Resume to
continue from there." Resume took it to Technically accepted.

## 3. Provider-only egress

**The design.**

- The provider container runs with `--network none`. It has only a loopback interface and resolves
  nothing.
- Its one way out is a Unix socket on a read-only volume. That socket is served by
  `lockstep-<instance>-egress`, a separate container running `runtime/provider/egress`, a Python
  stdlib CONNECT proxy.
- The proxy accepts only `CONNECT` to exactly `api.anthropic.com:443`, `platform.claude.com:443`
  and `claude.ai:443`. It answers everything else with 403 or 405, and logs every decision.
- The invoker relays `127.0.0.1:3128` to the socket, and the CLI uses it as `HTTPS_PROXY`.
- Both containers run as non-root users, with `--cap-drop ALL`, a read-only root and
  `no-new-privileges`.
- No Docker network had to be made. Docker's address pools on this machine are exhausted by other
  projects' networks, and none of those were touched.

**Tests.** `EgressTest` runs the real relay and boundary over real sockets. An allowed target is
reached, and any other host, port or method is refused. `InvokerTest` still passes.

**Live (2026-12-09), from inside the provider container:**

| Target | Result |
|---|---|
| direct `1.1.1.1` | Network is unreachable |
| direct `api.anthropic.com`, `registry.npmjs.org` | name resolution fails |
| through the boundary: `api.anthropic.com` | reached (HTTP 404) |
| through the boundary: `platform.claude.com`, `claude.ai` | reached (HTTP 403) |
| through the boundary: `example.com`, `registry.npmjs.org`, `www.anthropic.com`, `statsig.anthropic.com` | refused by the boundary (403) |

## 4. Provider settings, hooks, auth volume; subscription only

**The audit (names only; no secret or account detail was printed or stored).**

- The provider's environment has only `LOCKSTEP_EGRESS_SOCKET`, `PATH`, `LANG` and `TZ`. No
  variable names an API key, an auth token or `ANTHROPIC`.
- Its mounts are the sign-in volume (`/auth`), the read-only egress volume and the exchange.
- The sign-in volume holds `.claude.json`, `.credentials.json`, `.last-cleanup`, `backups/`,
  `plugins/store` (only Claude Code's built-in `agents-md` plugin record), and empty `sessions/`
  and `shell-snapshots/`.
- There is no `settings.json` and no `settings.local.json`, so no hooks, `env` or `apiKeyHelper`.
- `.claude.json` has no `primaryApiKey`, no `customApiKeyResponses` and no `mcpServers`.
- `.credentials.json` holds only `claudeAiOauth`, with subscription type `max` and the scopes
  Claude Code uses.
- There are no managed settings.

**What the CLI reads, whatever the volume holds.** The invoker now runs the CLI with `--restricted`:

- no user, project or local settings file, so a hook, `env`, `apiKeyHelper` or plugin added there
  later does not apply;
- `--strict-mcp-config` with only Lockstep's bridge;
- `--tools ""`, with no built-in tool.

The sign-in is not a setting and still works.

**Subscription only.**

- `claude auth status` in the provider says: logged in, `authMethod: claude.ai`,
  `apiProvider: firstParty`, subscription `max`. It contacted only `platform.claude.com`.
- The owner's account was not signed out.

**Live confirmation.** This was the one model call. The installed invoker path ran with
`--restricted`, through the boundary:

- one Haiku call answered "OK" with `is_error: false`;
- usage was 2 input, 4 output and 2,470 cache-creation tokens, 2,476 in all;
- the boundary's log shows only `api.anthropic.com:443` and `platform.claude.com:443` for it.

## 5. Offline tooling readiness

**The VMs.** They have no network, and only their image's programs. The pinned Ubuntu 24.04
arm64 cloud image has Python 3, Git and Bash; which of the usual toolchains it has is measured in
the VM at each planning step, not assumed.

**Readiness, before any model call.**

- Before planning, the Supervisor asks the project's development VM (`guest-exec --which`, on the
  role accounts' search path) for every program the project's build and test commands start
  (`commandPrograms`).
- If any is missing, the run waits for a person before any model call. The message names the
  missing programs and how to provide them.
- The Planner is told which of the usual toolchains the VMs have and do not have, and that they
  have no network.
- Regression: EngineTest `a project whose commands run a program its VM lacks…`. A
  `flutter test` project waits with no invocation, and a `python3` project is planned and
  accepted. `EngineeringTest` covers `commandPrograms`.

**Provisioning: `./lockstep vm-image PACKAGE...`.**

- Lockstep must be stopped first, and no VM may run.
- It boots the pinned image once, with a network: the only time a Lockstep VM has one. It installs
  exactly the named Ubuntu packages and checks each one is installed (`dpkg -s`).
- It cleans the image for a first boot, and records it with its SHA-256 and packages.
- VMs then start from it. A development VM's disk is made again when the image changes, keyed by
  path and digest. A provisioned image that does not match its recorded digest is refused.
- `./lockstep vm-image --pinned` goes back to the pinned image.
- This is not a package-management platform. It installs no Flutter SDK (not an apt package), and
  nothing is installed during a run.

**Live (2026-12-09), in real QEMU VMs on the R2 installation:**

- `./lockstep vm-image nodejs` succeeded.
- A development VM started from the provisioned image (recorded backing:
  `provisioned.img 199774…`):
  - `guest-exec --which node python3 flutter` gave `/usr/bin/node`, `/usr/bin/python3` and
    nothing for flutter;
  - as `check`, `node --version` gave v18.19.1;
  - a TCP connection to 1.1.1.1 gave "Network is unreachable".
- `./lockstep vm-image --pinned` then put the installation back on the pinned image.
- A first attempt found a real defect: the provisioning disk was 20 GiB, so cloud-init grew the
  root partition past the end of a smaller VM disk, and the VM could not find its root. The
  provisioning disk is now 8 GiB, the smallest disk a VM may have.

## 6. New-repository identity window

Fixed in f3a0f0c (FolderTest `substitutedBeforeConfirmation`, `unrelatedUnborn`,
`unrelatedDetached`).
