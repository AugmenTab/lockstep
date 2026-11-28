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
