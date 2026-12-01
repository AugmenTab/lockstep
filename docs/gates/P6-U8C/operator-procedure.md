# Update 8C — the owner's installation and qualification procedure

This procedure needs the owner's authorization first (`decision-packet.md`). Nothing in it runs without the owner
typing it.

## Before you start

- You have decided to approve D6-SEC v4.2 and accept the residuals in `decision-packet.md`.
- The checkout is on `phase-6` at the reviewed commit, and clean (`git status` prints nothing). The tool refuses
  otherwise.
- One container of yours is running, for example `personal-site-preview-1`. D-11 V18 checks an owner container's
  networking. The tool refuses to start without one, rather than end BLOCKED. Name a specific one with
  `--owner-container NAME`.
- Nothing you need is running in Lockstep: the tool stops Lockstep (the control pane, its helper and the service) the
  ordinary way. Your own Lima VMs, containers and Brigid capsules are not touched. The installer refuses if it finds
  unexpected host state.
- Allow about 1.5–2 hours. D-11 provisions and destroys disposable capsules, runs a scripted engineering task in them
  (V21), and runs the authorized policy-loss fault on those disposable capsules only.

## 1. One command: install and qualify

```sh
scripts/capsule/d6-sec-qualify start
```

To see the plan first without running anything: `scripts/capsule/d6-sec-qualify start --plan`.

**Authentication.**
- You will see the **ordinary macOS sudo password prompt several times**, typically 3–6:
  - once for the installation;
  - once in D-11's first stage, after it deliberately forgets the timestamp (`sudo -k`) to prove that the boundary
    rule needs no password;
  - again in later D-11 stages whenever sudo's timestamp has expired (capsule provisioning takes longer than its
    5 minutes).
- Nothing keeps sudo alive in the background. Earlier documents promised exactly one prompt; that was wrong.

**One question block.** At step 7 you are asked two questions, each answered with `y` or `n`:
1. V16: your other VMs and containers reach each other and this Mac exactly as before (your own check list).
2. V0d: `sudo -V`, run as root, shows that `SSH_AUTH_SOCK` is not kept for the runtime's command.

**At the end it prints exactly one `NEXT:` line**, chosen from the actual result:

| Result | NEXT says |
|---|---|
| everything before the reboot passed | reboot, then `scripts/capsule/d6-sec-qualify resume <ID>` |
| the preparation or installation stopped | what was (not) changed, and that **no reboot** is needed |
| D-11 failed or was incomplete | **do not reboot to continue**; the qualification failed; the evidence directory |
| recovery required (exit 2) | the exact recovery command; do not reboot for qualification |

The qualification's ID (`q-…`) and its record are in `.local/evals/phase-06-u8c/<ID>/`, and
`scripts/capsule/d6-sec-qualify status` shows them.

**What "everything before the reboot passed" means (amendment F-U8C-1).** The attended D-11 is checked against the
mandatory inventory `scripts/lib/d11-inventory.tsv`:
- every criterion and subcriterion must have a valid line;
- no line may be unknown, malformed or contradictory;
- D-11's own exit status (1) and terminal verdict (`INCOMPLETE`, counting only the four settled MANUAL lines) must
  match its results.

Missing evidence fails the run.

**Operational state (amendment F-U8C-2).** D-11's helper state, which holds its channel keys and the runner key, and
the V3c control capsule's state go to `.local/qualification-state/<ID>/` (0700). They never go under the evidence
directory, and `resume` needs them after the reboot. Remove that directory yourself only after the qualification is
final.

**Disposable capsules only (amendment §4).** The first unattended qualification runs only in disposable capsules:
V21's product admission refuses a capsule whose record is not `disposable yes`. Persistent guest execution before
admission (R7) stays a tracked limitation and is not resolved by this qualification.

## 2. The reboot

Only when NEXT says so: save your work, reboot the Mac, and log in.

## 3. One command: resume and finish

```sh
scripts/capsule/d6-sec-qualify resume
```

With no ID, it uses the one recorded as current. It printed the ID; you can also pass it explicitly.

It refuses unless all of these hold:
- this record awaits its reboot;
- the boot session really changed;
- the revision, the package and every installed component are the recorded ones.

