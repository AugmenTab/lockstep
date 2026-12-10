# R2 independent review: response

Review of `0a30c43` (PR #2, 2026-12-09). This change addresses R2-B1 through R2-B8 and part of the
carry-forward list. It keeps the architecture the review asked to keep: two QEMU VMs (development
and verifier), the credential-bearing Claude container with bridged tools, Orville/Fleece,
canonical Work Units, the cumulative development head and the current UI. The live demonstration
was not repeated, and this pass made **no model calls** (0 tokens). The R2 ledger therefore stays
at 831,874 tokens, within the 3M cumulative bound and the 1M-without-progress checkpoint.

R2 is not accepted. Do not merge and do not start R3.

## Findings and what changed

### R2-B1: repository-configured Git execution (commit 1b7e28b)

- Every trusted Git invocation runs with these settings:
  - `--no-textconv` and `--no-ext-diff`;
  - `diff.external=`, `core.pager=cat`, `core.fsmonitor=false` and `core.hooksPath=/dev/null`;
  - no repository-configured program.
- The guest's own baseline Git uses the same settings.
- Regression: `GitSupervisorTest` uses a sentinel textconv and external diff configured in the
  repository. It goes through the real Git boundary, including the diff that review renders, and
  shows that neither program runs.

### R2-B2: managed ref redirection (commit 1b7e28b)

- `branchHead` and `advanceBranch` refuse any of these as the managed ref:
  - a symbolic ref;
  - a ref that is not a commit;
  - an unexpected ref.
- The compare-and-swap does not dereference, and it fails closed.
- A foreign ref is never overwritten.
- Regressions: `GitSupervisorTest`. It covers a symbolic ref to `main`, the checked-out target, a
  blob ref, and the same-tip case. In each it checks that HEAD, the index, the files and the other
  refs are unchanged.

### R2-B3: the Planner's basis

- Every planning entry first restores the development workspace to exactly the run's basis, which
  is the cumulative accepted head.
- The Planner also gets the previous Contract and the defect evidence or feedback where there is
  one.
- Regressions in `EngineTest`:
  - `twoUnits`: the second Planner sees the first unit's accepted files.
  - `contractDefect`: the revising Planner sees neither the attempt's leftover nor the old
    Contract's protected test.
  - `adoptedWrites`: the Planner sees the adopted commit and not the owner's untracked file.

### R2-B4: role authority and verification integrity

**Accounts in each VM.** Neither account has sudo.

| Account | Who uses it | What it may do |
|---|---|---|
| `engineer` | The Implementer | The only account that owns the development workspace. |
| `check` | The Planner's and Reviewer's tool calls, and every check | Read only. |

- The Planner and Reviewer get only `read`, `list` and `search`, with no `exec`.
- The host checks every tool call against the role's tools, and the guest executor refuses a
  request whose operation is not the one the host checked.

**The verifier's workspace.**

- It is restored from the exact candidate commit and protected:
  - every file is owned by root;
  - every directory is sticky (1777).
- A check can therefore add outputs beside the candidate, but cannot change, remove or rename a
  candidate file.
- After every check, an integrity check against the baseline ends verification if anything
  changed.
- The review runs in the same verifier, on the same exact candidate.

**Artifacts.**

- Each artifact is stored under `artifacts/<run>/<sha256>`.
- It is recorded with its attempt, candidate commit and Contract revision.
- It is served only if its bytes still match the digest.

**Regressions.**

- `GuestExecTest` runs real processes and real accounts. It shows that a check cannot change,
  remove or rename the candidate but can add outputs, and that the outputs are listed. It also
  shows that a change made as root is reported, and that a reader cannot write, create or `exec`
  into the Implementer's workspace.
- `EngineTest`:
  - `twoUnits` checks the tool sets;
  - `generatedFiles` has a tampering check, and confirms the candidate is unchanged and the
    artifact is bound by its digest.

### R2-B5: binding obligations

**What a Contract holds.** It holds requirements with ids that fulfil the Work Unit's criteria
(`W1…`), and acceptance cases with a polarity. Protected tests and checks state which cases they
cover, and the scope is a list of plain paths.

**What the kernel refuses (`contractRefusal`).** The kernel refuses any Contract with one of these
defects:

- a criterion that no requirement fulfils;
- a behavior change without both a positive and a negative case and a protected test;
- a case that no check shows;
- a check that cannot fail (`true`, `|| true`, `; exit 0`, …);
- a check that uses one of the project's own check names;
- a scope that is not made of plain paths.

**The project's own checks.** The project's configured build and test commands are added as the
binding checks "project build" and "project test". The Planner cannot omit them.

**Test first.** In a fresh verifier, on the basis with the protected tests added, every check that
shows a behavior change must fail by its own verdict. Its results are recorded as attempt 0, with
the outcome `failed-first`.

**Revisions (`revisionOf`).** Every changed obligation must be named in a supersession with a
justification. Matching names prove nothing. Changes fall into three kinds:

- **Additive:** binds at once.
- **Refined:** binds, and each change is given to the Reviewer to scrutinize. Examples: wording, a
  command, a test's content, a narrower scope.
- **NeedsPerson:** waits for a person to approve it on the page. Examples: removing an
  obligation, changing a polarity, a narrower `covers`, a wider scope, a removed artifact. The
  approval is recorded with who gave it.

**Scope.** A candidate that changes a path outside the scope, other than its protected tests, is
refused.

**Regressions.**

- `EngineeringTest` covers every rule and every revision kind.
- `EngineTest` covers:
  - `contractRules`: a check that cannot fail, a check that passes before the work, and the
    configured project test binding;
  - `contractDefect`: an unjustified change refused, and a justified refinement binding;
  - `revisionApproval`: a removed obligation waits for approval, and the page approves it;
  - `retries`: a path outside the scope.

### R2-B6: settlement and quarantine

**The guest.**

- An `exec` call runs in its own process group.
- It is recorded per invocation and per sequence number, together with the process's kernel start
  time. A cancel signals only that exact process, so a number another process has taken is never
  signalled.
- Restoring a workspace first settles the role accounts: it kills every process they have and
  confirms none is left, or refuses.

**The invoker.** An invocation that was cancelled before the invoker took it writes `cancelled`
and never starts. An invocation that was running when the container stopped is recorded as `lost`.

**The Supervisor.**

- An invocation is *settled* only when two things are confirmed: the provider has ended it, and
  every process of its role in the VM has ended (or the VM was confirmed stopped). Until then it
  is *unsettled*.
- An unsettled invocation blocks every dispatch and Start in the installation. Each step retries
  it first; a sweep retries it once a minute for runs that are no longer active.
- Endings that are nonzero, uncertain or lost are never used as answers.
- An answer without reported usage is not used, and the run waits for a person.
- Usage reported after the fact is added, but only the part beyond what was already recorded.
- Nothing is dispatched once the run's allowance is used.
- `vm_stop` signals a QEMU process only if that process's command line names this VM and its disk.

**Bug fixed along the way.** The engine treated its own thread being stopped (an in-process
restart) as an "unexpected problem" and moved the run to Needs attention. Asynchronous exceptions
now propagate (`trySync`).

**Regressions.**

- `GuestExecTest` (real processes): a cancel ends the whole group; a process that left the group
  is ended by settling; a reused process number is not signalled.
- `InvokerTest` (real processes, with a harmless stand-in CLI): cancel, deadline, no late start,
  and `lost`.
- `EngineTest` covers:
  - `quarantine`: blocks other projects and Resume until the end is confirmed;
  - `attention`: unknown usage and the allowance.

### R2-B7: binding a run to what it was authorized for

**The binding.** At Start, a run records its binding:

- the repository, folder, grant and Git identity;
- whoever allowed writes;
- the effective project configuration;
- the Work Unit's title, description and acceptance;
- each prerequisite, with the run and result that delivered it.

**Where it is checked again.** In each case a mismatch ends the run, or during acceptance asks a
person:

- before every step;
- at the write boundary, together with admission and the expected head, in one transaction
  holding the folder lock and the project's row lock;
- in already-at-candidate recovery (`admitMoved`).

**Other changes.**

- `authorizeChange` refuses while the project is engaged, inside its folder-locked transaction.
- Only one execution is active in the whole installation. This applies to Start and Resume, and
  an unsettled invocation counts as active.
- VM allocations can be configured as `server.vm {cpus, memory_mib, disk_gib}`, bounded to 1–8
  CPUs, 1–16 GiB of memory and 8–256 GiB of disk. The default is 2 CPUs, 2 GiB and 16 GiB.

**Regressions.**

- `EngineTest`:
  - `bindingChanges`: the Work Unit changes during implementation, so nothing is written and the
    run fails;
  - `startRules`: two projects;
  - `quarantine`: Resume while blocked;
  - `recovery`: a changed unit before and after the branch move.
- `ConfigTest`: allocation bounds.

### R2-B8: decisions bound to the result

- Accept and Correct carry the run and the result commit that the page showed.
- Both are serialized under the project lock, and a stale decision is refused.
- Correcting a result reopens every unit accepted on top of it, directly or transitively, with a
  note.
- `engineeringMove` reads the unit again after taking the lock.
- Regressions:
  - `EngineTest` `decisions`: another result, another run, and correcting a prerequisite;
  - `throughThePages`: a stale page.

## Carry-forward

**Real interruption with synchronization points.** `Machinery.reached` is a production no-op that
tests can hold at `BeforeBranchMove` or `AfterBranchMove` inside the acceptance transaction. The
service is then really restarted, and the transaction really rolls back. `EngineTest` `recovery`
covers four cases:

- the branch moved but the move was not recorded: finished from the branch;
- the branch was not moved: moved after the restart;
- both of those with the Work Unit changed: the run fails, or a person decides, and nothing is
  recorded.

The planning interruption runs against a live invocation stand-in.

**Not done in this pass:**

- **Provider-only egress.** The provider container still has unrestricted egress (a disclosed
  deviation).
- **Audit of the provider's settings, hooks and auth volume.** Not done. Subscription-only
  operation was not re-verified in this pass.
- **Tooling readiness.** No readiness checks or refusal were added for the offline
  ARM64/Python-stdlib environment.
- **Docker refusal.** A real initial Docker refusal remains stub-only. The Docker Desktop File
  Sharing limitation is documented in `carry-forward.md`.
- **Authorization interruption.** Interruption at R1's authorization commit/publication is still
  covered by transaction-function tests only.

## Verification

See the PR comment for the exact SHA and the results of `scripts/check --integration` and the
stress suite.

### In real QEMU VMs (2026-12-09, no model calls)

Two real VMs (Ubuntu 24.04 arm64 under QEMU/HVF) were started with the current `vms.sh`. Every
guest step went over SSH as the service's `lockstep` account and used the same `sudo` forms as
`Lockstep.Effects.Vm`. The VMs were:

- the R2 development VM made on 2026-12-08, whose first-boot config had no `engineer` account;
- a fresh verifier.

Every check passed.

**Upgrading an existing development VM:**

- The VM came up with a new cloud-init instance id.
- It gained the `engineer` account.
- Its `/opt/lockstep/guest-exec` matched the repository's byte for byte (SHA-256 `5279f05f…`).

**Accounts, in both VMs:**

- Neither `engineer` nor `check` may use sudo.
- Neither can become root, and `check` cannot become `engineer`.

**The development workspace:**

- `--restore --owner engineer` gives the files to `engineer`.
- `engineer` can change and add files.
- `check` cannot change, add or remove a file.
- `--collect` returns the changes.

**Cancel and settle over SSH:**

- A call, `sleep 300 & sleep 301` run as `engineer`, was cancelled over SSH. The call answered
  `outcome: cancelled`, and both of its processes were gone.
- A process of `engineer` that was not part of the call was not signalled.
- A second cancel answered `not-running`.
- `--settle engineer check` exited 0 and left no process of either account. Before it ran, each
  account had a stray `setsid` process running.

**The protected verifier:**

- After `--restore --protect`, every candidate file is root's (644), and the workspace and its
  directories are 1777. `.git` is root's (755).
- As `check`, all of these were refused:
  - changing a top-level or nested candidate file;
  - removing or renaming a candidate file;
  - renaming a candidate directory;
  - writing into `.git`.
- `check` could add outputs, and a check run the service's way (`timeout … bash -c 'cd … && …'`)
  could run a candidate script.
- `--generated` listed exactly the outputs.
- `--intact` exited 0 after the checks. After a change made as root, it exited 5 and named the
  file.
- `--fetch` served an output and refused a path outside the workspace.
- Settling `check` left nothing running.
- The verifier saw the token it was started with.

**`vm_stop`:**

- Stopping the development VM shut it down cleanly and kept its disk.
- Stopping the verifier ended QEMU and removed its disk.
- A PID file naming an unrelated host process: the process was not signalled.
- The verifier's PID file naming the development VM's live QEMU process: the development VM kept
  running and answering over SSH.

**What was not exercised in VMs:**

- a whole run through the service;
- the reused-process-number case of `--cancel`, which is covered by `GuestExecTest` in the
  container;
- the first-boot timing of a completely new development VM (the upgraded one answered within
  about 15 s).

## Remaining limitations and unverified assumptions

1. **No full live run after these changes.** The VM side was exercised in real VMs, as described
   under Verification. No whole run went through the service and the provider. Avoiding that was
   deliberate, to make no model calls.
2. **Shadowing by new files.** A candidate can add a new file that changes how a check behaves
   (for example `conftest.py` or `sitecustomize.py`). The check cannot change protected files, and
   the Reviewer sees the new file in the diff. It is not otherwise refused.
3. **Code a check runs.** A check that runs candidate code can still do anything the `check`
   account can do in the verifier, which is discarded afterwards. Integrity is checked after each
   check, not during it.
4. **Legacy data.** Runs from before this change have no binding and cannot be resumed. Artifacts
   from before this change are listed but not offered for download.
5. **A binding change after the branch move but before it is recorded.** The run waits for a
   person, who must restore the branch.
6. **Configuration changes during a run.** Saving a project's configuration is not refused while a
   run is engaged. The run ends at its next step, or at the write boundary.
7. **Unsettled invocations.** An unsettled invocation blocks the whole installation until its end
   is confirmed. Resume retries at once; otherwise the sweep retries once a minute.
8. **Unknown usage.** An answer without usage waits for a person rather than ending the run.
9. **No automated `vm_stop` test.** Its process-identity check was verified once by hand against
   real VMs, as described under Verification. It is not in the test suites, because they cannot
   run QEMU.
10. **The Reviewer's scrutiny of refinements** is a prompt obligation. It is not a deterministic
    gate.
