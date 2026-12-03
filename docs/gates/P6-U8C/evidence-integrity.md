# Update 8C — evidence integrity (F-U8B-4)

## 1. The Update 8B defect

In Update 8B, `d6-sec-update8b-prepare`, `-run` and `-qualify` hashed their evidence (SHA256SUMS) and then wrote to a
covered file:
- the preparation's final `RESULT` line was appended to `prepare.log` after its manifest;
- the run's last two `say` lines went into `run.log` after its manifest;
- the qualification hashed `d11.log` while `check-d11-host`'s `tee` could still be finishing.

Each manifest also excluded every *nested* `SHA256SUMS` (`! -name SHA256SUMS`). So a nested manifest was never
covered, and no tool ever checked one.

**The Update 8B evidence is preserved unchanged.** Verified read-only on 2026-11-28
(`.local/evals/phase-06-u8c/u8b-evidence-verify.txt`):
- `.local/evals/phase-06-u8b/SHA256SUMS` verifies.
- All six nested `prepare-1` … `prepare-5` and `prepare-final` manifests fail, on `./prepare.log` only.

That failure is exactly the appended RESULT line. The logs are the true record of those runs: only their manifests
were made too early. No receipt was rewritten.

## 2. The correction

- **`scripts/lib/evidence-seal.sh`:**
  - `evidence_seal DIR` hashes every regular file under DIR, nested manifests included, and only DIR's own manifest
    excluded; it then **verifies** DIR and every nested manifest, and fails on any mismatch or a file it cannot hash.
  - `evidence_verify DIR` checks every manifest under DIR.
  - `evidence_settle FILE` waits up to 10 s for a log another process is still finishing.
- **Order in every operator script:** the last log and result lines are written first, then the seal; after it, only
  the terminal is written to.
  - `prepare`: RESULT → seal → `next.txt` to the terminal.
  - `run`: summary → seal.
  - `qualify`: settle `d11.log` → seal. Its unconditional "reboot next" line is gone: the lifecycle names the next step
    from the actual disposition.
  - `d6-sec-qualify`: each sub-directory is verified after the operation that wrote it returns (`seal-*` in the
    record); every earlier seal is re-verified at `resume`; the final directory is sealed last.
- **A seal that fails is a failed operation:**
  - the preparation exits 1;
  - `qualify` exits 1 ("qualifies nothing");
  - the lifecycle stops with `stage failed`.

## 3. Regression

`scripts/lib/check-evidence-seal`, in the lint step and in the preparation:
- E1 reproduces the Update 8B order, which must be detected.
- E2: nested and outer seals verify after return, and the outer manifest covers the nested one.
- E3 detects a later write at the top level or nested, a removed nested manifest, and no manifest at all.
- E4: a file that cannot be hashed fails the seal and leaves no verifying manifest; a non-directory is refused.
- E5: a directory with an empty file seals and verifies.
- S holds every operator script to sealing only through `evidence_seal`, with no log write after its final seal.

## 4. Credential-safe export (amendment F-U8C-2)

**The defect.** The lifecycle created D-11's helper state, including the runner, helper and pane channel keys, inside
the qualification's evidence directory. The V3c control capsule's state, with Lima's SSH key, sat beside it. The final
seal covered both, so shipping the qualification directory would have shipped the keys.

**Separation.**
- The helper state and the control capsule's state are now in `.local/qualification-state/<ID>/` (0700). The record
  names it as `operational-state` and `d11-helper-state`.
- `resume` uses it after the reboot. Nothing deletes it before the qualification is final.

**Export.** `scripts/capsule/d6-sec-qualify export [ID]`, which `resume` also runs after the final seal, calls
`q_export` in `scripts/lib/qualification-lib.sh` and produces `.local/evals/phase-06-u8c/exports/<ID>-evidence.tar.gz`.
The steps:
1. **Allowlist** (`q_export_select`): only the lifecycle's own top-level files and the trees `prepare/`, `install/`,
   `d11/` and `post-reboot/`. Within them, only regular files, at most 20 MB each. Excluded:
   - links and special files; each file is checked again at the copy, and copied without following a link;
   - names with a tab or another control character, which could otherwise split the selection's line format
     (review 1);
   - paths through `helper/`, `pane/`, `runner/`, `capsule/`, `lima/`, `_config/`, `d11-helper*/` or `*-control/`;
   - names of key or credential files;
   - the owner's host data that the results already summarise: the host's socket table (`*netstat*`) and `sudo -l`
     (review 4). The pf snapshots stay in, because they are the security state the qualification is about.
2. **Content scan** (`q_export_scan`) of every copied file, against:
   - private-key blocks;
   - provider tokens and key assignments;
   - each line of 16 characters or more of every key file under the operational state and the qualification directory,
     as a literal string. These lines are written to a private file beside the keys, never put on a command line, and
     removed afterwards.

   A file that matches is removed from the export and named.
3. **The export's own files:** `EXPORT-README.txt`, `EXPORT-MANIFEST` and `EXPORT-EXCLUDED.txt` (paths and reasons
   only). These are scanned again too.
4. **The archive** must list exactly the staged files. It is 0600.

The export is refused, and no archive is made, when anything remains.

`export`, `resume` and `start` take the same lock (`.local/evals/phase-06-u8c/.lock`), so an export never reads
evidence that is still being written (review 5). The export still works after the owner has removed the operational
state of a final qualification (review 2).

**Regression.** `check-qualification-lib` E1–E8 build a qualification as the lifecycle leaves it and plant
representative credentials:
- a channel key in the evidence, and one under an old-layout `d11-helper/`;
- an `id_ed25519` file and an `auth-token` file;
- an RSA private-key block;
- an `ANTHROPIC_API_KEY=sk-ant-…` line;
- the runner key's literal value inside a helper log, and the pane key inside an output file;
- a symbolic link to the runner key;
- a stray directory and an unrelated file.

The test unpacks the archive and asserts:
- none of the planted files is in it, and each is named as excluded;
- no key value, private-key block or token appears anywhere in it;
- the genuine evidence is present and unchanged, and `EXPORT-MANIFEST` verifies;
- the operational state and the sealed evidence are untouched, and the pattern file is gone;
- a second export selects the same files.