It then runs the post-reboot checks: the enforcement, the attestation, the ruleset, lo0, the release, the sudoers
file, and a disposable capsule's operability and guest networking. It writes the final combined verdict and the matrix
(`final-matrix.tsv`), and seals the evidence. It asks for sudo once.

The final verdict is decided again from the evidence, not from the stage. It is PASS only if all of these hold:
- the attended results are still the complete pre-reboot disposition, with their recorded exit and verdict;
- both of your observations are `observed`;
- the boot session changed;
- the post-reboot results are the complete V10 disposition (all 11 checks, exit 0, `VERDICT PASS`);
- every seal verifies.

## 4. The return archive (credential-safe)

`resume` makes it itself after the final seal and prints its path. To make it (again) at any time, for example after
a run that stopped before the reboot:

```sh
scripts/capsule/d6-sec-qualify export            # the current qualification; or: export <ID>
```

**Result.** `.local/evals/phase-06-u8c/exports/<ID>-evidence.tar.gz` (0600), with its unpacked view beside it.

**What goes in.** An allowlist:
- the record, the lifecycle's logs and the identity files;
- the evidence trees `prepare/`, `install/`, `d11/` and `post-reboot/`, regular files only.

**What stays out.**
- Links, key files and helper or Lima state. Files named like credentials (`*.key`, `id_*`, `*token*`, `*secret*`,
  `*credential*`, `*.pem` and similar).
- Any file whose content holds a private-key block, a provider token, or the literal value of one of this
  qualification's own keys.
- Anything outside the allowlist.

**What it contains besides the evidence.**
- `EXPORT-README.txt`: the stage, the final verdict, the revision and package, and whether the qualification's seals
  verify inside the export.
- `EXPORT-MANIFEST`: the SHA-256 of every exported file.
- `EXPORT-EXCLUDED.txt`: the path and reason of each excluded file, never its content.

**Send this archive, not the qualification directory.** The export changes nothing under the qualification or its
operational state.

**Exit codes:**
- `resume`: 0 PASS, 1 FAIL, 65 refused (with the reason);
- `start`: 0 ready for the reboot, 1 FAIL, 2 recovery required, 3 INCOMPLETE (an owner observation), 65 refused.

## 5. Update 9: the noninteractive mode (when you are away)

```sh
scripts/capsule/d6-sec-qualify start --noninteractive --no-reboot    # optional first: add --plan
```

- **No prompts.** Standard input is closed and no terminal is opened. sudo is only ever `sudo -n`: without an
  authorization that needs no password, every privileged stage is **BLOCKED** at once and recorded. It is never
  prompted. No password is asked, stored or entered, and nothing keeps sudo alive.
- **What always runs:**
  - a read-only host baseline (`baseline/`): your containers, VMs, listeners, InternetSharing, the Application
    Firewall, connectivity, resources, and pf with root;
  - the build and the preparation;
  - the final host state against the baseline (`host-final/`; `observations/v16.txt`);
  - the automated V0d evidence (`observations/v0d.txt`);
  - the scenario matrix (`scenario-matrix.tsv`: every inventory row, whatever ran);
  - `summary.txt` and the export.
- **What runs only with root that cannot lapse:** the installation, D-11 and the same-boot V10 (`same-boot/`, id
  `V10S`). The same-boot V10 never satisfies the reboot requirement.
  - "Root that cannot lapse" means a sudoers rule that needs no password. It is proven with `sudo -n -k`, which
    ignores a cached sudo timestamp and never refreshes it.
  - It must cover the restoration's own commands too: `launchctl`, `lockstep-pf-enforce` and `pfctl`, checked in
    their read-only forms and as listed permissions.
  - Without it, those stages are BLOCKED before any change. D-11 re-proves it at its fault gate, and otherwise its
    fault scenarios are NOT_RUN and deferred.
  - This Mac's `(ALL) ALL` is not such a rule. Granting one is the owner's decision, never this tool's. Note that
    `(ALL) NOPASSWD: ALL` would also let sudo run the repository runtime as the boundary user, so D-11's V0c
    negative tests would fail; only a root-only rule fits.
  - Running Lockstep work, or the boundary user's workloads, are preserved, and those stages are deferred.
- **Never done:** a reboot, or an answer to your two observations. They stay `DEFERRED-owner-observation`, and V10
  stays `DEFERRED-actual-reboot`.
