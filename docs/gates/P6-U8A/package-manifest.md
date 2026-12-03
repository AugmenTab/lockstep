# D6-SEC v4.1 (Update 8A): package manifest

This package supersedes `docs/gates/P6-U7/package-manifest.md` (v4, `9f17d9d`). The one change of substance is that
the privileged state moved from `/var/run/lockstep` to `/var/db/lockstep`, and that state is now boot-scoped. See
`docs/gates/P6-U8A/state-relocation.md`.

The package is the commit that adds this file (`git log -1 -- docs/gates/P6-U8A/package-manifest.md`).
`scripts/capsule/d6-sec-install-part2` reads the package commit from there, and checks every file below against both
this table and that commit byte for byte. **Until this file is committed, Part 2 refuses.**

Before any `sudo`, the owner verifies the files with:

```sh
shasum -a 256 scripts/capsule/pf-enforce scripts/capsule/pf-attest-helper scripts/capsule/host-boundary-effective \
  scripts/capsule/host-boundary scripts/capsule/install-boundary-dirs scripts/capsule/install-runtime scripts/lib/check-d11-host \
  scripts/capsule/d6-sec-install-part1 scripts/capsule/d6-sec-install-part2 scripts/capsule/d6-sec-rollback \
  docs/gates/P6-U7/files/* docs/gates/P6-U6A/files/lockstep-capsule.sudoers docs/gates/P6-U6A/files/e-u6a-1-snapshot.sh \
  docs/gates/P6-U6A/files/e-u6a-1-options.sh
```

| SHA-256 | File | Since v4 | Installed as / used for |
|---|---|---|---|
| `b691b33f03f1e401357cab6fd9b90803385def06203f703652fc4fbc310a7ef8` | `scripts/capsule/pf-enforce` | **changed** | `/usr/local/libexec/lockstep-pf-enforce` (root 0755) |
| `947a794e96697656007b6271c827999015597d20397e23674294c17d1c04da62` | `scripts/capsule/pf-attest-helper` | **changed** | `/usr/local/libexec/lockstep-pf-attest` (root 0755) |
| `04650be66e13ba2101d1f03c0ef850b6e455df4d0573f6c682b057861370f5ad` | `scripts/capsule/host-boundary-effective` | **changed** | the attestation (in the repository; the Supervisor runs it) |
| `31f6f24b2c5d3871f9bcac449ab638e6a10dad7c3cc6053c0c75164ad121e415` | `scripts/capsule/host-boundary` | unchanged | the preflight's record check |
| `814d0d852daa1d6d9d9c1906f57ad625263bbeb7918789de35d1a196bfe0341d` | `scripts/capsule/install-boundary-dirs` | unchanged | Part 1 (installed 2026-11-25) |
| `a738d21e350d4a30aada9b413a73fd2b2827aa9a683678018247f6e3ccbf55c2` | `scripts/capsule/install-runtime` | unchanged | Part 1 (installed 2026-11-25) |
| `7b94c082ef56911bdfee2e198c64255bf6e0799d63c3266b03e31a7aabc51a89` | `scripts/lib/check-d11-host` | **changed** | D-11 (snapshot path; V10's boot-session check) |
| `e50d4bde775e186e81c3392236d8e4a9dcbe992a0b0fb0ccaa877b06a2676e43` | `scripts/capsule/d6-sec-install-part1` | **new** (Update 8) | Part 1 as one command (already run; not re-run) |
| `f1b77d76b5360427d5b7092984834ac95404e7b3889146cd5b5dd93c7a16b06c` | `scripts/capsule/d6-sec-install-part2` | **new** (Update 8, 8A) | Part 2 as one command |
| `4f6e5d69b4a0963e27b3fdfdffdfb48d5002a169112ef082a714477902f1b631` | `scripts/capsule/d6-sec-rollback` | **new** (Update 8, 8A) | §F as one command; Part 2's automatic rollback |
| `3e8444813c13b885ffb1d9f9add0906697db79d10cc4adb0a6c286a1bc81e7a7` | `docs/gates/P6-U7/files/com.lockstep.capsule` | unchanged | `/etc/pf.anchors/com.lockstep.capsule` (root 0644) |
| `003d0bfc2ea6b4df23622ba5773aceeb2675251d3839d4268d294774f3c87789` | `docs/gates/P6-U7/files/pf-enforce.conf.template` | unchanged | `/etc/lockstep/pf-enforce.conf` after the two digests are filled in |
| `427edebfa3786e48bac74bcdf226910e135a7d6063473310ed2b676e92ed465a` | `docs/gates/P6-U7/files/com.lockstep.pf-enforce.plist` | unchanged | `/Library/LaunchDaemons/` (passes no state path) |
| `a9a82231351e382b9e39af516055f798550f2b29d9e5daa01e61a7f4357eecf4` | `docs/gates/P6-U7/files/com.lockstep.pf-attest.plist` | unchanged | `/Library/LaunchDaemons/` (passes no state path) |
| `de9de4048ec9ef4e469e7c12c78d2132e182a8c875c638b88efc889914bac10c` | `docs/gates/P6-U7/files/lockstep-pf-enforce.newsyslog.conf` | unchanged | `/etc/newsyslog.d/lockstep-pf-enforce.conf` |
| `cafe25c4a0f79e844b7f0ccc265f2baf2a55af018567fcff6799fc40fe0e8e0a` | `docs/gates/P6-U6A/files/lockstep-capsule.sudoers` | unchanged | `/etc/sudoers.d/lockstep-capsule` (installed in Part 1) |
| `a41c54a45dac1c9c18e6a4cf4c907e609439d58af9c17cfec94e87c8f213ab3e` | `docs/gates/P6-U6A/files/e-u6a-1-snapshot.sh` | unchanged | snapshots P0, P1, P2, R and D-11's (read-only) |
| `f9300f951c633eb8532b0964a924602205ffeaf6ad2f71350e0cfd1fd647ea68` | `docs/gates/P6-U6A/files/e-u6a-1-options.sh` | unchanged | D-11 V11b's re-skip file; the rollback's fallback |

**Runtime release.** The installed release `9f17d9d`, `runtime-release sha256:7ccdcdb01af6ef4638929c0b9a363641536c28abd528aa4d97a219c35d2c38cd`,
stays as it is: its four source files are byte-identical to `9f17d9d` (`scripts/lib/check-state-dir-u8a` D1). It is
still D-11's `--release`. Part 2 checks it against Part 1's evidence and does not reinstall it.
