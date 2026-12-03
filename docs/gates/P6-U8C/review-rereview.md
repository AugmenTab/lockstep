# Update 8C — re-review of the corrections

**Date:** 2026-11-28.
**Reviewer:** an independent, read-only agent, given `review-findings.md` and the code at `8ad26e5`. It ran no tests and
edited nothing.

**Result:** no HIGH finding remains open, and the claim "R1 is resolved in code" holds. The reviewer traced the path
end to end:
- `scripts/service boundary_args`;
- `boundaryFromEnvironment` and `attestThroughRunner`;
- `handle_runner attest-boundary`, then `execute_attest`, then `capsule_admission_decision`, the same function as the
  per-run gate.

The real-Mac qualification stays BLOCKED until installation.

**Fixes the reviewer verified:**
- **VERIFIED:** L1, L2, L3, L4, L6, L7, L8, L9, L12, L13, L14, A1, A2, A3, A4, A5, P1, P2, P3, P4, P6, P14b, T1, T2.
- **Spot-checked:** L16, L17, L18, L21.
- **PARTLY:** L5. Start handled it; resume had no recovery check. That is N2, now fixed.

**New findings** (none HIGH, none a false pass):

| # | Sev | Finding | Disposition (commit after `8ad26e5`) |
|---|---|---|---|
| N1 | LOW | A BLOCKED V19 still probed B's port through the gateway (a vacuous line). | **Fixed.** `b_port` is cleared on both BLOCKED branches. |
| N2 | LOW | `resume` did not look for recovery lines after the reboot, and printed no NEXT. | **Fixed.** `RECOVERY REQUIRED` under `post-reboot/` makes the result FAIL with the command named; one NEXT line is printed. |
| N3 | LOW | In the container the binaries are chosen by the newest modification time, while the lifecycle records the exact `stack path` roots. | **Open, LOW.** A mismatch fails closed (`d11_binaries_refusal`). It is not deterministic when other build roots are newer. |
| N4 | LOW | The quiet-host check was not repeated just before the policy-loss fault. | **Fixed.** Stage 7 refuses the fault (V11, V11b and the rest NOT_RUN) while any host agent of the boundary user other than d11a's or d11b's runs. |
| N5 | LOW | V11e was MEASURED for any V11m result other than `open`. | **Fixed.** MEASURED only for `refused` or `unreachable`; otherwise INCONCLUSIVE. |
| N6 | INFO | Build and binary stops: stage `refused`, exit 1, sometimes no NEXT. | Open, cosmetic. |
| N7 | INFO | The helper still refuses `issued` more than 10 s in the future; a container clock that far ahead holds the work. | Open. It fails closed (residual 16 / A2). |
| N8 | INFO | With another package's v4.2 installed, the first refusal may ask for `personal-site-preview-1`. | Open, cosmetic. |
| N9 | INFO | `abandon` and `resume` take no lock. | Open, INFO. |

These corrections touch only the on-Mac operator tools: `check-d11-host` and `d6-sec-qualify`. They were checked with
`bash -n` and the full regression of the final commit (see the return packet).
