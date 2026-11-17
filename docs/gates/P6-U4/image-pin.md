# IMG-U3-1 — pinned base image for new capsules (Update 4 §4)

**Status: applied for new capsules; qualified on the real host. Existing capsules unchanged.**

## Identity and provenance (re-verified from retained evidence, offline)

| | |
|---|---|
| Image | Ubuntu 24.04 LTS server cloud image, arm64 |
| Location | `https://cloud-images.ubuntu.com/releases/noble/release-20261017/ubuntu-24.04-server-cloudimg-arm64.img` |
| SHA-256 | `50e24e1fb79e89116e939d90aa7738f7af48c442fa1bc2510131e0b39c50348e` (line 21 of the release's `SHA256SUMS`) |
| Signature | `gpgv` 2.2.40, dev container, `--network none`: Good signature, "UEC Image Automatic Signing Key <cdimage@ubuntu.com>", RSA `D2EB44626FDDC30B513D5BB71A5D6C4C7DB87C81`, 2026-10-17 20:33:10 UTC (`.local/evals/phase-06-u4/img-verify.log`) |
| Retained evidence digests | `SHA256SUMS` `0449a33b…3816`, `SHA256SUMS.gpg` `68aae716…35e5`, key `927138de…9ab0` (`.local/evals/phase-06-u3/`) |
| Owner check still open | confirm the key fingerprint against Ubuntu's published one (the trust root) |

## Mechanism

See `contract.md` §U4-C. Template versions `v1` (floating image, existing capsules only, never a new disk) and `v2`
(pinned; every new capsule). Settings are shared by all versions; unknown versions are refused.

## Results

| §4.2 | Evidence | Result |
|---|---|---|
| New capsule selects the pinned image | `check-capsule-template` T1; real `u4img1` (`template v2`, digest in `lima.yaml`, `audit=ok template=current`) | PASS |
| Digest mismatch refused | T2 (`image-digest-mismatch`, no VM) | PASS |
| Missing digest refused | T3 (`image-digest-missing`); T9 (a pre-pin record cannot make a disk); T10 (nor at start) | PASS |
| Wrong architecture refused | T4 (`image-arch-wrong`) | PASS |
| Unknown template identity refused | T5 (inspect `unknown`; start and reconfigure refused); T3 (`image-digest-unapproved`) | PASS |
| Existing capsule keeps its template identity | T6 (a capsule rendered from the `788234f` template: `current`, nothing changed); T8 (a later setting still reaches it, keeping its image); real `brigid1`/`brigidv` copies: `audit=ok template=current` (`brigid-template.log`) | PASS |
| Existing snapshot remains valid | T7; `brigidv/verify.disk` untouched (below) | PASS |
| New disposable capsule boots | `u4img1`: guest `PRETTY_NAME="Ubuntu 24.04.5 LTS"`, `aarch64`, `serial: 20261017`; fresh-identity `check-capsule-vm` 77/77 | PASS |
| Guest Docker and package operations | `u4img1`: `apt-get install jq` (jq-1.7), `docker run hello-world`, Compose `compose-ok` (`img-guest.out`); `check-capsule-vm` C build, Docker image, Compose service | PASS |

Before and after (unchanged; nothing under `.local/cvm` was written):

| File | sha256 |
|---|---|
| `records/brigid1` | `c435cf1f6a35c10962fa3758de43d0fec4f792fa008c5fad11ae0f58e6b92585` |
| `records/brigidv` | `c799896ba1c59457952c524b6abc819aa7645f233b22449302d68a691179b436` |
| `records/brigid{1,v}.yaml`, `lima/lockstep-brigid{1,v}/lima.yaml` | `8189e075a645791120d2598339d5b2e7a6cc00552426ccf25ca1541e306f537b` |
| `snapshots/brigidv/verify.disk` | 107374182400 bytes, mtime Nov 10 23:20 (unchanged; not hashed: 100 GiB sparse) |

`brigid1` has no snapshot directory (as before).

## Host operations for this item

The disposable `u4img1` (`.local/u4-img`) and the fresh-identity check capsules (`.local/q`, `vmq1` there): provisioned
by the existing Capsule Runtime, the image downloaded once (~600 MB from cloud-images.ubuntu.com) plus Docker Hub and
Ubuntu archive pulls inside the guests; all destroyed. One aborted attempt from `.local/u4-cvm` failed at
`limactl create` (Lima's 104-character socket-path limit, an environmental precondition of the longer path), was
cleaned up with the runtime's own `destroy`, and was rerun from the shorter `.local/q`.
