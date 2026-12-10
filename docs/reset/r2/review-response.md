# R2 independent review: response

Review of `0a30c43` (PR #2, 2026-12-09). This change addresses R2-B1 through R2-B8 and the
carry-forward list. It keeps the architecture the review asked to keep: two QEMU VMs (development
and verifier), the credential-bearing Claude container with bridged tools, Orville/Fleece,
canonical Work Units, the cumulative development head and the current UI. The live demonstration
was not repeated. The only model call was one authorized live confirmation of the provider path
(a Haiku call of 2,476 tokens; `carry-forward.md` section 4).

After the re-review of `938c2de`, one small unit was run end to end through the production service
(see "Live confirmation after the re-review"). It used 44,555 tokens. The R2 ledger
(`live-usage.md`) is therefore 878,905 tokens, within the 3M cumulative bound and the
1M-without-progress checkpoint.

Do not merge and do not start R3. Accepting R2 is the owner's decision.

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
shows a behavior change must fail. It must also fail the way it states. Each such check says, in
`fails_with`, the specific text it prints while the behavior is missing (a general word such as
`error`, `failed` or `Traceback` is refused). Only a failure that prints that text is recorded as
`failed-first`. A failure for another reason, such as a missing file, a syntax error or a missing
program, is recorded as `failed-otherwise` and refused with what the checks printed. A check that
passes is recorded as `passed-first` and refused. Results are recorded as attempt 0.

**Revisions (`revisionOf`).** Every changed obligation must be named in a supersession with a
justification. Matching names prove nothing. Changes fall into three kinds:

- **Additive:** binds at once.
- **Refined:** binds only if the independent Reviewer upholds it. Examples: wording, a command, a
  test's content, the failure a check states, a narrower scope. The Reviewer is given the
  refinements by number and must rule on each one (`refinements`: number, upheld, reason). This
  gate is deterministic (`scrutinyOf`):
  - a refinement not ruled on, or ruled on without a reason, makes the review unusable, so it is
    asked again and then a person is asked;
  - a refinement it does not uphold goes to a person, even when the Reviewer accepts;
  - the changes of a revision a person approved are that person's decision, and are not put to
    the Reviewer again.
- **NeedsPerson:** waits for a person to approve it on the page. Examples: removing an
  obligation, changing a polarity, a narrower `covers`, a wider scope, a removed artifact. The
  approval is recorded with who gave it.

**Scope.** A candidate that changes a path outside the scope, other than its protected tests, is
refused.

**Regressions.**

- `EngineeringTest` covers every rule and every revision kind, a behavior check without a specific
  `fails_with`, `failsAsStated`, and `scrutinyOf`.
- `EngineTest` covers:
  - `contractRules`: a check that cannot fail, a check that passes before the work, a check that
    fails for another reason than the missing behavior, a behavior check that does not say how it
    fails, and the configured project test binding;
  - `contractDefect`: an unjustified change refused. A review that does not rule on the
    refinement is unusable, and one that does not uphold it asks a person. After Resume, an
    upheld refinement binds;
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
- While a run is engaged, its project's settings, its Work Unit and the Work Unit's prerequisites
  cannot be changed: each save is refused under the project's lock. The project's name can still
  change. The repository's identity (folder, Git directory) is checked again at the write
  boundary.
- Only one execution is active in the whole installation. This applies to Start and Resume, and
  an unsettled invocation counts as active.
- VM allocations can be configured as `server.vm {cpus, memory_mib, disk_gib}`, bounded to 1–8
  CPUs, 1–16 GiB of memory and 8–256 GiB of disk. The default is 2 CPUs, 2 GiB and 16 GiB.

**Regressions.**

- `EngineTest`:
  - `bindingChanges`: the Work Unit changes during implementation, so nothing is written and the
    run fails;
  - `guardedChanges`: while a run works, saving its settings, Work Unit or prerequisites is
    refused, and renaming is not;
  - `replacedRepository`: a clone sharing the repository's commits put in its place, before the
    write or before acceptance, is never written to;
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

## Re-review of 938c2de

The re-review kept three findings open. This is what changed for each.

### R2-B4: a trusted restore never traverses links

- **The combined tree is validated before anything is touched.** The basis frames and the
  protected tests together must form one tree. A combination is refused if it has any of these:
  - a path given twice;
  - a path that is not plain (empty, `.`, `..`, or `.git` in any letter case);
  - a path beneath another frame, such as a protected test under a file or a link of the basis.

  The service checks this first (`Lockstep.Kernel.Candidate.treeConflicts`, used by
  `commitFrames`). Test first refuses such a Contract back to the Planner, and the Implementer's
  workspace is never restored from it.
- **The guest executor checks again as root, before it settles or clears anything**
  (`conflicts`, exit 7).
- **It writes without following links.**
  - It opens the workspace with `O_NOFOLLOW`, then makes or opens each directory on the way
    through directory descriptors with `O_NOFOLLOW`.
  - It creates each file anew with `O_CREAT|O_EXCL|O_NOFOLLOW`.
  - It clears old entries by `lstat`, so a link is removed, never followed.
- **The executor and its inputs stay outside the roles' authority.**
  - Every guest step runs as `sudo -n python3 -I`, so the roles' environment and the current
    directory are never on Python's path.
  - The program is root's, at `/opt/lockstep/guest-exec`.
  - The frames come from the service on standard input.
- **Leftovers between checks.** Checks run in order, and before every check except the first,
  the root step `--clean` settles the role accounts. It then removes everything an earlier
  check left beside the candidate. It keeps only these:
  - the candidate;
  - what the Contract declares that check builds for later ones (a check's new `outputs`, plain
    paths or directories ending in `/`);
  - the artifact.

  A link is removed, never followed. The same applies to test first. A change to a check's
  outputs is a refinement: it must be justified and is put to the Reviewer.
- **Regressions:**
  - `GuestExecTest` `restoreNeverThroughLinks`:
    - a basis link `tests` to a disposable sentinel outside the workspace, plus a protected
      `tests/a.sh`, is refused;
    - so is a relative link out of the workspace, a file beneath a file, one path twice, and
      `.Git/hooks/…`;
    - in each case the workspace and the sentinel are unchanged.
  - `GuestExecTest` `cleanBetweenChecks`: declared outputs are kept, and leftovers and links
    are removed without following them.
  - `EngineTest` `treeAndLeftovers`, through the engine:
    - the linked protected test is refused before anything is restored, and the sentinel is
      unchanged;
    - a later check does not see an earlier check's undeclared file, but does see its declared
      output.
  - Unit tests: `treeConflicts`, the outputs rules and their revision.

### R2-B7/B8: the first managed-ref write and exact approval

- **Every Start, and every Resume, first asks the launcher about the folder again**
  (`askAboutFolderAgain`). It then waits for a fresh answer, up to one minute. Admission
  requires a measurement at least that new, which names the recognized repository. So the first
  write of `lockstep/development` is bound to a fresh confirmation, exactly as later writes are.
  - The folder list may not change while a run is engaged, since applying a change restarts the
    service. If another project's folder change is pending, the launcher is asked again about
    the folders it already has (`reaskCurrent`). The project being started or resumed is then
    measured afresh. The changing project is answered only about its old place, so it stays
    unshared until the run ends.
  - The full suite found that without this a Resume waited forever. `quarantine` covers it: a
    Bystander folder change is pending while the run is resumed twice.
- **Lockstep never adopts an existing branch of its name.**
  - If it has not recorded making the branch, it refuses. This holds wherever the branch points,
    including at the very commit Lockstep would start from.
  - `createBranch` refuses an existing branch even at the same commit (`branch-exists`).
- **An approval names the exact run and Contract revision the page showed.** If it does not, it
  is refused as stale and nothing is approved.
- **Regressions:**
  - `EngineTest` `firstWrite`:
    - `.git` is replaced by a clone sharing the history before the first Start. The Start is
      refused, neither repository gets a branch, and nothing reaches the model.
    - A foreign `lockstep/development` at the same tip is refused twice and left where it was,
      and no branch is recorded.
  - `EngineTest` `revisionApproval`: four stale forms are refused: none, run only, an older
      revision, and another run. The exact approval binds.
  - `GitSupervisorTest`: the same-commit branch is refused.

### R2-B6: fail-closed settlement and accounting

- **A receipt confirms an end only if it says it settled.** That means it is readable and has
  `"settled": true` (`endingConfirmed`). `EndedUnknown` and any malformed or unsettled receipt
  confirm nothing. This applies in the following places:
  - `confirmProviderEnded`;
  - `waitEnding`;
  - the live invocation loop, where such a receipt leaves the invocation unsettled and
    quarantined.
- **The invoker publishes a receipt only once every process is gone.**
  - It is the reaper of everything it starts: PID 1 in the container, or a child subreaper.
  - After the CLI ends, it kills whatever is left of the CLI's process group. It also kills any
    descendant that left for a group of its own.
  - It writes `exit.json` with `"settled": true` only when a later look finds none.
  - A process that does not end means no receipt, so the invocation stays quarantined.
  - When the invoker starts, any claimed invocation without a settled receipt is recorded as lost.
    This includes one whose receipt was unsettled or unreadable. A new container is the
    independent confirmation that its processes are gone.
- **Usage is `ReportedFinal`, `ReportedPartial` or `ReportedNone`.** The only complete report is
  the final result's.
  - Anything less marks the run's usage as unknown. This is durable (`usage_unknown`, default
    false) and survives a restart.
  - A partial report still counts what was reported.
  - A run with unknown usage dispatches nothing until a person explicitly authorizes a new
    allowance: the checkbox on Resume or Approve. A plain Resume is refused.
  - An authorization covers only what was unknown when it was given. An invocation not yet
    confirmed ended may still be spending, so every incomplete account of it marks the usage
    unknown again. That includes its confirmed end without a usage report. The next dispatch
    needs a new authorization.
  - There is no R3 accounting.
