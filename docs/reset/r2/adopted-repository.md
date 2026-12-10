# Adopted repository: read-only by default, write only by the owner's permission (R2, live)

Real launcher, real Docker, real VMs and the live provider; R2 installation `LOCKSTEP_INSTANCE=r2`,
2026-12-09. Disposable repository `~/lockstep-demo/r2-20261209-adopted` (removed afterwards).

The owner's side before adoption:

```
HEAD      74538b2e71ef1f1392081c6978c4f77766d50768 (refs/heads/main)
status     M NOTES.md            (an uncommitted line)
          ?? scratch.txt         (untracked)
refs      refs/heads/main 74538b2e...
sha256    NOTES.md 2c781e16...  scratch.txt a27110a1...
```

1. Adopted through the setup form. The launcher mounted it read-only
   (mounts.running `... 16777229:31167756 ro ...`); project Settings: "Lockstep may: Only read the
   repository" with "Allow Lockstep to write its own branch".
2. Start the Engineer on a Ready unit: refused, 409 (Admission: "Lockstep may only read this
   repository...").
3. Allow (Settings → Repository access): recorded with the owner who gave it; the launcher remounted
   the same grant, same directory identity `16777229:31167756`, read-write.
4. Start: run e4cd769b, Planner → Implementer → verifier checks (unittest, stdlib-only compile,
   "NOTES.md untouched") → Reviewer; technically accepted, 64,172 tokens. `lockstep/development`:
   `1400422 Word count script` on `74538b2 The owner's notes`.
5. The owner's side after the run: identical to the above, byte for byte (HEAD, branch, status,
   refs other than lockstep/*, both file digests). No checkout, reset, merge or push.
6. Accepted to Done; then "Stop allowing writes": the launcher remounted it read-only (same
   identity); Settings: "Only read the repository".

Also covered by EngineTest `adoptedWrites` (refused read-only; allowed; only Lockstep's branch
changes; the owner's HEAD, branch, status, refs, uncommitted change and checkout untouched;
revoked → refused again).