- **Exit codes:**
  - 3: every available automated check passed. The disposition is **ALL AVAILABLE AUTOMATED CHECKS PASSED — FINAL
    QUALIFICATION PENDING**, at stage `pending-owner`.
  - 4: blocked.
  - 1: failed.
  - 2: recovery required.
  - Never 0: this mode never finishes a qualification.

After a `pending-owner` result, in the same boot session:

```sh
scripts/capsule/d6-sec-qualify observe <ID>    # your two observations, shown beside their automated evidence
# reboot when convenient, log in
scripts/capsule/d6-sec-qualify resume <ID>     # unchanged: post-reboot V10, the final verdict, the archive
```

A `blocked` record is closed. A new `start` (attended or noninteractive) may follow without `abandon`.

**F-U9-1.** After any capsule activity, launchd leaves three agents running as `_lockstep_capsule`:
`/usr/sbin/distnoted agent`, `/usr/libexec/lsd` and `/usr/sbin/cfprefsd agent`. The installer's own smoke test starts
them. They are not capsules, and the "boundary user runs anything" refusal no longer counts these exact three. Any other
process of that user still refuses.

## 6. Update 9A/9B: the boundary user's macOS agents, and reinstalling

**The verified agents.** launchd starts Apple's per-user agents for `_lockstep_capsule`. Exactly four are recognised:
- `/usr/sbin/distnoted agent`;
- `/usr/libexec/lsd`;
- `/usr/sbin/cfprefsd agent`;
- `/usr/libexec/secd` (Update 9B).

Each is recognised only when its arguments match **and** the running process passes `codesign --verify -R='anchor apple and identifier "com.apple.<name>"'`.

The rules for these agents:
- **They need no action.** They never block `start` or D-11, and you need not clear them for a qualification.
- **Anything else refuses.** A process that is not one of the four, cannot be verified, or cannot be listed still refuses `start` and defers D-11's policy-loss fault.
- **Nothing broader is exempt.** There is no "any Apple-signed binary" exception, and the classification grants no authority.

**Reinstalling (F-U9A-1).** The packaged installer (`scripts/capsule/d6-sec-update8b-install`, frozen) refuses if
**any** process of `_lockstep_capsule` runs, the verified agents included. This matters only for a new installation,
for example after a rollback. When v4.2 of this package is already installed, `start` recognises it and skips the
installation.

Before the installation, `start` checks the boundary user's processes:
- **Nothing runs:** the installation proceeds.
- **Only verified agents run:** `start` stops with `sudo launchctl bootout user/<uid>` as the documented precondition. You run it yourself, attended:
  ```sh
  ps -ww -U _lockstep_capsule -o pid=,args=   # confirm: only the verified agents, no capsule, no runtime
  sudo launchctl bootout user/401             # removes only the boundary user's launchd session
  ps -U _lockstep_capsule -o pid=             # must print nothing
  scripts/capsule/d6-sec-qualify start
  ```
- **Anything else runs:** stop that workload yourself. It is never cleared automatically, and `bootout` is not the remedy.

**How the installation's outcome is reported (F-U9A-3).** The outcome comes from the installer's own evidence (its
evidence directory and its log) together with its exit status, never from the exit status alone. The exits below are
those of the attended `start`. In the noninteractive mode, "not run" and "refused" are BLOCKED (exit 4), and the
others keep their exits.

The installer makes its evidence directory before any change, but publishes its log only when it finishes. So a run
that has its evidence directory but no log (a kill, a deadline) is **uncertain**, never "nothing changed".