- **Regressions:**
  - `InvokerTest` `escaped`: a process left in a session of its own is gone before the receipt
    says the invocation settled.
  - `InvokerTest` `unsettledReceipts`: an unsettled or unreadable receipt from a stopped
    container is replaced as lost and never started again.
  - `EngineTest` `receiptsAreProof`, with a hand-played provider:
    - an unsettled receipt, then an unreadable one, keeps the invocation quarantined and its usage
      unknown, and dispatches nothing;
    - only a settled receipt settles it. Having reported no usage, it asks for authorization
      again, and only then is the next role dispatched.
  - `EngineTest`, for usage:
    - `attention`: unknown usage stays unknown, a plain Resume is refused, and an authorized one
      dispatches once;
    - `quarantine` and `recovery`: the same after an unsettled end and after a restart;
    - `throughThePages`: the authorization checkbox, and a refused Resume without it.
  - Unit tests: `endingConfirmed` and `Reported`.

## Carry-forward

The evidence for each item, tests and live, is in `carry-forward.md`. In brief:

- **Real-process interruption.** This uses small synchronization points, not a fault-injection
  framework:
  - the real `lockstep serve` process is killed before and after R1's authorization commits
    (FolderTest `killedBeforeCommit`, `killedAfterCommit`);
  - the service stops while an invocation really runs in the real invoker. Its process group is
    proven gone and the invocation is recorded as interrupted (EngineTest);
  - the Git CAS and recovery are interrupted before and after the branch move (EngineTest
    `recovery`).
