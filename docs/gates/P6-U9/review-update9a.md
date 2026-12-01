# Update 9A: independent review of the F-U9-1 corrections

Two independent, read-only reviewers looked at the corrections. Neither ran anything privileged.

| Pass | Commit reviewed | Result |
|---|---|---|
| Review | `8d48a10` | 1 HIGH, 1 MEDIUM, 6 LOW |
| Re-review | `ec128c8` | no HIGH or MEDIUM, 3 LOW |
| Final code | `011c184` | all fixed except L6, which is recorded as a residual |

## Review findings

| ID | Finding | Disposition |
|---|---|---|
| H1 | The V11b gate could fail open. It used `x=$(fault_exposure_now 2) && [ -n "$x" ]` under `pipefail`, so a SIGPIPE from `head -n 3` with 4 or more exposed processes, or a status of 1 from the exposure function, made the `&&` false. The re-skip then ran with the exposure present. | **Fixed** in `ec128c8`. Both gates now decide by the output alone (`x=$(…); [ -n "$x" ]`). `fault_exposure_now` reads with `awk 'NR <= 3'` and always returns 0. Test L4g runs the extracted gate under `pipefail` with 5 exposures and with the UNAVAILABLE path. |
| M1 | The V11 gate came before `sudo_stage 7`, an attended prompt that can wait indefinitely. V11b's gate likewise came before its authentication. | **Fixed** in `ec128c8`. A second exposure check now runs after the authentication; for both V11 and V11b, only `enforce_off` lies between that check and the loss (S2a). |
| L1 | If bash 3.2 cannot create the here-string's temporary file, the line is skipped, which fails open. | **Fixed** in `ec128c8` and `011c184`. A split that fails keeps the line. Every non-empty line must be judged, or the result is UNAVAILABLE. Test L4h. |
| L2 | The VM-service allowance counted host-agent processes, not distinct instances. | **Fixed** in `ec128c8`: at most one VM service per distinct running D-11 instance. Test L4e. |
| L3 | The own-capsule exemption covered any process whose argv contained the capsule directory. | **Fixed** in `ec128c8` and `011c184`. Only Lima's two exact shapes qualify: `limactl hostagent --pidfile …/lockstep-I/ha.pid …`, anchored on the executable, and `ssh: …/lockstep-I/ssh.sock [mux]`. Test L4e. |
| L4 | Messages: a declined sudo is not BLOCKED, and the deferral reason in the noninteractive path was wrong. | **Fixed** in `ec128c8`. |
| L5 | The baseline's boundary-process facet came back empty when `ps` failed. | **Fixed** in `ec128c8`: it is now UNAVAILABLE, which counts as a workload. |
| L6 | `codesign` calls have no time bound. | **Residual.** A hang only stalls the run; it never passes anything. Bounding the call would remove the function seam the tests use. |

## Re-review findings

| ID | Finding | Disposition |
|---|---|---|
| RL1 | A declined sudo at V11b recorded only NOT_RUN, so it was classed as a deferral and the run became BLOCKED. Before the fix it was FAILED. | **Fixed** in `011c184`: `sudo_stage V11b` records `BLOCKED SUDO`. Test L10. |
| RL2 | The host-agent shape could be embedded inside another command. | **Fixed** in `011c184`: anchored on the first word. Test L4e. |
| RL3 | No test exercised the split's fail-closed paths. | **Fixed** in `011c184`: test L4h. |

The re-review also confirmed that no privileged package file changed and that `q_d11_disposition`, `q_final` and the inventory are unchanged. It confirmed that the suite runs on bash 3.2.57.

**Residual:** in the noninteractive path, V11b relies on the restoration proof made at stage 7.
