#!/bin/bash
# E-U6A-1 stage B (attended only; NOT run in Update 6A): writes the two options-only files from the BEFORE snapshot
# S0, so that an options load (`pfctl -O -f`, which in pfctl's lineage also loads every limit and timeout the file
# leaves out at its default, and the hostid) restates EVERY value S0 measured:
#   OUT/lo0-reskip.pf  all S0 timeouts, limits, hostid, debug level, and `set skip on lo0`  (B1, and the RESTORE)
#   OUT/lo0-unskip.pf  the same without the skip line                                          (B2)
# Unprivileged (reads S0's text only; the snapshot directory is root's, so the files go to a separate OUT-DIR, which
# must not exist yet). Stops if S0 holds a value it cannot restate.
#
#   docs/gates/P6-U6A/files/e-u6a-1-options.sh S0-DIR OUT-DIR
set -u
s0=${1:?usage: e-u6a-1-options.sh S0-DIR OUT-DIR}
out=${2:?usage: e-u6a-1-options.sh S0-DIR OUT-DIR}
for f in timeouts.txt limits.txt info-v.txt compare.txt; do
  [ -s "$s0/$f" ] || { echo "e-u6a-1-options: $s0/$f missing; take S0 with e-u6a-1-snapshot.sh" >&2; exit 64; }
done
[ ! -e "$out" ] || { echo "e-u6a-1-options: $out exists; give a new directory" >&2; exit 64; }
mkdir -m 0755 "$out" || exit 1
body=$out/options-body.pf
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
# No interface but lo0 may be skipped in S0 (else stop: the files below would change another interface's skip).
# (Update 7: lo0 itself may be skipped or not; D-11 V11b generates its re-skip file from a snapshot with lo0 filtered.)
[ "$(sed -n '/^== skipped interfaces$/,/^== /p' "$s0/compare.txt" | grep -F '(skip)' | grep -c -v '^lo0 (skip)')" = 0 ] ||
  { echo "e-u6a-1-options: S0 has a skipped interface other than lo0; stop" >&2; exit 65; }
{ echo "# generated from $s0 (B1 and the restore)"; cat "$body"; echo "set skip on lo0"; } > "$out/lo0-reskip.pf"
{ echo "# generated from $s0 (B2: no skip)"; cat "$body"; } > "$out/lo0-unskip.pf"
echo "e-u6a-1-options: $out/lo0-reskip.pf $out/lo0-unskip.pf (parse each first: sudo pfctl -n -O -f FILE)"
