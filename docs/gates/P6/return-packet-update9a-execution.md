# Return: Phase 06 Update 9A — attended qualification execution (stopped for the Planner)

## Bottom line

**D6-SEC v4.2 is INSTALLED and verified on the host. D-11 has NOT run.**

The owner ran the attended `scripts/capsule/d6-sec-qualify start` at revision `b42454f`. It installed exactly package
`8ad26e5` and then stopped before D-11 (stage `refused`, exit 65). The cause was one Apple per-user agent of the
boundary user that the approved exception does not cover: `/usr/libexec/secd`. The owner chose to stop and return to
the Planner rather than widen the exception.

- **Nothing else changed.** There was no reboot, and no owner VM, container or Brigid capsule was touched.
- **Not accepted:** Phase 06 and D-11. Caesura was not started.

Two findings need a Planner decision:

| ID | Finding | Blocks |
|---|---|---|
| **F-U9A-1** | The packaged installer refuses on **any** process of `_lockstep_capsule`, with no agent exception. | Each installation from a host where the agents are running |
| **F-U9A-2** | launchd starts a **fourth** Apple agent for the boundary user, `secd`, beside the three that are exempted. | D-11 (the lifecycle's pre-D-11 check, and probably D-11's own fault gates) |

## 1. What ran (2026-12-01, boot session `4E42D85C-…`, unchanged)

| Qualification | Result | Cause |
|---|---|---|
| `q-20261201t011110z-0f900a` | stage `failed`, exit 1; nothing installed | Run through Claude Code's `!` prefix, which gives no terminal. `sudo` could not prompt ("a terminal is required"), so the installer never started (there is no `install/` directory). The closing message "the Update 8 installation was restored and verified" is **inaccurate**: the lifecycle reads sudo's own exit 1 as the installer's exit 1 (**F-U9A-3**, minor, about the message only). |
| `q-20261201t011456z-2dd4ab` | stage `refused`, installer exit 65; nothing changed | The installer's precondition (`scripts/capsule/d6-sec-update8b-install:245`) refused: "a process of _lockstep_capsule is running". The only such processes were the three agents (`distnoted`, `lsd`, `cfprefsd`). See **F-U9A-1**. |
| `q-20261201t012301z-274234` | **v4.2 installed and verified**; then stage `refused` before D-11 (exit 65) | The owner first ran `sudo launchctl bootout user/401`, the fallback from the Update 9 return §3, and `ps -U 401` printed nothing. The installation then completed. Its smoke test made launchd start **four** agents at 01:26:40Z, including `/usr/libexec/secd`. The lifecycle's `host_quiet_refusal` refused on secd. See **F-U9A-2**. |

### The installation, from `q-20261201t012301z-274234/install/install.log` (sealed, verified)

- **Package:** staged and byte-identical to package commit `8ad26e5`.
- **Preconditions:** held on Update 8 (rules `bbbc46f5…`, release `7ccdcdb0…`, enforcement passing). Backups are in `/var/db/lockstep-update8b/previous-20261201T012610Z`.
- **Runtime release:** `u8b-8ad26e5`, sha256 `3c8ee8ae3b03e3df40d262f76db0f362d1ba530c79f11d592d5927313d5709c5`.
- **Child `com.apple/100.lockstep`:** 6 rules, rules-sha256 `ba644750adbcd6c10a9289a762c477c59fe57d19e0638231a6b059a6e005bf21`. There is no translation, and the table is unchanged.
- **Results:**
  - attestation PASS and enforcement check PASS;
  - the host reaches `https://www.apple.com` (200);
  - the owner container `personal-site-preview-1` reaches it too;
  - **capsule-control smoke: VERDICT PASS** (pass 8, fail 0, measured 2).
- **The lifecycle's own identity check** passed: exactly this package's rules, release and root helpers (`installed-identity.txt`, in the record).

The installed state is now **v4.2**. The next `start` records it as "already installed" and does not reinstall.

## 2. F-U9A-1: the packaged installer's refusal is as broad as the 8C refusal was

`d6-sec-update8b-install:245`:

```sh
"$ps" -A -o uid= | awk -v u="$uid" '$1 == u' | grep -q . && refuse "a process of $bu is running (a boundary capsule?)."
```

F-U9-1 and Update 9A corrected the same narrowness in the lifecycle and in D-11, but **not here**. The installer is a
file of the frozen package (manifest digest), and Update 9A's scope was "preserve the exact package". I did not find
this line during Update 9/9A, and neither did either review.