| Outcome | What it means | Exit |
|---|---|---|
| not run | there is no installer evidence directory, and either sudo could not run the installer (no terminal, authentication refused: run `start` from a genuine terminal, not Claude Code's `!` prefix) or the installer refused at its own early checks (its message is shown). Nothing was changed | 65 |
| refused | the installer's precondition refused; nothing was changed | 65 |
| failed (unchanged) | the installer stopped before any change | 1 |
| failed (restored) | the installer reverted to Update 8 and verified it | 1 |
| recovery required | the revert did not verify | 2 |
| uncertain | the status and the evidence disagree, or a kill or deadline, or an evidence directory without a log (the installer may still be running). Check `sudo /usr/local/libexec/lockstep-pf-enforce --check` first, then `abandon` | 2 |

## 7. Update 9C: what the next run collects, and what it tells you

**The command is unchanged:** `scripts/capsule/d6-sec-qualify start`, in a real terminal. v4.2 stays installed and is
recognised; nothing is reinstalled. It stops before any reboot unless everything before the reboot passed.

**No separate commands.** Everything below is collected inside the same run, with the sudo timestamp D-11 already uses:
- **The enforcement daemon's own log** for stages 6–7 (`d11/work/stage7-enforce-log.txt`, only the daemon's line
  format). You are no longer asked to run `sudo tail` yourself.
- **What touched pf** in the same interval: macOS's unified log, filtered to `pfd`, InternetSharing's pf requests and
  launchd's lines for Lockstep's two daemons (`d11/work/stage7-pf-events.log`). In the first execution this log showed
  InternetSharing asking `pfd` to refresh pf one second after V21's Docker network was removed, nine seconds before
  the deliberate loss began.
- **Every observation of the policy-loss experiment** (`d11/work/v11-observations`): the boundary before the fault,
  the flush's exit status, the child's rules and lo0's state as pf showed them, each attestation, root's snapshots at
  detection, and the restoration.
- **The V3c control capsule's own diagnostics**, kept before it is destroyed (`d11/work/v3c-diagnostics/`).
- **The V19 listener table** (`d11/work/v19-listeners`; the raw `v19-netstat` stays local, it is not exported).

**Where the control capsule's state lives.** V3c's unconfined control capsule needs Lima's socket paths under macOS's
104-byte limit. Its state is a private directory `~/.lockstep-q/XXXXXX` (0700), made for this qualification and
removed after D-11; `abandon` removes it too (or names the control capsule if one remains). It is never in the
evidence or the export.

**The policy-loss stage (V11, V12, V12c).** Before the deliberate loss, D-11 waits (at most about 75 s) until the
boundary is in force three ways at once and the Supervisor admits; it never starts the fault from a state that is
already lost. If lo0 is skipped by something else while the child is flushed, both `anchor-absent` and
`interface-skipped` are valid refusals (the Planner's decision); the specific anchor-loss check is then made by a
controlled step: lo0 is un-skipped with the daemon's own options method while the child stays empty, and
`anchor-absent` is required.

**What the NEXT line says when a run fails.** It now names what the results show instead of always "a new package":
- an exposure (an open path, a delivered probe, an admission during the loss) or a policy-identity failure: a possible
  runtime or firewall defect, for a separate decision; never an automatic rollback;
- other FAILs: a diagnosis (a harness defect needs a new revision; the installed package stays);
- BLOCKED or NOT_RUN: a missing prerequisite;
- INCONCLUSIVE: incomplete evidence;
- RECOVERY REQUIRED: recover first.

## If something goes wrong

- **Interrupted** (Ctrl-C, terminal closed):
  - D-11 puts its own fault back on exit and **stops** its capsules; it does not destroy them on an interruption.
    Watch for a `RECOVERY REQUIRED` line.
  - Then run `scripts/capsule/d6-sec-qualify abandon <ID>`. It shows the enforcement check and every remaining
    disposable capsule (process or record), with the command that destroys it. Destroy them, and a new `start`
    becomes possible.
  - For the evidence of any stopped, failed or abandoned run: `scripts/capsule/d6-sec-qualify export <ID>`.
- **Recovery required** (exit 2, from the installer or D-11): the record stays unfinished (`recovery-required`) until
  you have run the recovery command and then `abandon`. A new `start` refuses until then. It also refuses while the
  installer's `UNFINISHED` marker exists.
- **A v4.2 from another package is installed** (for example after a fix and a new commit): `start` refuses and says
  how to restore the Update 8 installation first. It never qualifies the old package under the new revision.
- **The boundary user runs anything** (one of your boundary capsules): `start` refuses before the installation and
  again before D-11. Only D-11's disposable capsules are ever under its policy-loss fault.
- **Full rollback to before Update 8:** `sudo scripts/capsule/d6-sec-rollback` (unchanged).
- **The installer's own revert failed** (exit 2): follow the line it printed in `<ID>/install/install.log`.
