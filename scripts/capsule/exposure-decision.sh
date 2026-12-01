# shellcheck shell=bash
# Phase 6 Update 9C (F-U9B-4): the preflight's host-network-exposure decision. Sourced by scripts/capsule-preflight;
# checked model-free by scripts/lib/check-preflight-exposure. Pure: it reads its arguments only.
#
# What the check is. scripts/capsule-preflight's host-network-exposure is Phase 5's (VM-1, update 1 §4) listener-
# inventory heuristic: every TCP/UDP listener bound beyond loopback (netstat -anv) is taken as reachable from the
# guest, because in the attended isolation mode (a version 1 configuration: the runtime as the owner) nothing stops
# the guest's user-mode network from reaching the Mac's other addresses. It demonstrates no reachability itself.
#
# What supersedes it, and only where. In boundary-user execution (a version 2 configuration) every guest connection
# leaves the host as the boundary user (the attestation checks each host agent's uid), and D6-SEC v4.2 blocks that
# user's TCP and UDP to every address of the Mac itself ("to (self)") and to every private range, mechanically, in
# the effective pf policy (D-11 V3, V3u, V4, V8, V8b demonstrate it). When that policy is attested in force NOW (the
# same bl_boundary_attest decision the helper's per-run admission and the Supervisor use) the listeners are not
# reachable from the capsule: they are still listed (never suppressed), and nothing is approved for anyone else.
# Without a current attestation (absent, stale, failed or unverified), or in version 1, the heuristic decides exactly
# as before. An incomplete inventory always fails.
#
# bl_exposure_decision V2 BOUNDARY-DECISION INVENTORY LISTENERS -> pass | pass-boundary | fail-inventory | fail-exposure
#   V2                 yes for a version 2 (boundary-user) configuration, anything else otherwise
#   BOUNDARY-DECISION  bl_boundary_attest's decision line: pass | fail CODE | unverified
#   INVENTORY          ok | uncollected (a netstat failed) | refused (lan-exposure refused the listing's format)
#   LISTENERS          none (nothing exposed, or every listener in the owner's valid exception) | exposed
bl_exposure_decision() {
  case $3 in ok) ;; *) echo fail-inventory; return 0 ;; esac
  case $4 in none) echo pass; return 0 ;; exposed) ;; *) echo fail-exposure; return 0 ;; esac
  if [ "$1" = yes ] && [ "$2" = pass ]; then echo pass-boundary; else echo fail-exposure; fi
}