**Workaround used (owner, attended):** `sudo launchctl bootout user/401` immediately before `start`. It removes only the
boundary user's launchd session (its on-demand Apple agents). It worked: preconditions held, the install completed,
and nothing else was affected.

**Consequence:** any future installation, for example after a rollback, needs that workaround or a package amendment.

## 3. F-U9A-2: launchd also starts `secd` for the boundary user

After the smoke test, `_lockstep_capsule` had exactly these processes (all parent pid 1, launchd; read-only
`live-identity-after-install.txt`):

| pid | Executable | Signing identity (`codesign`, anchor Apple Root CA) | Exempt today |
|---|---|---|---|
| 37544 | `/usr/sbin/distnoted agent` | `com.apple.distnoted` | yes |
| 37545 | `/usr/libexec/lsd` | `com.apple.lsd` | yes |
| 37546 | `/usr/sbin/cfprefsd agent` | `com.apple.cfprefsd` | yes |
| 37547 | `/usr/libexec/secd` | `com.apple.secd` (verified with `anchor apple and identifier "com.apple.secd"`) | **no** |

`secd` is Apple's per-user Security/keychain agent. The Update 9 baseline (2026-11-30) did not show it, so it either
exited later or was not started then. Whether it appears seems to depend on what the boundary user's processes do.

**Effect:** the lifecycle refuses before D-11, which is correct under the approved exception. If the owner boots it out
and starts again, D-11's own capsules may make launchd start it again. D-11's fault gates would then defer V11/V11b,
and the run would end **BLOCKED** (exit 4) after about 1.5 h. This is likely but **not demonstrated**.

**Owner's decision (2026-12-01):** stop and return to the Planner rather than exempt `secd` without Planner approval.

## 4. Planner decisions requested

1. **F-U9A-2: the agent set.** Should the boundary user's verified Apple agents include `secd`, with the same rule: exact path and `codesign` identity `com.apple.secd`?
   - The alternative is a principled rule, such as any process launchd starts as an Apple platform binary in the boundary user's per-user domain. That is broader and needs a design.
   - **Recommendation:** add `secd` explicitly, verified the same way. Also record the boundary user's full process table at each D-11 gate (this is already kept as `work/fault-gate-*`), so that any further agent is caught as evidence rather than as a silent pass.
2. **F-U9A-1: the installer.** Choose one:
   - (a) accept the attended `launchctl bootout user/401` precondition as the operational procedure for installations;
   - (b) authorize a package amendment that gives the installer the same verified-agent exception. This changes the package identity and needs re-review.
   - **Recommendation:** (a). v4.2 is already installed, so this only matters for a reinstall.
3. **F-U9A-3 (minor):** correct the lifecycle message when `sudo` itself fails before the installer runs.
4. **The rerun.** Once (1) is decided, the owner runs `sudo launchctl bootout user/401` and then `scripts/capsule/d6-sec-qualify start`. v4.2 is not reinstalled. The run goes on to D-11, the observations and the reboot instruction.

## 5. Current host state

- **Installed:** v4.2 (`u8b-8ad26e5`; rules `ba644750…`); attested and enforcing at installation.
- **Rollback:** the Update 8 backup is kept (root only), and `sudo scripts/capsule/d6-sec-rollback` is unchanged.
- **Boundary user:** the four Apple agents above. No capsule is running.
- **Lockstep:** stopped by the lifecycle (step 2: control pane, helper and service). Restart it if needed.
- **No reboot,** and no change to InternetSharing, the firewall, owner VMs or containers, except as recorded by the installer's own network checks.

## 6. Evidence (`.local/evals/phase-06-u8c/`, credential-safe exports in `exports/`)

| Archive | sha256 |
|---|---|
| `q-20261201t012301z-274234-evidence.tar.gz` (the installation) | `a92ec3bb37ec5eadf27ec8bcc92a28dddb9b30608d223c2d62cd47355e131920` |
| `q-20261201t011456z-2dd4ab-evidence.tar.gz` (the installer's refusal) | `059ba82925a14484ebfcdc26d97ee740c08e63ab4ab5d778b25bbeb108e21514` |
| `q-20261201t011110z-0f900a-evidence.tar.gz` (no terminal) | `970fa59551d8e60af9a91f03bff4843744a2993ebe0508e85354538f3595ce9d` |

The boundary process tables are in `.local/evals/phase-06-update9a/`: `live-identity.txt` (before) and
`live-identity-after-install.txt` (after).