- **Docker refusal.** The review accepted the File Sharing limitation. A real daemon refusal was
  staged in a disposable folder with the real launcher, and it is told apart from a File Sharing
  denial. FolderTest `vanishedBeforeSharing` covers the same path.
- **Provider-only egress.** The provider container has no network. Its only way out is a CONNECT
  boundary to the model provider's three hosts. This was tested (EgressTest) and shown live.
- **Settings, hooks and auth volume.** These were audited by name only and nothing unexpected was
  found. The CLI now runs `--restricted`, so no settings file, hook or plugin applies.
  Subscription-only operation was confirmed by `auth status` and by one live Haiku call through
  the boundary.
- **Offline tooling.** A readiness check runs before any model call, and a run with a missing
  program waits for a person, saying what is missing. The Planner is told the VMs' toolchains.
  `./lockstep vm-image PACKAGE...` provisions Ubuntu packages into the VMs' image, and this was
  verified in real QEMU VMs.
- **Meaningful types.** These continue Artificer's approach, stored with the same spellings, so no
  migration is needed:
  - check outcomes (`CheckOutcome`);
  - invocation outcomes (`InvocationOutcome`);
  - the provider model (`Model`, validated) and effort (`Effort`);
  - the Reviewer's rulings (`Ruling`, `Scrutiny`).

  Attempt, result and obligation identity and authorization were already typed (`RunId`,
  `CommitId`, `ObligationId`, `RunBinding`). Prose stays `Text`, and Orville/ReaderT code is
  unchanged.
- **Stress.** The retained stress suite was run; see the PR comment.

## Verification

See the PR comment for the exact SHA and the results of every `scripts/check` step and the stress
suite. `scripts/check --integration` cannot create its own Docker network on this machine, because
Docker's address pools are used up by other projects' networks, which were not touched. Its
integration step (`scripts/lib/check-step integration`) was therefore run on an existing disposable
network and PostgreSQL.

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

**The re-review's guest steps (2026-12-09, a fresh verifier, no model calls).** A fresh verifier
was started with the current `vms.sh`, and its `/opt/lockstep/guest-exec` was the repository's
byte for byte. The steps were sent over SSH with the service's `sudo -n python3 -I` form, and all
19 checks passed:

