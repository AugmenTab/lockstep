# D6-SEC v4: package manifest

The package is the commit that adds this file on branch `phase-6` (`git log -1 -- docs/gates/P6-U7/package-manifest.md`).
These are the exact files the installation (`d6-sec-v4.md` §C) and D-11 use. Before any `sudo`, the owner verifies
them with:

```sh
shasum -a 256 scripts/capsule/pf-enforce scripts/capsule/pf-attest-helper scripts/capsule/host-boundary-effective \
  scripts/capsule/host-boundary scripts/capsule/install-boundary-dirs scripts/capsule/install-runtime scripts/lib/check-d11-host \
  docs/gates/P6-U7/files/* docs/gates/P6-U6A/files/lockstep-capsule.sudoers docs/gates/P6-U6A/files/e-u6a-1-snapshot.sh \
  docs/gates/P6-U6A/files/e-u6a-1-options.sh
```

| SHA-256 | File | Installed as / used for |
|---|---|---|
| `bf43b4344d38d675f52ea503c01a14a03f6b565348d2382ec3d7d30e30f3e3a0` | `scripts/capsule/pf-enforce` | `/usr/local/libexec/lockstep-pf-enforce` (root 0755) |
| `632c302145e3aa3133d49f98bef86636cd5d1e123e27652b0e2de878d5b6b247` | `scripts/capsule/pf-attest-helper` | `/usr/local/libexec/lockstep-pf-attest` (root 0755) |
| `6d101a864a19a07f0e1adc13679c0ac3178f0ba227a3780159762ce3e5b49433` | `scripts/capsule/host-boundary-effective` | the attestation (in the repository; the Supervisor runs it) |
| `31f6f24b2c5d3871f9bcac449ab638e6a10dad7c3cc6053c0c75164ad121e415` | `scripts/capsule/host-boundary` | the preflight's record check |
| `814d0d852daa1d6d9d9c1906f57ad625263bbeb7918789de35d1a196bfe0341d` | `scripts/capsule/install-boundary-dirs` | Part 1 (unchanged since 6A) |
| `a738d21e350d4a30aada9b413a73fd2b2827aa9a683678018247f6e3ccbf55c2` | `scripts/capsule/install-runtime` | Part 1 (unchanged since U5) |
| `a7f39a7807b335528d6309724db197df61b965653d034421b6f68cdc00ac8a9b` | `scripts/lib/check-d11-host` | D-11 |
| `3e8444813c13b885ffb1d9f9add0906697db79d10cc4adb0a6c286a1bc81e7a7` | `docs/gates/P6-U7/files/com.lockstep.capsule` | `/etc/pf.anchors/com.lockstep.capsule` (root 0644) |
| `003d0bfc2ea6b4df23622ba5773aceeb2675251d3839d4268d294774f3c87789` | `docs/gates/P6-U7/files/pf-enforce.conf.template` | `/etc/lockstep/pf-enforce.conf` after the two digests are filled in |
| `427edebfa3786e48bac74bcdf226910e135a7d6063473310ed2b676e92ed465a` | `docs/gates/P6-U7/files/com.lockstep.pf-enforce.plist` | `/Library/LaunchDaemons/` |
| `a9a82231351e382b9e39af516055f798550f2b29d9e5daa01e61a7f4357eecf4` | `docs/gates/P6-U7/files/com.lockstep.pf-attest.plist` | `/Library/LaunchDaemons/` |
| `de9de4048ec9ef4e469e7c12c78d2132e182a8c875c638b88efc889914bac10c` | `docs/gates/P6-U7/files/lockstep-pf-enforce.newsyslog.conf` | `/etc/newsyslog.d/lockstep-pf-enforce.conf` |
| `cafe25c4a0f79e844b7f0ccc265f2baf2a55af018567fcff6799fc40fe0e8e0a` | `docs/gates/P6-U6A/files/lockstep-capsule.sudoers` | `/etc/sudoers.d/lockstep-capsule` (root 0440; unchanged since 6A) |
| `a41c54a45dac1c9c18e6a4cf4c907e609439d58af9c17cfec94e87c8f213ab3e` | `docs/gates/P6-U6A/files/e-u6a-1-snapshot.sh` | snapshots P0, P2, R and D-11's (read-only; the one used in E-U6A-1's repeat) |
| `f9300f951c633eb8532b0964a924602205ffeaf6ad2f71350e0cfd1fd647ea68` | `docs/gates/P6-U6A/files/e-u6a-1-options.sh` | D-11 V11b's re-skip file |

The runtime release itself is produced by `install-runtime` from this commit. Its digest is printed at installation
and passed to D-11 as `--release`.
