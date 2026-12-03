#!/bin/bash
# E-U6A-1 (attended only; NOT run in Update 6A): a read-only snapshot of the EFFECTIVE pf state, for before/after
# comparison. Only pfctl -s / -T show reads (the owner's sudo). No rule, option, anchor, table or interface changes.
#
#   sudo docs/gates/P6-U6A/files/e-u6a-1-snapshot.sh OUT-DIR
#
# OUT-DIR/compare.txt  everything that must be byte-identical before and after (no counters, no ages): status,
#                      enable holders, hostid/checksum, main translation and filter rules, every anchor recursively
#                      with its rules and NAT, every table's CONTENTS (main and every anchor), dummynet, OS
#                      fingerprints, skipped interfaces, timeouts and limits.
# OUT-DIR/timeouts.txt, limits.txt, info-v.txt  raw, for e-u6a-1-options.sh (the stage B files restate ALL of them).
# OUT-DIR/counters.txt the probe's evaluation counters and lo0's statistics (expected to move).
set -u
out=${1:?usage: e-u6a-1-snapshot.sh OUT-DIR}
[ "$(id -u)" = 0 ] || { echo "e-u6a-1-snapshot: run with sudo (pfctl reads need root)" >&2; exit 64; }
[ ! -e "$out" ] || { echo "e-u6a-1-snapshot: $out exists; give a new directory" >&2; exit 64; }
mkdir -m 0755 "$out" || exit 1
pf=/sbin/pfctl
q() { "$pf" "$@" 2>&1 | grep -v -e '^No ALTQ support in kernel' -e '^ALTQ related functions disabled'; }
q -s timeouts > "$out/timeouts.txt"
q -s memory > "$out/limits.txt" # Apple's pfctl names the limits "memory" (no "-s limits")
q -v -s info > "$out/info-v.txt"
# every anchor, recursively (-v -s Anchors), plus the main ruleset ("")
q -v -s Anchors | sed 's/^ *//' | grep -v '^$' | sort -u > "$out/anchors.txt"
tables() { # ANCHOR-OR-EMPTY: name and contents of each table
  local a=$1 t
  for t in $(if [ -n "$a" ]; then q -a "$a" -s Tables; else q -s Tables; fi); do
    echo "-- table ${a:-main}/$t"
    if [ -n "$a" ]; then q -a "$a" -t "$t" -T show; else q -t "$t" -T show; fi
  done
}
{
  echo "== status"; sed -n '1s/ for .*Debug:/ Debug:/p' "$out/info-v.txt"
  echo "== hostid, checksum"; grep -e '^Hostid' -e '^Checksum' "$out/info-v.txt"
  echo "== references (holders; tokens and ages removed)"; q -s References | awk 'NR > 2 { print $2 }' | sort
  echo "== main translation"; q -s nat
  echo "== main filter"; q -s rules
  echo "== main tables"; tables ""
  echo "== all anchors, recursively"; cat "$out/anchors.txt"
  while read -r a; do
    echo "== rules $a"; q -a "$a" -s rules
    echo "== nat $a"; q -a "$a" -s nat
    echo "== tables $a"; tables "$a"
  done < "$out/anchors.txt"
  echo "== dummynet"; q -s dummynet
  echo "== os fingerprints"; q -s osfp
  echo "== skipped interfaces"; q -v -s Interfaces | grep -F '(skip)' # the flag is printed only with -v
  echo "== timeouts"; cat "$out/timeouts.txt"
  echo "== limits"; cat "$out/limits.txt"
} > "$out/compare.txt"
{
  date -u '+%Y-%m-%dT%H:%M:%SZ'
  echo "== probe rules, verbose (evaluations)"; q -a com.apple/100.lockstep-probe -vs rules
  echo "== lo0"; q -s Interfaces -i lo0 -v
} > "$out/counters.txt"
echo "e-u6a-1-snapshot: $out/compare.txt"