- **Refused with exit 7:**
  - a basis link `tests` to a sentinel directory outside the workspace, plus a protected
    `tests/a.sh`;
  - a relative link out of the workspace;
  - one path twice;
  - `.Git/hooks/…`.

  Each time, the workspace kept what it had, and the sentinel was unchanged with nothing added
  beside it.
- **`--clean --keep build/`:** after a check added outputs, leftovers and two links pointing
  outside, the step did the following:
  - it removed exactly the leftovers and the links;
  - it kept `build/deep/hello.out`;
  - `--generated` then listed only `build/`, and `--intact` passed;
  - the sentinel was unchanged;
  - a kept path `../outside` was refused (exit 64).

### Live confirmation after the re-review (2026-12-10)

One small unit ran end to end on the disposable R2 installation (`LOCKSTEP_INSTANCE=r2`, port
4381). It used the production service, the updated QEMU development VM and verifier, and the real
restricted Claude provider on the owner's subscription. A real headless browser
(`test/browser/cdp.py`) drove the service's own pages; no test fixture was involved.

- **A new disposable project:** "R2 re-review greeting", created by Lockstep in
  `~/lockstep-demo/r2-20261210-rereview` (basis `eff4a617`).
- **The unit:** "Greeting script". `greet.sh` prints `Hello, NAME!`, or `Hello, world!` when given
  no name.
- **Start:** the page's Start button started the run. It required a fresh folder measurement first
  (R2-B7).
- **Planner:** two invocations. The Contract (revision 1) protects `tests/test_greet.sh` and binds
  its acceptance cases A1–A3.
- **Test first:** in a clean verifier, the check failed before the work (exit 1).
- **Implementer:** attempt 1 produced `greet.sh` only, within scope.
- **Verifier:** the independent check passed on the candidate (exit 0), and no generated files
  were left.
- **Reviewer:** approved, and said the protected test is the Contract's text.
- **Cumulative ref acceptance:** the run was technically accepted. Result revision
  `04b446f0dece29792ed0de7529c0d5e03eb96735` is on `lockstep/development`. The project's `main` and
  its working tree were left as Lockstep created them: the repository panel shows `eff4a617`, with
  no uncommitted changes.
- **Human result review:** "Accept: move to Done" on the Review & delivery page posted exactly
  this run and result. The unit is Done.
- **Usage:** 44,555 tokens (Planner 12,732 + 13,150; Implementer 11,623; Reviewer 7,050), every
  invocation reporting its final usage.
- **Screenshots:** `screenshots/21-rereview-planning.png`, `22-rereview-evidence.png` and
  `23-rereview-done.png`.

**What was not exercised in VMs:**

- the reused-process-number case of `--cancel`, which is covered by `GuestExecTest` in the
  container;
- the first-boot timing of a completely new development VM (the upgraded one answered within
  about 15 s).

## Remaining limitations and unverified assumptions

1. **One small live unit after these changes.** The happy path ran through the service, the VMs
   and the provider (see "Live confirmation after the re-review"). The failure paths were not run
   live: quarantine, unknown usage, refused trees and a stale approval. Integration tests and the
   real-VM guest checks cover them.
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
6. **Unsettled invocations.** An unsettled invocation blocks the whole installation until its end
   is confirmed. Resume retries at once; otherwise the sweep retries once a minute.
7. **Unknown usage.** An answer without its final usage waits for a person rather than ending the
   run. Only that person's explicit authorization lets the run spend again, and what was not
   reported is not estimated.
8. **No automated `vm_stop` or `vm-image` test.** Both were verified by hand against real VMs, as
   described under Verification and in `carry-forward.md`. They are not in the test suites, because
   the suites cannot run QEMU.
9. **What a refinement's ruling is worth.** The gate guarantees that the independent Reviewer
   ruled on every refinement, with a reason, and that a rejection reaches a person. Whether a
   ruling to uphold is right is the Reviewer's judgement.
10. **`fails_with` is text.** A check passes the test-first rule when it fails printing the text it
    states. A check written to print that text while failing for another reason would pass the
    rule. The Reviewer sees the test-first output.
11. **Readiness looks at command names.** `commandPrograms` reads the first word of each part of
    the build and test commands. A program started indirectly, such as by a script or `make`, is
    not seen until the command runs. The Planner is told what the VMs have.
12. **Egress by host name.** The boundary allows the model provider's three hosts by name and port.
    It does not inspect TLS, so it trusts DNS resolution on the Docker host. A new host the CLI
    needs, such as for telemetry or updates, is refused. This is the intent, but it can make a
    future CLI version fail until the list is changed.
13. **`--restricted` depends on the CLI.** That the CLI reads no settings file under `--restricted`
    is its documented behavior, observed through the audit and the live call. It is not
    independently enforced: the sign-in volume is still writable by the provider container.
