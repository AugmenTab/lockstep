#!/bin/bash
# E-U6A-1 stage B2 (attended): the owner runs this in the foreground of their own terminal, under sudo, and watches it.
#
#   sudo docs/gates/P6-U6A/files/e-u6a-1-b2.sh EVIDENCE-DIR [MINUTES]      (MINUTES 1..10, default 10)
#
# EVIDENCE-DIR holds S1/ (baseline snapshot) and S1-opts/lo0-{reskip,unskip}.pf (e-u6a-1-options.sh), with B1 already
# passed (the reskip file shown to change nothing). This script:
#   1. pre-flight, changing nothing: lo0 skipped, live state == S1 (snapshot SB2pre), pfd the sole holder, the
#      loopback workload answering; refuses otherwise;
#   2. asks the owner to type UNSKIP;
#   3. B2: loads lo0-unskip.pf (options only), snapshots SB2a and requires the ONLY difference from S1 to be lo0's skip;
#   4. watches every 30 s until the deadline: lo0 flag (a re-skip is recorded with its time), pf's lo0 pass/block
#      counters, the enable holders, every anchor, InternetSharing's isolation tables, the loopback workload, and an
#      outbound request from an existing OrbStack container (a representative VM network);
#   5. restores with lo0-reskip.pf (the B1-qualified file) at the deadline, on any stop condition, on Ctrl-C and on
#      any other exit, then snapshots SB-restored, requires it to equal S1, and re-checks the workload and VM network.
# Privileged operations: exactly the two documented options loads and pfctl reads. Nothing else. Log: EVIDENCE-DIR/b2.log.
#
# Test hooks (B2_TEST=1, PFCTL, SNAPSHOT) exist for the offline fixture only; sudo's env_reset removes them in real use.
set -u
PATH=/usr/bin:/bin:/usr/sbin:/sbin
here=$(cd "$(dirname "$0")" && pwd)
pf=${PFCTL:-/sbin/pfctl}
snap=${SNAPSHOT:-$here/e-u6a-1-snapshot.sh}
ev=${1:?usage: sudo e-u6a-1-b2.sh EVIDENCE-DIR [MINUTES 1..10]}
minutes=${2:-10}
interval=${B2_INTERVAL:-30}
urls=${B2_URLS:-http://127.0.0.1:8080/ http://127.0.0.1:8082/}
# a representative existing VM's network: an outbound request from an existing OrbStack container (read-only; no
# container or VM is started, stopped or reconfigured)
vm_container=personal-site-preview-1 docker=/usr/local/bin/docker
s1=$ev/S1 reskip=$ev/S1-opts/lo0-reskip.pf unskip=$ev/S1-opts/lo0-unskip.pf log=$ev/b2.log

die() { echo "e-u6a-1-b2: $*" >&2; exit 1; }
case $minutes in [1-9] | 10) ;; *) die "MINUTES must be 1..10" ;; esac
if [ "${B2_TEST:-}" != 1 ]; then
  [ "$(id -u)" = 0 ] || die "run with sudo"
  [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ] || die "run with sudo from the owner's account"
fi
for f in "$s1/compare.txt" "$reskip" "$unskip"; do [ -s "$f" ] || die "$f missing"; done
for d in "$ev/SB2pre" "$ev/SB2a" "$ev/SB-restored" "$log"; do [ ! -e "$d" ] || die "$d exists (one run per evidence dir)"; done

ts() { date '+%H:%M:%S'; }
say() { echo "$(ts) $*" | tee -a "$log"; }
q() { "$pf" "$@" 2>&1 | grep -v -e '^No ALTQ support in kernel' -e '^ALTQ related functions disabled' \
  -e '^pfctl: Use of -f option' -e '^present in the main ruleset' -e '^See /etc/pf.conf' -e '^$'; }
