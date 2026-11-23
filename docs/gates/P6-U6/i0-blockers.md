# Phase 6 Update 6 — I0 stop: three installation blockers (decision request)

- Date: 2026-11-23 (UTC 19:30–19:45). Host: macOS 26.6.2 (25G83), arm64, Lima 2.3.0, Docker 29.4.0.
- Repository: `phase-6` at `3b82eb3`, clean; `b631837..3b82eb3` changes records only.
- **Nothing was changed on the host.** No account, file, sudoers, pf, LaunchDaemon or service change; the Lockstep
  service and helper were left running (they are idle). Evidence: `.local/evals/phase-06-u6/i0-host.log`,
  `i0-pf-conflict.log` (both read-only scripts run by the owner in Terminal), and the Lockstep checks below.
- Per Update 6 §3 I6 ("if the expected anchor cannot be placed without broader changes to Apple's or another
  application's rules, stop and return an exact conflict") and §2 ("the actual runtime and state paths must match the
  D6-SEC package"), installation stopped before I1.

## What was established (I0)

| Item | Finding |
|---|---|
| Lockstep service | `lockstep-service` running, installed commit `d00e26c` (pre–Phase 6) |
| Helper | `control-helper --state .local/control --runner` (pid 90993), idle: every journal start has an end, no queued request or run; last run 2026-11-12 |
| Capsules | `brigid1`, `brigidv`, `vmq1`, `vmv1` running as uid 501 (version 1, attended); not touched |
| Capsule networking | `vmq1` guest: only `eth0` 192.168.5.15/24, default via 192.168.5.2 (Lima user-mode); no vmnet interface. Host agents' arguments include the instance directory (`--pidfile …/lockstep-NAME/ha.pid`): the R-U5-B6 premise holds |
| Free ids | uid/gid 401 free (only 441 `_oahd` used in 401–499) |
| Install targets | none exist (`/usr/local/libexec` absent; no anchor, sudoers drop-in, LaunchDaemons, state) |
| sudoers | `env_reset`; `env_keep` includes `HOME MAIL SSH_AUTH_SOCK` (and locale/terminal vars); no `secure_path` |
| Network now | `en0` 192.168.1.236/24, gateway 192.168.1.254; public IPv6 `2600:1700:197c:4810::/64` on the LAN |

## Blocker 1 — the boundary user cannot reach the package's paths

`/Users/tab` is `drwxr-x---+ tab staff` (macOS default, ACL `group:everyone deny delete`) and
`/Users/tab/personal/lockstep/.local` is `0700`. `_lockstep_capsule` is not in `staff`, so it cannot traverse to
`.local/cvm-boundary`, `.local/cvm-boundary-home` or `.local/cvm-exchange`. Every boundary call would fail (closed).

**Options**

- **(a) Recommended — relocate outside the home:** `/Users/Shared/lockstep/` (root:wheel 0755) holding
  `cvm-boundary` (`_lockstep_capsule:_lockstep_capsule` 0750), `cvm-boundary-home` (0700, the user's) and
  `cvm-exchange` (`tab:_lockstep_capsule` 0750). `/Users/Shared` is 1777 and traversable; it stays inside Docker
  Desktop's default file sharing (needed later for live runs' channel mounts); Lima socket paths stay well under 104
  characters. **Changes:** the sudoers state argument, the version 2 configuration's `runtime-state` and `exchange`
  lines, the D6-SEC §C/§D paths. **No code change** (the paths are configuration). The D-11 helper state can stay in
  `.local/d11-helper` (only the owner reads it).
- (b) Open the home: an ACL `group:_lockstep_capsule allow search` on `/Users/tab`, `.../lockstep`, `.local`.
  Widens the owner's home; not recommended.

## Blocker 2 — loopback is not filtered: `lo0 (skip)` is set

`pfctl -s Interfaces -v` shows `lo0 (skip)` (cleared 2026-09-24; 1 rule reference). `/etc/pf.conf` and Apple's anchor
file contain no `set skip`. pf has been enabled for 21 days by **`pfd`** (pid 66097, the only enable token).

M1 (Update 3) measured guest → host-LAN traffic as a connection on **`lo0`** from the host agent. While lo0 is
skipped, pf evaluates nothing there: the host-LAN protection (N1–N3) cannot hold, and the attestation refuses
(`interface-skipped`). Unattended work would stay held (fail closed) and D-11 V3 would fail.

The skip is a host-wide setting owned by something other than Lockstep (most likely `pfd`'s load of the default
ruleset). Clearing it changes how pf treats **all** loopback traffic on the Mac, and `pfd` may set it again at boot
or on its next reload (which would fail D-11 V10).

## Blocker 3 — a ruleset reload would drop another service's live pf configuration

The loaded main ruleset contains anchors not in `/etc/pf.conf`, inserted at runtime by **InternetSharing**
(`/usr/libexec/InternetSharing`, root, pid 80160):

```
nat-anchor "com.apple.internet-sharing" all / rdr-anchor … / scrub-anchor … / anchor "com.apple.internet-sharing" all
  network_isolation: pass quick on bridge100/101/103 (192.168.138.0/23, .223.0/24, .228.0/24 and ULAs) …
                     block drop quick between <network_isolation_table_v4|v6>
```

`bridge100/101/103` (members `vmenet0/1/3`) are vmnet NAT networks of running VMs that are not Lockstep capsules.
D6-SEC §C installs Lockstep's anchor by adding two lines to `/etc/pf.conf` and **reloading the main ruleset**
(`pfctl -f /etc/pf.conf`, and the `com.lockstep.pf` LaunchDaemon at boot). A reload replaces the main ruleset with the
file's, removing InternetSharing's dynamically inserted anchor references until it re-inserts them, which could
break those VMs' NAT and isolation. That is a change to another component's rules, outside the approved scope.

## What is needed to proceed (owner / Planner)

1. **U6-D1 (Blocker 1):** approve relocation (a) `/Users/Shared/lockstep/…`, or (b).
2. **U6-D2 (Blockers 2–3):** authorize a bounded, attended, reversible **pf characterization** before installation,
   with no Lockstep rules loaded:
   1. Read the InternetSharing isolation tables (`pfctl -a com.apple.internet-sharing/network_isolation -t
      network_isolation_table_v4 -T show`, and v6) — read-only.
   2. Back up `/etc/pf.conf` and the live main ruleset (`pfctl -s nat`, `pfctl -s rules`, `-s Interfaces -v`).
   3. Reload the **unchanged** `/etc/pf.conf` once (`pfctl -f /etc/pf.conf`, never `-d`), then observe for ~2
      minutes: whether `lo0 (skip)` stays or clears; whether the `com.apple.internet-sharing` references return by
      themselves; whether the vmnet VMs and loopback services keep working.
   4. Restore: if InternetSharing does not re-insert its references, restart it
      (`launchctl kickstart -k system/com.apple.NetworkSharing`) and verify they are back.

   From the result, the smallest correct installation is one of:
   - (i) **D6-SEC as packaged.** Possible only if a reload clears the skip, InternetSharing re-inserts itself, and
     `pfd` does not re-skip lo0 at boot (V10 decides). Host-wide effect: pf then evaluates loopback traffic (Apple's
     rules pass it).
   - (ii) **A reload built from the live ruleset**: the boot job inserts Lockstep's anchor line into the current
     main ruleset and keeps InternetSharing's references, rather than loading the file alone. This is a new install
     procedure, so it needs packaging and qualification.
   - (iii) **No viable pf placement**: D-11 stays BLOCKED and Lockstep needs another enforcement point. That is a
     new architecture decision.
3. **U6-D3 (narrowing, optional):** add `!env_keep` to the package's per-command `Defaults!` line, so `HOME`, `MAIL`
   and `SSH_AUTH_SOCK` from the owner never reach the runtime. This is strictly more restrictive than approved.

Until these are decided, nothing further is installed. The Lockstep service and helper stay as they are, and the host
is unchanged.
