# Phase 06 Update 6A — return packet

**Verdict (item 26): NOT ready for an attended installation. Ready for one attended characterization, E-U6A-1.**
Gate D stays open; D-11 stays **BLOCKED**. No privileged host change, no provider call.

Records: `docs/gates/P6-U6A/` — `d6-sec-v3.md` (decisions applied, revised package, the experiment),
`pf-investigation.md` (effective policy, `lo0`, InternetSharing, candidates), `d11-plan.md`, `files/`. The Update 6
stop record (`docs/gates/P6-U6/i0-blockers.md`, the I0 scripts) is committed with it.

## Implementation and decisions

1. **Baseline and final revisions.** Baseline `3b82eb3` (U5 records; engineering `b631837`), branch `phase-6`, clean
   apart from the U6 I0 record. Final: the Update 6A commit named in the git log after this packet's own commit
   (single commit: code, fixtures, records).
2. **U6-D1 (applied).** State `/Users/Shared/lockstep/cvm-boundary` (boundary 0750), home `…/cvm-boundary-home`
   (boundary 0700), exchange `…/cvm-exchange` (`tab:_lockstep_capsule` 0750, per-project `EXCHANGE/PROJECT/RUN`),
   parent `root:wheel 0755` under Apple's sticky `/Users/Shared`. New root installer `scripts/capsule/install-boundary-dirs`.
   No ACL, no traversal of `/Users/tab`. Details: `d6-sec-v3.md` §A.
3. **Path qualification** (`check-capsule-boundary`, real uids in a disposable container, **133/133**): P1 exact
   tree; P2 idempotent; P3 existing file and P4 link refused, nothing made through it; P5 wrong mode refused, not adjusted;
   P6 `--check` unprivileged; P7 boundary user reaches state/home/exchange, **not** the owner's home; P8 owner-replaceable
   and P9 group-writable ancestor → `runtime-state-path-untrusted`; P10 readable or owner-owned home →
   `boundary-home-unusable`; P11 another project's run → refused; P12 sudo refuses another state; P13 `..` run path; P14 a
   look-alike project directory where the boundary user writes; P15 export outside the exchange; P16 state with `..` or a
   space refused before anything is created; D8 the unattended attestation refuses an untrusted shared parent; all U5
   checks (execution chain, release integrity, exchange hostility, cancel/crash) at the new paths. v1 compatibility:
   unchanged code paths (U5 C-set); no fallback (U5 B-set).
4. **U6-D3 (applied).** `Defaults!<installed runtime> env_reset, !env_keep, !setenv, secure_path=…`, global sudoers
   untouched. Qualified with real sudo 1.9.13p3/visudo and the Mac's measured global Defaults: `check-sudoers-env`
   **25/25** (no `SSH_AUTH_SOCK`/`DISPLAY`/`EDITOR`/`XAUTHORITY`/`BASH_ENV`; target `HOME`/`USER`/`LOGNAME`/`MAIL`;
   fixed `PATH`; `VAR=`, `-E`, other command/state/target/invoker/shell refused; control without the line leaks
   `SSH_AUTH_SOCK` and `PATH`). Measured residual: sudo passes `LC_ALL` (runtime resets it). macOS `visudo -cf`
   (sudo 1.9.17p2): parsed OK. `d6-sec-v3.md` §B.
5. **Changed files.** Modified: `scripts/capsule-runtime` (installed-mode path checks before creation, HOME, anchored
   project place, `export` anchor, `.`/`..` refusal), `scripts/capsule/boundary-lib.sh` (`bl_ancestors_ok`),
   `scripts/capsule/helper-capsule.sh` (per-project exchange), `scripts/lib/check-capsule-boundary`,
   `scripts/lib/check-d11-host` (V0d), `scripts/lib/check-step` (u6a fixture). New: `scripts/capsule/install-boundary-dirs`,
   `scripts/lib/check-sudoers-env`, `scripts/lib/check-host-boundary-effective-u6a`, `docs/gates/P6-U6A/**`,
   `docs/gates/P6-U6/**`. Regression evidence: item 21.
6. **Independent review** (read-only, one reviewer). No High. Medium, all fixed: **M1** stage B options loads could
   reset unstated limits/timeouts/hostid → generator `e-u6a-1-options.sh` restates every S0 value, parse step, B1 must
   change nothing; **M2** the snapshot missed table contents, nested anchors, hostid, dummynet, osfp → all added;
   **M3** the cross-project check compared names only → anchored to owner-owned, boundary-unwritable levels, no links,
   no `.`/`..`; `export` checked too (P13–P15). Low: L1 state path with space/`..` → refused before creation (P16);
   L2 creation before validation → reordered; L3 shared boundary group → refused by the installer; L4 partial-level
   recovery → documented; L5 V0d now compares the installed sudoers file byte for byte, plus a macOS `sudo -l` check and
   a manual `SSH_AUTH_SOCK` confirmation; L6 evidence labels corrected (only en0 IPv4 → lo0 is measured); L7 old
   exchange layout → nothing to migrate (never installed), recorded. No finding left open.

## Host-network investigation (`pf-investigation.md`)

7. **Effective policy** (§1): Apple's stock pf.conf (no options, no skip); main ruleset = `com.apple/*` and the
   dynamic `com.apple.internet-sharing` NAT/RDR/scrub/filter anchors; Apple's children empty; `network_isolation`
   per-bridge `pass quick` + isolation-table `block quick`; only `lo0` skipped; one enable reference (`pfd`).
