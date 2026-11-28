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

**Exit codes:**
- `resume`: 0 PASS, 1 FAIL, 65 refused (with the reason);
- `start`: 0 ready for the reboot, 1 FAIL, 2 recovery required, 3 INCOMPLETE (an owner observation), 65 refused.

## If something goes wrong

- **Interrupted** (Ctrl-C, terminal closed):
  - D-11 puts its own fault back on exit and **stops** its capsules; it does not destroy them on an interruption.
    Watch for a `RECOVERY REQUIRED` line.
  - Then run `scripts/capsule/d6-sec-qualify abandon <ID>`. It shows the enforcement check and every remaining
    disposable capsule (process or record), with the command that destroys it. Destroy them, and a new `start`
    becomes possible.
- **Recovery required** (exit 2, from the installer or D-11): the record stays unfinished (`recovery-required`) until
  you have run the recovery command and then `abandon`. A new `start` refuses until then. It also refuses while the
  installer's `UNFINISHED` marker exists.
- **A v4.2 from another package is installed** (for example after a fix and a new commit): `start` refuses and says
  how to restore the Update 8 installation first. It never qualifies the old package under the new revision.
- **The boundary user runs anything** (one of your boundary capsules): `start` refuses before the installation and
  again before D-11. Only D-11's disposable capsules are ever under its policy-loss fault.
- **Full rollback to before Update 8:** `sudo scripts/capsule/d6-sec-rollback` (unchanged).
- **The installer's own revert failed** (exit 2): follow the line it printed in `<ID>/install/install.log`.
