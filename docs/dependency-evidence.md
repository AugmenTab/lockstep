# Dependency reuse and recovery evidence

Measured December 29, 2026 on the local Apple silicon installation. Runs used
the Lockstep launcher, restricted QEMU networking, the guest executor, rootless
Podman and the preserved WU05 candidate. No model was used for these benchmarks.
Elapsed times are for the check command, excluding VM startup and host hashing.

| Check | Seconds | Reused layers after FROM | Image blobs | Git clones | Cabal downloads | Completed dependency targets |
|---|---:|---:|---:|---:|---:|---:|
| WU05 changes, cold | 248.594 | 0/5 | 5 | 3 | 83 | 93 |
| WU05 changes, prepared store | 5.754 | 5/5 | 0 | 0 | 0 | 0 |
| WU05 changes, clean repeat | 5.651 | 5/5 | 0 | 0 | 0 | 0 |
| WU04 history check on the same tree | 4.380 | 5/5 | 0 | 0 | 0 | 0 |
| WU05 with a source comment added in a fixture | 5.287 | 5/5 | 0 | 0 | 0 | 0 |

The unchanged command was `bash tests/changes-run.sh`. The history command
was `bash tests/history-run.sh`. The warm runs showed Podman cache hits
`cfd83568dd21`, `ae077ad54a22`, `cf5b4b3f8f9a`, `5483a591d65a` and
`ee06a7ea662c`. The egress log showed no registry, Git or package traffic
during those checks. Application compilation, smoke tests and the protected
test executable ran again. Times exclude the one-time store preparation.
They do not measure physical SSD writes.

Changing the jobs setting in a fixture's cabal.project reused three layers.
COPY produced a different ID and the dependency step tried to fetch its first
pinned Git source. Networking was disabled for this negative test, which
stopped there. No changed inputs were published.

## What failed

* The initial test on the basis failed as required because the API was absent.
* Attempt 1 failed at cabal update. The VM proxy logged a timeout connecting
  to the primary HTTPS registry and returned 502. Attempt 2 had the same tree.
* Attempt 2 passed the two protected checks. The reviewer found that Git
  attributes could affect historical extraction. The next candidate isolated
  extraction and added a regression test.
* Attempt 3 passed the documentation check. Its dependency build failed on
  data-fix-0.3.4 with Cabal-7125. Direct DNS mirror discovery timed out behind
  the restricted network. Cabal's repository fallback tried FP Complete
  (DNS failure) and Dream.io (HTTP 403). The proxy allowed Dream.io three
  times. The encrypted primary response that triggered fallback was not
  visible. The same DNS warning occurred on successful builds.

Across WU01 through WU05, the recorded scripts repeatedly pulled the same
five image blobs. The pinned Dockerfile already copied manifests before
building dependencies. Removing the entire check home and then the
verifier disk erased Podman's reusable layers. The development disk
survived but could not safely supply a verifier.

## Reproduction and safety

Prepare the store from a reviewed dependency context as described in
[Dependency reuse](dependency-reuse.md). Run `test/vm_cache.sh PROJECT_UUID`
against it to remove images inside writable snapshots, then compare image
IDs after cleanup and replacement. A separate disposable manifest variant
tested invalidation. The initial preparation experiment exposed a COPY miss
with private file modes. The builder now matches the verifier's root-owned
0644 and 0755 inputs.

The engine integration cases use real PostgreSQL, shell checks and the guest
executor with scripted roles. A controlled 403 on the first verification
recovered on the second with one implementation. A persistent 403 retained
three errors for the same commit, one implementation invocation, zero charged
attempts, a saved candidate and reported usage. The genuine wrong-answer and
protected-file tests still take the normal correction path. Socket tests
cover temporary DNS and connection failures, retry bounds, private addresses,
mixed answers, rebinding and offline policy.