lo0_skipped() { q -s Interfaces -i lo0 -v | grep -q '^lo0 (skip)'; }
lo0_counts() { q -s Interfaces -i lo0 -vv | awk '/Pass:/ { p += $4 } /Block:/ { b += $4 } END { print p + 0, b + 0 }'; }
holders() { q -s References | awk 'NR > 2 { print $2 }' | sort | tr '\n' ' '; }
anchors() { q -v -s Anchors | sed 's/^ *//' | grep -v '^$' | sort -u; }
isotables() {
  local t
  for t in network_isolation_table_v4 network_isolation_table_v6; do
    echo "-- $t"
    q -a com.apple.internet-sharing/network_isolation -t "$t" -T show
  done
}
workload() { # every URL must answer 200 (fetched as the owner, not root)
  local u c bad=0
  for u in $urls; do
    if [ "${B2_TEST:-}" = 1 ]; then c=$(curl -sS -o /dev/null -w '%{http_code}' -m 5 "$u" 2>&1)
    else c=$(sudo -H -u "$SUDO_USER" curl -sS -o /dev/null -w '%{http_code}' -m 5 "$u" 2>&1); fi
    [ "$c" = 200 ] || { say "workload FAILED: $u -> $c"; bad=1; }
  done
  if [ "${B2_TEST:-}" = 1 ]; then c=$(${B2_VMCHECK:-true} 2>&1)
  else c=$(sudo -H -u "$SUDO_USER" "$docker" exec "$vm_container" wget -q --spider -T 5 https://www.apple.com 2>&1); fi
  [ $? = 0 ] || { say "VM network check FAILED ($vm_container): $c"; bad=1; }
  return $bad
}

changed=no restored=no
restore() { # REASON
  [ "$changed" = yes ] && [ "$restored" = no ] || return 0
  restored=yes
  trap '' INT TERM
  say "RESTORE ($1): pfctl -O -f $reskip"
  q -O -f "$reskip" | tee -a "$log"
  if lo0_skipped; then say "lo0 is skipped again"
  else say "!!! lo0 is NOT skipped after the restore. Run by hand: sudo /sbin/pfctl -O -f $reskip"; fi
  if "$snap" "$ev/SB-restored" > /dev/null && diff "$s1/compare.txt" "$ev/SB-restored/compare.txt" >> "$log"; then
    say "RESTORED: SB-restored is identical to S1"
  else
    say "!!! SB-restored differs from S1 or could not be taken (see $log); restore by hand and stop"
  fi
  if workload; then say "after the restore: loopback workload and VM network OK"
  else say "!!! after the restore: the loopback workload or the VM network check fails"; fi
}
stop() { say "STOP: $1"; restore "$1"; exit "${2:-3}"; }

: > "$log"
say "pre-flight (nothing changes): evidence $ev, window ${minutes} min, every ${interval} s"
lo0_skipped || die "lo0 is not skipped now; the S1 premise does not hold"
"$snap" "$ev/SB2pre" > /dev/null || die "pre-flight snapshot failed"
diff "$s1/compare.txt" "$ev/SB2pre/compare.txt" >> "$log" || die "the live state drifted from S1 (diff in $log); no B2"
ref_holders=$(holders) ref_anchors=$(anchors) ref_tables=$(isotables)
[ "$ref_holders" = "pfd " ] || die "enable holders are '$ref_holders', not pfd alone"
workload || die "the loopback workload or the VM network check fails before any change"
set -- $(lo0_counts) # the counter baseline is taken BEFORE the change, so anything B2 causes is counted
p0=$1 b0=$2
say "pre-flight passed: state == S1, holders: pfd, workload: $urls; lo0 counters pass $p0 block $b0"

cat << EOF

  B2 will load ONLY the options in $unskip
  (identical to the B1 file except that it has no 'set skip on lo0'), so pf starts seeing loopback traffic.
  It then watches for ${minutes} min and restores by itself. Ctrl-C at any time restores at once.
  Manual restore, from another terminal, if this one becomes unusable:
      sudo /sbin/pfctl -O -f $reskip

EOF
printf 'Type UNSKIP to start B2 (anything else exits with nothing changed): '
if [ "${B2_TEST:-}" = 1 ]; then read -r answer; else read -r answer < /dev/tty; fi
[ "$answer" = UNSKIP ] || die "not confirmed; nothing changed"

trap 'restore "unexpected exit"' EXIT
trap 'stop "interrupted by the owner" 130' INT TERM
changed=yes
t0=$(date +%s)
deadline=$((t0 + minutes * 60))
say "B2 START: pfctl -O -f $unskip"
q -O -f "$unskip" | tee -a "$log"
lo0_skipped && stop "lo0 is still skipped after the unskip load (B-: -O does not reconcile skips)" 2
"$snap" "$ev/SB2a" > /dev/null || stop "SB2a snapshot failed"
d=$(diff "$s1/compare.txt" "$ev/SB2a/compare.txt")
printf '%s\n' "-- diff S1 SB2a" "$d" >> "$log"
[ "$(printf '%s\n' "$d" | wc -l | tr -d ' ')" = 2 ] && [ "$(printf '%s\n' "$d" | sed -n 2p)" = "< lo0 (skip)" ] ||
  stop "SB2a differs from S1 beyond lo0's skip flag (diff in $log)"
say "SB2a: the only difference from S1 is lo0's skip flag"

reskipped=""
while [ "$(date +%s)" -lt "$deadline" ]; do
  sleep "$interval" &
  wait $!
  el=$(($(date +%s) - t0))
  if lo0_skipped; then
    flag=SKIPPED
    [ -n "$reskipped" ] || { reskipped=$(ts); say "lo0 RE-SKIPPED by another actor (first seen $reskipped, t+${el}s)"; }
  else flag=unskipped; fi
  set -- $(lo0_counts)
  say "t+${el}s lo0 $flag; pf on lo0: pass +$(($1 - p0)) block +$(($2 - b0)) packets"
  [ "$2" -le "$b0" ] || stop "pf blocked loopback packets (no blocking rule was expected)"
  [ "$(holders)" = "$ref_holders" ] || stop "enable holders changed: '$(holders)'"
  [ "$(anchors)" = "$ref_anchors" ] || stop "the anchor set changed"
  [ "$(isotables)" = "$ref_tables" ] || stop "InternetSharing's isolation tables changed"
  workload || stop "loopback workload or VM network check failed"
done
set -- $(lo0_counts)
say "window over: lo0 re-skipped: ${reskipped:-no}; pf saw $(($1 - p0)) loopback packets, blocked $(($2 - b0))"
[ "$(($1 - p0))" -gt 0 ] || say "NOTE: pf counted no loopback packets while un-skipped"
restore "end of the ${minutes}-minute window"
trap - EXIT
grep -q '^.\{9\}RESTORED:' "$log" && grep -q '^.\{9\}after the restore: loopback workload and VM network OK' "$log" || exit 3
