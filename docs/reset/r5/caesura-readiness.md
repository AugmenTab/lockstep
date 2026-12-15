# Caesura readiness: a note for the dogfood after R5

Status: **prepared; nothing run.** In R5 nothing was fetched, built or changed for Caesura, no
provider budget was spent on it, and no earlier halted Caesura result was used. The section on
R5's live demo below records what the demo (not Caesura) showed. This note reads
only Lockstep's own tooling in this repository. A successful R5 demonstration does not qualify
Caesura.

## What the execution environment is today

- **Every execution VM** (development and verifier) is QEMU over the pinned Ubuntu 24.04 (noble)
  **arm64** cloud image (`runtime/vm/vms.sh`: `vm_image_url`, `vm_image_digest`). It runs with
  hardware virtualization (hvf on macOS, kvm on Linux) and user-mode networking with
  `restrict=on`: no route out, no internet.
- **The only provisioning path** is `./lockstep vm-image PACKAGE...` (`vm_provision`). It boots the
  pinned image once, with a network, installs the named **Ubuntu archive packages** through
  cloud-init, checks each with `dpkg -s`, and records the image's digest and package list. A VM
  never has a network after that.
- **Declared checks** run in the verifier VM as the `check` account. A result's artifact is kept by
  its digest, tied to the run and its candidate.

## What Caesura would need, and the gaps

Caesura's approved PRD was not read for this note. Earlier readiness records list it as missing
from this repository (`docs/gates/P6-U5/caesura-readiness.md`). The points below assume what the
handoff names: a Flutter/Dart application whose declared checks and project artifact (such as an
Android build, if its PRD requires one) must run in the isolated environment.

1. **Flutter and Dart cannot be installed by the current provisioning path.** Neither is an
   Ubuntu noble archive package: Flutter is distributed by Google as an SDK archive or Git
   checkout (and a snap), and Dart through Google's own apt repository, which the provisioning
   seed does not configure. The earlier pinned image and apt provisioning prove nothing about
   Flutter availability.
2. **The VM architecture is arm64 Linux.** Two things must be verified for the exact SDK versions
   Caesura pins, not assumed:
   - whether an official prebuilt Linux arm64 Flutter SDK exists for that version. A Git checkout
     downloads its Dart SDK and engine artifacts on first use, which needs a network the VM
     does not have.
   - whether the Android SDK command-line and build tools run on arm64 Linux. Google's
     build tools have historically been x86-64 Linux binaries.

   If they do not run, an Android build is not available in these VMs on this host.
3. **Checks that need a device or emulator** (integration tests on Android or iOS) cannot run in a
   headless, network-less VM. `flutter test` unit and widget tests and `dart analyze` (or
   `flutter analyze`) are the realistic declared checks.

## Smallest safe approach (to be authorized separately, with Caesura's launch packet)

- Add a **pinned, digest-checked SDK input** to image provisioning: the exact Flutter SDK archive
  for linux-arm64, recorded by URL and SHA-256 like the base image. Unpack it, then run
  `flutter precache` and `flutter --version` once **during the provisioning boot**, the only boot
  with a network, so nothing is fetched later. Record the result with the image's digest and
  package list, as `vm_provision` already does. This is a bounded addition to one existing
  function, not a package manager and not VM networking.
- Declare checks that run offline: `flutter analyze` and `flutter test` (pub dependencies resolved
  and vendored or cached at provisioning time; `flutter pub get --offline` at check time).
- Choose the **try artifact** the tooling can actually produce. An Android APK only if step 2
  confirms the build tools run on arm64 Linux; otherwise a `flutter build web` bundle or a Linux
  desktop build, downloaded through the existing artifact delivery. Do not build a mobile preview
  platform.
- Before Caesura's launch, run a **zero-token check** in a real VM: provision, then
  `flutter --version`, `flutter analyze` and `flutter test` on a trivial template project, offline.
  This shows availability without a provider call.

## What R5's live demo showed that bears on a Caesura run

The R5 demo (two Python projects, one on Claude Code and one on Codex) ran on subscriptions only.
These points come from it, not from Caesura:

- **Cost per Work Unit.** One small Work Unit (Planner, Implementer, Reviewer) took about 85k to 120k
  tokens on either provider, most of it cached input the model re-read. A Caesura milestone of
  many units needs an account allowance sized from that, not from output tokens.
- **Shared protected test files cascade.** When a later Work Unit's Contract rewrote a test file an
  earlier, accepted unit's Contract protects (`test_tally.py`), Lockstep correctly re-planned the
  earlier unit, and its new Contract proposed dropping all four accepted checks. Lockstep held that
  weakening for a person; it was answered, not approved. That cost about 180k tokens before the
  question. For Caesura, a plan whose units each own their test files (or whose shared test file
  only grows) avoids this. It is a planning convention to state in the Planner's Skills, not a
  code change.
- **Fixed during the demo.** The invoker refused every tool-less request, so the Bard could not run
  on either provider; a refused request was recorded as unknown usage and held its account; the
  run evidence named the installation's model for a Codex run; Codex's status check read an empty
  home; and the Codex sign-in panel refreshed under the person. Each has a regression test.

Open questions for the owner, with Caesura's PRD: whether an Android artifact is required for the
first milestone, and, if it is and the arm64 tools do not run, whether to use an x86-64 Linux
host, accept emulated x86-64 (much slower), or defer the APK.
