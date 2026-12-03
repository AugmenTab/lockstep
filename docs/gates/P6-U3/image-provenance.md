# Update 3 §5.4 — Dev Capsule base-image provenance

- Status: **digest verified; pin NOT applied and NOT qualified.** The proposal below is exact and ready to apply.
- External network operations performed (all public HTTPS reads, no credentials, nothing sent):
  1. `https://cloud-images.ubuntu.com/releases/noble/` (the release index)
  2. `https://cloud-images.ubuntu.com/releases/noble/release-20261017/SHA256SUMS`
  3. `https://cloud-images.ubuntu.com/releases/noble/release-20261017/SHA256SUMS.gpg`
  4. `https://keyserver.ubuntu.com/pks/lookup?op=get&options=mr&search=0xD2EB44626FDDC30B513D5BB71A5D6C4C7DB87C81`
  Copies: `.local/evals/phase-06-u3/noble-*`, `ubuntu-cloudimage-key.asc`.

## Selected image

| | |
|---|---|
| Image | Ubuntu 24.04 LTS (noble) server cloud image, arm64: `ubuntu-24.04-server-cloudimg-arm64.img` |
| Release | `release-20261017` (dated 2026-10-17; the newest dated release in the index on 2026-11-16) |
| Location | `https://cloud-images.ubuntu.com/releases/noble/release-20261017/ubuntu-24.04-server-cloudimg-arm64.img` |
| SHA-256 | `50e24e1fb79e89116e939d90aa7738f7af48c442fa1bc2510131e0b39c50348e` (line 21 of that release's `SHA256SUMS`) |
| Checksum provenance | `SHA256SUMS.gpg` verified with `gpgv` 2.2.40 (dev container, no network): **"Good signature from 'UEC Image Automatic Signing Key <cdimage@ubuntu.com>'"**, RSA key `D2EB44626FDDC30B513D5BB71A5D6C4C7DB87C81`, signature made 2026-10-17 20:33:10 UTC |
| Trust root | the signing-key fingerprint, as the Ubuntu cloud-images documentation publishes it. The key was fetched from `keyserver.ubuntu.com` and `gpgv` matched the signature to that exact fingerprint. **Owner check:** confirm that fingerprint against Ubuntu's published one before applying. |

## Why it is not applied

`scripts/capsule-runtime` compares each capsule's recorded configuration with the current template
(`template_state`). Any template change, the image line included, makes **every existing capsule stale**, and a stale
capsule is reconfigured at its next start: its `lima.yaml` is replaced (P5.9). Applying the pin would therefore change
`brigid1` and `brigidv` automatically, which §5.4 forbids ("Do not migrate existing VMs automatically").
Qualification also needs a newly provisioned disposable capsule with the pinned image (a download of about 600 MB
plus a boot), and that was not run unattended.

## Ready-to-apply proposal

1. `scripts/capsule/lima-capsule.yaml`, `images:` block:

   ```yaml
   images:
   - location: "https://cloud-images.ubuntu.com/releases/noble/release-20261017/ubuntu-24.04-server-cloudimg-arm64.img"
     arch: aarch64
     digest: "sha256:50e24e1fb79e89116e939d90aa7738f7af48c442fa1bc2510131e0b39c50348e"
   ```

   Lima verifies `digest` after the download and refuses the image on a mismatch. Lockstep reports that as
   `image-digest-mismatch`: the runtime maps a provision failure whose log names the digest to that code (a small
   runtime change, with a fixture in `check-capsule-vm`).
2. `template_state`: treat a change of the `images:` block alone as **current for an existing capsule** (its disk
   already exists; the image is read only at provisioning). Then the pin applies to new capsules only, and
   `brigid1`/`brigidv` are not reconfigured. This changes a Phase 5 accepted behaviour, so it needs the owner's word
   (**IMG-U3-1**).
3. Qualification: provision one disposable capsule (`small`) from the pinned template, check that the VM's
   `lima.yaml` carries the digest, then corrupt-negative: a template copy with one digest digit changed must fail
   provisioning with `image-digest-mismatch`. Destroy both.

## Owner decisions

- **IMG-U3-1:** authorize steps 1–3 (and the `template_state` exception), or choose to let existing capsules be
  reconfigured at their next start.
