# Dependency reuse in engineering VMs

Development keeps each project's rootless Podman store and package directories
on its development disk across turns. Replacing the provisioned image or
resizing the disk recreates that disk. A verifier never mounts a development
disk. Every lease starts with a new system disk and an independent check
account. A fresh snapshot of the project's dependency store supplies that
account's home before each protected restore and between checks. Lockstep
still runs every check, checks the candidate files and requires review.

## Prepare or refresh a store

Use a small, reviewed directory containing a dependency-only Dockerfile and
its inputs. Pin the compiler image by digest. Copy the manifests, lockfiles
and build settings before installing dependencies. Leave application sources,
test commands, secrets and credentials out. Only the operator running this
command chooses these inputs. Do not point it at an Implementer's checkout or
a container store. Build instructions, package hooks and Git checkout commands
are executable code.

```sh
scripts/vm-cache "$project_uuid" "$inputs" Dockerfile
scripts/vm-cache "$project_uuid" status
scripts/vm-cache "$project_uuid" clear
```

The preparation VM has the installation's ordinary network policy, no
provider credentials and no development workspace. It builds as the same
unprivileged user as checks. Podman decides which layers apply from the
parent image, platform, instructions, arguments and copied inputs. Source
outside those inputs can change without invalidating the layer. Pin remote
content as well. A changed response from a mutable URL inside an unchanged
RUN instruction does not change its cache key.

The launcher checks the VM image version and SHA-256 of the store. Missing
or mismatched stores fall back to a cold environment. The launcher passes a
read-only disk to QEMU. Linux device mapper records writes on the disposable
system disk. Each reset settles processes and discards that snapshot before
making another. Neither role can publish it. A cache miss builds normally in
the private copy. Rerun the preparation command with reviewed inputs to
retain new layers. Packages installed outside the container build in a check
are private to that check.

One 12 GiB sparse image per prepared project is retained. A rebuild needs
temporary space for another image and the build VM. Publication follows a
successful build, unmount, shutdown, image check and digest. A lock serializes
builders and cleanup. The current pointer changes atomically. An open verifier
keeps its original image until it stops. Check the size and digest with
`status`, the selected digest in `.local/reset/logs/vm-cache.log` and Podman's
`Using cache` messages in the check output. Clear the store to reclaim space
or force a new pull. A hard interruption can leave an unpublished build
directory. Never promote one manually.

## Acquisition and verification

Both roles use the VM proxy. Use HTTPS for pinned Git sources and registries.
The proxy retries transient DNS or connection failures before sending bytes,
with one and three second delays. It uses the same validated public addresses
after DNS succeeds. Private addresses, direct guest networking, unlisted HTTP
and the provider boundary stay restricted. Check `./lockstep vm-network` for
refusals. An upstream HTTP response can still reject a download.

If acquisition, resource exhaustion or an execution error prevents a verdict,
the supervisor releases the verifier, waits two seconds and then eight seconds
between tries, and restores the same input in a fresh lease. A persistent
failure leaves the candidate available for verification with its original
budget. Check evidence retains each command, exit status and captured streams
within the executor's output limits. Diagnostics are heuristic. A failed test,
a build error or an invalid dependency declaration still goes through the
normal correction path. This includes silent nonzero exits and confirmed
changes to candidate files. A definitive failure takes precedence over an
unavailable check in either order. The Supervisor retains both receipts and
charges the candidate once. If cleanup or file inspection cannot complete
and no check established a failure, verification retries on a fresh lease.
