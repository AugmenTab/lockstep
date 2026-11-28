# D6-SEC v4.2 (Update 8B): package manifest

The package is the last commit that changed this file (git log -1 -- docs/gates/P6-U8B/package-manifest.md). The Update 8B installer reads the
package commit from there and checks every file below against this table and that commit, byte for byte.
Regenerate with: scripts/capsule/d6-sec-update8b-prepare --write-manifest (review the diff before committing).

| SHA-256 | File |
|---|---|
| `8365fc9380d8344cfa2c2494f6baee1c87d635c526796e0e26ab0a95da0bf9cc` | `docs/gates/P6-U8B/files/com.lockstep.capsule` |
| `3e8444813c13b885ffb1d9f9add0906697db79d10cc4adb0a6c286a1bc81e7a7` | `docs/gates/P6-U7/files/com.lockstep.capsule` |
| `003d0bfc2ea6b4df23622ba5773aceeb2675251d3839d4268d294774f3c87789` | `docs/gates/P6-U7/files/pf-enforce.conf.template` |
| `b691b33f03f1e401357cab6fd9b90803385def06203f703652fc4fbc310a7ef8` | `scripts/capsule/pf-enforce` |
| `fc5a0538c2e0df8999fa8e64d2617e6f6988de00d9bba328f049a583209a69fe` | `scripts/capsule/pf-attest-helper` |
| `be4ea41ddd325b22663196b622d70e2eafbde7f8e00e02180dd2bfa0df71ef45` | `scripts/capsule/host-boundary-effective` |
| `fac4d9ec6f5c1de24c2f2f813dfceeca3a76a264686b93d959aa052021106578` | `scripts/capsule-runtime` |
| `ec09fd483df41857c8815cc2d08112f93b61566277708ef7f84b5fb617aed9da` | `scripts/capsule/guest-exec` |
| `490d20364edf7046be55e4efaa3bd219428198e8d1f7fe47548feff2c7fec516` | `scripts/capsule/lima-capsule.yaml` |
| `dee4d5d880e330d2ac3a818c002ad156d32b5c65e354d25aba0fd0205ed5a9d0` | `scripts/capsule/lima-capsule-images-v1.yaml` |
| `a738d21e350d4a30aada9b413a73fd2b2827aa9a683678018247f6e3ccbf55c2` | `scripts/capsule/install-runtime` |
| `404055f5523548814c02ddbfd4a763fec5fe448098ecb37fe4645a60fb9222f6` | `scripts/capsule/capsule-control-smoke` |
| `d42cad3221d5e0c4e0f8fcd29ce84a85b21af04c094ec54e3ad4e7cb1d81c40e` | `scripts/lib/d11-lib.sh` |
| `6c1826d484e78d64af1253b86bd493f84925794c356c15293be2caabfa700abd` | `scripts/lib/bounded` |
| `a6360b6d2d68f3fe2ffe7d986a350ccc8e8681eea15bde012c1c0fd986c0d08c` | `scripts/capsule/boundary-lib.sh` |
| `b6ebd414c94ea9ea2a3692f49121992832067bf9008f2c8b8f00e93b1fe377d9` | `scripts/capsule/d6-sec-update8b-install` |
