#!/bin/bash
# E-U6A-1 stage B (attended only; NOT run in Update 6A): writes the two options-only files from the BEFORE snapshot
# S0, so that an options load (`pfctl -O -f`, which in pfctl's lineage also loads every limit and timeout the file
# leaves out at its default, and the hostid) restates EVERY value S0 measured:
#   S0/lo0-reskip.pf  all S0 timeouts, limits, hostid, debug level, and `set skip on lo0`  (B1, and the RESTORE)
#   S0/lo0-unskip.pf  the same without the skip line                                          (B2)
# Unprivileged (reads S0's text only). Stops if S0 holds a value it cannot restate.
#
#   docs/gates/P6-U6A/files/e-u6a-1-options.sh S0-DIR
set -u
s0=${1:?usage: e-u6a-1-options.sh S0-DIR}
for f in timeouts.txt limits.txt info-v.txt compare.txt; do
  [ -s "$s0/$f" ] || { echo "e-u6a-1-options: $s0/$f missing; take S0 with e-u6a-1-snapshot.sh" >&2; exit 64; }
done
body=$s0/options-body.pf
: > "$body"
# timeouts: "tcp.first   120s" / "adaptive.start  6000 states"
while read -r name value _; do
  [ -n "$name" ] || continue
  v=${value%s}
  case $v in '' | *[!0-9]*) echo "e-u6a-1-options: cannot restate timeout line: $name $value" >&2; exit 65 ;; esac
  echo "set timeout $name $v" >> "$body"
done < "$s0/timeouts.txt"
# limits: "states        hard limit    10000"
while read -r name hard limit value _; do
  [ -n "$name" ] || continue
  { [ "$hard" = hard ] && [ "$limit" = limit ]; } || { echo "e-u6a-1-options: cannot restate limit line: $name $hard $limit $value" >&2; exit 65; }
  case $value in '' | *[!0-9]*) echo "e-u6a-1-options: cannot restate limit line: $name $value" >&2; exit 65 ;; esac
  echo "set limit $name $value" >> "$body"
done < "$s0/limits.txt"
hostid=$(sed -n 's/^Hostid:[[:space:]]*\(0x[0-9a-fA-F]*\).*/\1/p' "$s0/info-v.txt")
[ -n "$hostid" ] || { echo "e-u6a-1-options: no Hostid in S0's info; cannot restate it" >&2; exit 65; }
echo "set hostid $hostid" >> "$body"
debug=$(sed -n '1s/.*Debug:[[:space:]]*\([A-Za-z]*\).*/\1/p' "$s0/info-v.txt" | tr 'A-Z' 'a-z')
case $debug in none | urgent | misc | loud) echo "set debug $debug" >> "$body" ;; *) echo "e-u6a-1-options: unknown debug level '$debug'" >&2; exit 65 ;; esac
# Only lo0 may be skipped in S0 (else stop: the experiment's premise does not hold)
[ "$(sed -n '/^== skipped interfaces$/,/^== /p' "$s0/compare.txt" | grep -c -F '(skip)')" = 1 ] &&
  sed -n '/^== skipped interfaces$/,/^== /p' "$s0/compare.txt" | grep -q '^lo0 (skip)' ||
  { echo "e-u6a-1-options: S0 does not have exactly lo0 skipped; stop" >&2; exit 65; }
{ echo "# generated from $s0 (B1 and the restore)"; cat "$body"; echo "set skip on lo0"; } > "$s0/lo0-reskip.pf"
{ echo "# generated from $s0 (B2: no skip)"; cat "$body"; } > "$s0/lo0-unskip.pf"
echo "e-u6a-1-options: $s0/lo0-reskip.pf $s0/lo0-unskip.pf (parse each first: sudo pfctl -n -O -f FILE)"