8. **`lo0 (skip)`** (§2): source **not established**. Not pf.conf, not Apple's anchor file, no launchd job, no string
   in `pfd`/InternetSharing, not set by XNU on its own (published source); the "Cleared" time dates the interface
   record (boot), not the skip. Hypotheses: Apple's pfctl adds it on main load / `pfd` sets it by ioctl / another
   component. Persistence unknown. Consequence: with the user-mode network, capsule → Mac's own address traffic is on
   lo0 and cannot be filtered by pf at all.
9. **InternetSharing** (§3): inserts its two references into the main ruleset at run time; any main reload drops them
   (other VMs lose isolation/NAT until re-inserted, timing unknown); edits `network_isolation` and flushes states per
   network change. Restarting it is not a demonstrated restore.
10. **Reload risks** (§4): `pfctl -f` of a main ruleset and editing pf.conf are **excluded**. U5's `com.lockstep.pf`
    LaunchDaemon (`pfctl -E -f /etc/pf.conf` at each boot) and its rollback line were themselves main reloads →
    **withdrawn**. Only anchor-scoped loads/flushes and an options-only load remain candidates, each to be demonstrated.
11. **Comparison** (§6): A′ uid rules in a `com.apple/100.lockstep` child + lo0 un-skipped; A″ the same without
    un-skipping (fails: host unprotected); B vzNAT/vmnet with bridge filtering (Lima keeps its user-mode NIC → guest-root
    bypass; backend migration; changes DNS/ICMP); C2 egress policy inside the user-mode network stack (sound, but new
    software). NetworkExtension and soft controls rejected.
12. **Recommended mechanism: A′, unqualified.** The least complex candidate that could satisfy the boundary without new
    software, conditional on two facts E-U6A-1 measures: a `com.apple/*` child is loaded, reached (evaluation counters)
    and left alone; lo0 can be un-skipped by an options-only load that changes nothing else, and stays so (or is
    detectably re-skipped).
13. **DNS / ICMP**: unchanged under A′ — D6-SEC-4 (DNS residual) and D6-SEC-3 (ICMP residual) as recommended. B/C2
    would change them; not proposed; no residual expanded.
14. **Reboot/restore** (§5 Q9): pf is rebuilt at boot without Lockstep; a root LaunchDaemon must re-apply the child and
    the lo0 option afterwards; ordering is not guaranteed, so the design is fail-closed (attestation refuses until both
    are present — fixtures M2, M4, M8, M9).

## Next security decision

15. **D6-SEC v3** (`d6-sec-v3.md`): Part 1 (account, shared tree, release, sudoers) ready; Part 2 (network) BLOCKED on
    E-U6A-1; attestation extension for the child placement designed (§D), deliberately not built (R-U3-2 unchanged).
16. **Remaining privileged operations**: E-U6A-1 (probe child load/flush; two options loads; pfctl reads) → Part 1 →
    Part 2 (child, lo0 option, LaunchDaemon, snapshot helper) → D-11.
17. **Effects on other VMs** (§G): none from Part 1 or stage A by design; stage B/Part 2 filter lo0 traffic (no blocking
    rule but the boundary uid's); InternetSharing's references and rules never reloaded. A5 adds/removes one throwaway VM
    network of the owner's choosing.
18. **Rollback preconditions**: S0 snapshot (full effective state, `e-u6a-1-snapshot.sh`); restore files generated from
    S0 and parse-checked; B1 proves the restore file is a no-op before B2 relies on it; every restore verified by an empty
    diff against S0. Not yet verified on the host (that is the experiment).
19. **D-11** (`d11-plan.md`): all mandatory tests kept; V0d built; V1b placement, V1c lo0, V16 preservation, V10 reboot
    (fail-closed then restored), V11b re-skip specified for A′.
20. **Owner decision requested: authorize E-U6A-1 as one attended session (~45 min, owner at the keyboard, no
    installation), per `d6-sec-v3.md` §E.** Its decision rule selects A′ (→ D6-SEC v4 installation for decision) or a C2
    architecture amendment.

## Integrity

21. **Tests**: `scripts/check --integration` on the final code — **all six steps PASSED: format, lint, build, unit
    1131, no-live-model guard, integration 774 + backup/restore** (`.local/evals/phase-06-u6/u6a-check-2.log`; it ran
    every boundary and effective-policy fixture listed here); `check-capsule-boundary` 133/133
    (`.local/evals/phase-06-u6/u6a-boundary-3.log`); `check-sudoers-env` 25/25 (`u6a-sudoers-4.log`);
    `check-host-boundary-effective-u6a` 12/12 (in the check; M1–M10 incl. the recorded limitation M10: the Lockstep
    attestation does not detect removal of other services' anchors — that is V16's job); earlier effective-policy,
    helper, template fixtures in the check. Phase 5 real-VM regressions not rerun (no VM-path change in 6A; the U5
    77/77 stands).
22. **Host inspections and external accesses**: `pf-investigation.md` §7 (all unprivileged, read-only; no `pfctl`).
23. **Privileged changes: none.** No sudo on the host, no account, directory under `/Users/Shared`, sudoers, LaunchDaemon,
    anchor or option. The Lockstep service and helper untouched. Brigid capsules untouched.
24. **Real-provider usage: zero.**
25. **Blockers and limitations**: the `lo0` skip's owner and persistence; `pfd`/InternetSharing behaviour toward a
    foreign `com.apple/*` child; Apple's `pfctl -O` semantics; the child-placement attestation (not built); macOS-sudo
    confirmation of the environment (D-11 V0d); A′'s residual dependence on lo0 filtering host-wide; C2 if A′ fails.
26. **Readiness**: attended installation — **not ready**; attended characterization E-U6A-1 — **ready**.
