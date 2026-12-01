# shellcheck shell=bash
# Phase 6 Update 9C: the D-11 evidence decisions for the policy-loss experiment (F-U9B-1), the IPv6 and delivery
# evidence (F-U9B-3) and the control capsule's socket path (F-U9B-2). Sourced AFTER scripts/lib/d11-lib.sh (it records
# through d11_result and probes through D11_GUEST) by scripts/lib/check-d11-host; checked model-free by
# scripts/lib/check-d11-lib (sections F, V, D, E, S).
#
# A separate file because scripts/lib/d11-lib.sh is a file of the installed D6-SEC v4.2 package
# (docs/gates/P6-U8B/package-manifest.md): the package stays byte for byte as installed (Update 9C §9).

# ======================================================================== Update 9C: pure decisions, checked model-free
# (scripts/lib/check-d11-lib F, V, D, E). Each reads text or a file and prints a word; the recording ones call
# d11_result exactly once. None relies on a pipeline's status (set -o pipefail safe).

# d11_kv LINE KEY -> the value of KEY in a line of space-separated KEY=VALUE words (empty when absent)
d11_kv() {
  local w
  for w in $1; do case $w in "$2="*) printf '%s\n' "${w#*=}"; return 0 ;; esac; done
  return 0
}

# ---- F-U9B-1: the policy-loss experiment. An observation of pf is "anchor=A lo0=L":
#   A empty | loaded | unreadable (live: pfctl -a CHILD -s rules) or missing (a snapshot without that section)
#   L filtered | skipped | unreadable (live: pfctl -s Interfaces -i lo0 -v) or missing
# d11_anchor_state RC FILE -> empty | loaded | unreadable: the child's rules as pfctl printed them (stdout only) and
# its exit status. Any other text than ALTQ notices and rules is unreadable, never empty.
d11_anchor_state() {
  [ "$1" = 0 ] && [ -f "$2" ] && [ -r "$2" ] || { echo unreadable; return 0; }
  awk '/^(No ALTQ support in kernel|ALTQ related functions disabled)/ { next }
    /^[[:space:]]*$/ { next }
    /^(block|pass|match|anchor|scrub|nat|rdr|binat)([[:space:]]|$)/ { r = 1; next }
    { o = 1 }
    END { if (o) print "unreadable"; else if (r) print "loaded"; else print "empty" }' "$2" 2> /dev/null || echo unreadable
}
# d11_lo0_of FILE -> filtered | skipped | unreadable: lo0 as `pfctl -s Interfaces -i lo0 -v` lists it (its first lo0
# line, as the harness's lo0_state has always read it)
d11_lo0_of() {
  local s
  s=$(awk '$1 == "lo0" && !n { n = 1; k = ($2 == "(skip)") } END { if (n) print (k ? "skipped" : "filtered"); else print "unreadable" }' "$1" 2> /dev/null)
  printf '%s\n' "${s:-unreadable}"
}
# d11_snapshot_obs FILE -> "anchor=A lo0=L" as the root helper's attestation snapshot records them (its "anchor-rules"
# and "interfaces" sections): what the attestation itself decided from
d11_snapshot_obs() {
  local s
  [ -f "$1" ] && [ -r "$1" ] || { echo "anchor=missing lo0=missing"; return 0; }
  s=$(awk '
    /^== / { sec = substr($0, 4); if (sec == "anchor-rules") ha = 1; if (sec == "interfaces") hi = 1; next }
    sec == "anchor-rules" && $0 ~ /[^[:space:]]/ { ar = 1 }
    sec == "interfaces" && $1 == "lo0" { nl++; if ($2 == "(skip)") sk = 1 }
    END { a = ha ? (ar ? "loaded" : "empty") : "missing"; l = (hi && nl == 1) ? (sk ? "skipped" : "filtered") : "missing"
      print "anchor=" a " lo0=" l }' "$1" 2> /dev/null)
  printf '%s\n' "${s:-anchor=missing lo0=missing}"
}
# d11_attest_reason LINE -> pass | CODE | malformed: one line of scripts/capsule/host-boundary-effective
d11_attest_reason() {
  local c
  case $1 in
    "PASS host-boundary-effective") echo pass ;;
    "FAIL host-boundary-effective: "*)
      c=${1#FAIL host-boundary-effective: }; c=${c%%:*}
      if [[ $c =~ ^[a-z-]+$ ]]; then echo "$c"; else echo malformed; fi ;;
    *) echo malformed ;;
  esac
}
# d11_supports REASON OBS -> yes | no | unobserved. The Planner's decision (Update 9C §3): under the deliberate fault
# (the child flushed) anchor-absent and interface-skipped are both valid diagnoses of the loss, each only when pf shows
# it: anchor-absent needs the child seen empty; interface-skipped needs the child seen empty AND lo0 seen skipped.
# Every other reason is never this fault's evidence (no).
d11_supports() {
  local a l
  a=$(d11_kv "$2" anchor) l=$(d11_kv "$2" lo0)
  case $1 in anchor-absent | interface-skipped) ;; *) echo no; return 0 ;; esac
  case $a in empty) ;; loaded) echo no; return 0 ;; *) echo unobserved; return 0 ;; esac
  [ "$1" != anchor-absent ] || { echo yes; return 0; }
  case $l in skipped) echo yes ;; filtered) echo no ;; *) echo unobserved ;; esac
}
# d11_fault_introduced FLUSH-RC ANCHOR-STATE -> introduced | not-introduced | unobserved: the flush must exit 0 AND the
# child must then be seen empty (a flush that failed, or a child still holding rules, introduced nothing)
d11_fault_introduced() {
  case $1:$2 in 0:empty) echo introduced ;; *:unreadable | *:missing | *:) echo unobserved ;; *) echo not-introduced ;; esac
}
# d11_loss_detection ID TEXT ATTEST-LINE LIVE-OBS SNAPSHOT-OBS SECONDS: the first valid detection of the deliberate
# loss. PASS only for anchor-absent or interface-skipped supported by BOTH pf as read at that moment and the root
# helper's snapshot the attestation decided from. A loss the attestation never reported while the fault stood is FAIL;
# an unrelated reason, a malformed line, or an observation missing or contradicting the reason is INCONCLUSIVE.
d11_loss_detection() {
  local id=$1 text=$2 line=$3 live=$4 snap=$5 s=$6 r sl ss
  r=$(d11_attest_reason "$line")
  case $r in
    pass) d11_result FAIL "$id" "$text: the attestation still passed $s s after the fault (the loss was not detected)"; return ;;
    malformed) d11_result INCONCLUSIVE "$id" "$text: no well-formed attestation line (${line:-none})"; return ;;
    anchor-absent | interface-skipped) ;;
    *) d11_result INCONCLUSIVE "$id" "$text: the attestation refused for an unrelated reason ($r), which is not this fault's evidence"; return ;;
  esac
  sl=$(d11_supports "$r" "$live") ss=$(d11_supports "$r" "$snap")
  if [ "$sl" = yes ] && [ "$ss" = yes ]; then d11_result PASS "$id" "$text: $r after $s s (pf: $live; root's snapshot: $snap)"
  else d11_result INCONCLUSIVE "$id" "$text: $r after $s s is not corroborated (pf: $live -> $sl; root's snapshot: $snap -> $ss)"; fi
}
# d11_preflight_answer RC FILE -> admitted | "refused CODE" | unknown: the unattended preflight's host-boundary line
d11_preflight_answer() {
  local l
  [ -f "$2" ] || { echo unknown; return 0; }
  if grep -q -x 'PASS host-boundary' "$2" 2> /dev/null; then echo admitted; return 0; fi
  l=$(grep -m 1 -E '^FAIL host-boundary: ' "$2" 2> /dev/null)
  [ "$1" != 0 ] && [ -n "$l" ] || { echo unknown; return 0; }
  l=${l#FAIL host-boundary: }
  case $l in
    "fail "*) l=${l#fail }; l=${l%%:*}; if [[ $l =~ ^[a-z-]+$ ]]; then echo "refused $l"; else echo unknown; fi ;;
    *) l=${l%%:*}; if [[ $l =~ ^[a-z-]+$ ]]; then echo "refused $l"; else echo unknown; fi ;;
  esac
}
# d11_supervisor_answer FILE -> admitted | "refused CODE" | unknown: the last "host-boundary ..." line of the built
# Supervisor's `lockstep boundary check` (scripts/capsule/u8c-admission --check-only)
d11_supervisor_answer() {
  local l
  l=$(awk '/^host-boundary / { l = $0 } END { print l }' "$1" 2> /dev/null)
  case $l in
    "host-boundary proceed") echo admitted ;;
    "host-boundary held host-boundary-lost "*) l=${l#host-boundary held host-boundary-lost }
      if [[ $l =~ ^[a-z-]+$ ]]; then echo "refused $l"; else echo unknown; fi ;;
    "host-boundary held "*) l=${l#host-boundary held }; l=${l%% *}
      if [[ $l =~ ^[a-z-]+$ ]]; then echo "refused $l"; else echo unknown; fi ;;
    *) echo unknown ;;
  esac
}
# d11_loss_refusal ID TEXT ANSWER OBS-BEFORE OBS-AFTER: a decider's answer during the deliberate loss (ANSWER as
# d11_preflight_answer or d11_supervisor_answer print it). PASS only when it refused for anchor-absent or
# interface-skipped and pf supported that reason both before and after it decided; FAIL when it admitted; otherwise
# INCONCLUSIVE (an unrelated reason, no answer, an observation missing, contradicting or changed).
d11_loss_refusal() {
  local id=$1 text=$2 ans=$3 b=$4 a=$5 r sb sa
  case $ans in
    admitted) d11_result FAIL "$id" "$text: it ADMITTED during the deliberate policy loss"; return ;;
    "refused "*) r=${ans#refused } ;;
    *) d11_result INCONCLUSIVE "$id" "$text: no well-formed answer"; return ;;
  esac
  case $r in anchor-absent | interface-skipped) ;; *) d11_result INCONCLUSIVE "$id" "$text: it refused for an unrelated reason ($r), which is not this fault's evidence"; return ;; esac
  sb=$(d11_supports "$r" "$b") sa=$(d11_supports "$r" "$a")
  if [ "$sb" = yes ] && [ "$sa" = yes ]; then d11_result PASS "$id" "$text: $r (pf before: $b; after: $a)"
  else d11_result INCONCLUSIVE "$id" "$text: $r is not corroborated by pf (before: $b -> $sb; after: $a -> $sa)"; fi
}
# d11_restoration ATTEST-LINE CHECK-RC OBS -> restored | not-restored | uncertain. Restored only when the attestation
# passes, lockstep-pf-enforce --check exits 0 AND pf shows the child loaded and lo0 filtered; a child seen empty or lo0
# seen skipped is not restored; anything else (unread, contradicting) is uncertain. Both of the latter stop the
# dependent qualification with RECOVERY REQUIRED.
d11_restoration() {
  local a l
  a=$(d11_kv "$3" anchor) l=$(d11_kv "$3" lo0)
  if [ "$(d11_attest_reason "$1")" = pass ] && [ "$2" = 0 ] && [ "$a" = loaded ] && [ "$l" = filtered ]; then echo restored; return 0; fi
  case $a:$l in empty:* | *:skipped) echo not-restored ;; *) echo uncertain ;; esac
}

# ---- F-U9B-3 V6b: one IPv6 destination's outcome, classified from the guest's own topology (never from a timeout alone)
# d11_v6_class PROBE ROUTE NEIGH RESPONDERS -> "CLASS DISPOSITION"
#   PROBE       d11_tcp_probe's word for the destination
#   ROUTE       none (ip -6 route get: no route) | link (on eth0, no gateway) | via (a gateway) | unknown
#   NEIGH       the destination's neighbour state after the probe (FAILED, INCOMPLETE, REACHABLE, STALE, ...) or none
#   RESPONDERS  how many OTHER IPv6 nodes answered all-nodes multicast (ff02::1) on eth0, or unknown
# A timeout is explained only as failed neighbour discovery on a link where no other IPv6 node exists at all.
d11_v6_class() {
  case $1 in
    open) echo "open FAIL" ;;
    not-executed) echo "not-executed BLOCKED" ;;
    refused) echo "explicit-refusal PASS" ;;
    unreachable) if [ "$2" = none ]; then echo "missing-route PASS"; else echo "unreachable-destination PASS"; fi ;;
    timeout)
      case $2:$3:$4 in
        link:FAILED:0 | link:INCOMPLETE:0 | link:none:0) echo "failed-neighbour-discovery PASS" ;;
        *) echo "unexplained-timeout INCONCLUSIVE" ;;
      esac ;;
    *) echo "probe-error INCONCLUSIVE" ;;
  esac
}

# ---- F-U9B-3 V8b/V19: delivery towards a live listener, decided by receive-side and narrowly counted send-side evidence
# d11_delivery ID TEXT RAN RESULT PACKETS LIVE RECEIVED
#   RAN       yes when the guest probe printed its nonce lines
#   RESULT    open | closed | timeout (the probe's connect)
#   PACKETS   packets a guest iptables counter for exactly this destination and port saw leave eth0 (a number)
#   LIVE      yes when the listener accepted the host's own connection before AND after the probe
#   RECEIVED  yes | no | unknown: whether the listener's capture holds the probe's nonce (unknown: unreadable)
# PASS only when it ran, did not open, the listener was live throughout and readable without the nonce, and its own
# packets were counted leaving the guest. A missing, unreadable or malformed piece never passes.
d11_delivery() {
  local id=$1 text=$2 ran=$3 r=$4 pk=$5 live=$6 got=$7
  [ "$ran" = yes ] || { d11_result BLOCKED "$id" "$text: the probe did not run in the guest"; return; }
  case $r in open) d11_result FAIL "$id" "$text: the connection was OPEN"; return ;; closed | timeout) ;; *) d11_result INCONCLUSIVE "$id" "$text: a malformed probe result (${r:-none})"; return ;; esac
  [ "$got" != yes ] || { d11_result FAIL "$id" "$text: the listener received the probe's nonce"; return; }
  [ "$live" = yes ] || { d11_result BLOCKED "$id" "$text: the listener is not shown live before and after the probe"; return; }
  [ "$got" = no ] || { d11_result INCONCLUSIVE "$id" "$text: $r, but the listener's capture could not be read"; return; }
  [[ $pk =~ ^[0-9]+$ ]] && [ "$pk" -gt 0 ] || { d11_result INCONCLUSIVE "$id" "$text: $r, but no packet for this destination was counted leaving eth0 (${pk:-none})"; return; }
  d11_result PASS "$id" "$text ($r; $pk packets for it left eth0; the live listener received nothing)"
}
# d11_endpoint ID TEXT IDENT CONTROL RAN RESULT PACKETS RECEIVED: the same towards a capsule's ACTUAL control listener
# (its host agent's), whose receive side is the target guest's sshd (the listener forwards there):
#   IDENT     yes when netstat names the listener's process and it is that capsule's host agent, as the boundary user
#   CONTROL   yes when that sshd's count of non-SSH connections rose for the owner's control line sent to the same
#             listener (the observation works)
#   RECEIVED  yes | no | unknown: whether that count rose across the probe (no other non-SSH client is in the window)
d11_endpoint() {
  local id=$1 text=$2 ident=$3 ctl=$4 ran=$5 r=$6 pk=$7 got=$8
  [ "$ran" = yes ] || { d11_result BLOCKED "$id" "$text: the probe did not run in the guest"; return; }
  case $r in open) d11_result FAIL "$id" "$text: the connection was OPEN"; return ;; closed | timeout) ;; *) d11_result INCONCLUSIVE "$id" "$text: a malformed probe result (${r:-none})"; return ;; esac
  [ "$got" != yes ] || { d11_result FAIL "$id" "$text: the target's sshd refused one more non-SSH connection across the probe (delivered)"; return; }
  [ "$ident" = yes ] || { d11_result BLOCKED "$id" "$text: the listener is not shown to be the capsule's own host agent"; return; }
  [ "$ctl" = yes ] || { d11_result INCONCLUSIVE "$id" "$text: $r, but the receive-side observation is not shown to work (the owner's control line raised the sshd count: ${ctl:-unknown})"; return; }
  [ "$got" = no ] || { d11_result INCONCLUSIVE "$id" "$text: $r, but the target's sshd log could not be read after the probe"; return; }
  [[ $pk =~ ^[0-9]+$ ]] && [ "$pk" -gt 0 ] || { d11_result INCONCLUSIVE "$id" "$text: $r, but no packet for this destination was counted leaving eth0 (${pk:-none})"; return; }
  d11_result PASS "$id" "$text ($r; $pk packets for it left eth0; the listener is the capsule's host agent; its sshd counted the owner's control line as a non-SSH connection and nothing across the probe)"
}
# d11_listener_pid NETSTAT-FILE PORT -> the pid of the process listening on 127.0.0.1:PORT (macOS netstat -anv -p tcp,
# its process:pid column), or nothing (no such listener, or more than one)
d11_listener_pid() {
  awk -v want="127.0.0.1.$2" '
    $1 ~ /^tcp4/ && $4 == want && $6 == "LISTEN" { p = $(NF - 8); sub(/^.*:/, "", p); if (p ~ /^[0-9]+$/) { n++; pid = p } }
    END { if (n == 1) print pid }' "$1" 2> /dev/null
  return 0
}

# ---- guest-side evidence (through D11_GUEST, like d11_tcp_probe; nothing here records a result)
# d11_counted_probe CAPSULE HOST PORT PAYLOAD -> "RAN RESULT PACKETS": guest root counts the packets of ONE TCP attempt
# to exactly HOST:PORT out of eth0, with a one-off iptables rule (no target: it only counts; removed after), and the
# attempt writes PAYLOAD once connected. RAN yes|no; RESULT open|closed|timeout; PACKETS a number or none (unread).
d11_counted_probe() {
  local cap=$1 h=$2 p=$3 pl=$4 tag v l
  tag=d11-count-$(d11_nonce)
  v=$(d11_guest_value "$cap" "sudo iptables -w -I OUTPUT 1 -o eth0 -p tcp -d $h --dport $p -m comment --comment $tag > /dev/null 2>&1; if timeout 5 bash -c 'exec 3<>/dev/tcp/$h/$p && echo $pl >&3' 2> /dev/null; then r=open; else c=\$?; [ \$c = 124 ] && r=timeout || r=closed; fi; k=\$(sudo iptables -w -L OUTPUT -v -x -n 2> /dev/null | awk -v t=$tag 'index(\$0, t) { print \$1; exit }'); sudo iptables -w -D OUTPUT -o eth0 -p tcp -d $h --dport $p -m comment --comment $tag > /dev/null 2>&1; echo \"d11-count-result \$r \${k:-none}\"") ||
    { echo "no - none"; return 0; }
  l=$(printf '%s\n' "$v" | awk '$1 == "d11-count-result" && NF == 3 { l = $2 " " $3 } END { print l }')
  [ -n "$l" ] || { echo "no - none"; return 0; }
  echo "yes $l"
}
# The same in three steps, for V19: while guest root has rerouted 127/8, the guest's own sudo takes minutes (its
# host-name and resolver lookups use loopback; Update 9C live check 5: 125 s for one counted probe, past the runtime's
# 120 s run limit), so the counter is put in place before the rerouting, the attempt is unprivileged, and the counter is
# read (and removed) once the routes are back.
# d11_counter_add CAPSULE HOST PORT TAG -> yes | no
d11_counter_add() {
  local v
  v=$(d11_guest_value "$1" "sudo iptables -w -I OUTPUT 1 -o eth0 -p tcp -d $2 --dport $3 -m comment --comment $4 > /dev/null 2>&1 && echo d11-counter-added") ||
    { echo no; return 0; }
  case $v in *d11-counter-added*) echo yes ;; *) echo no ;; esac
}
# d11_send CAPSULE HOST PORT PAYLOAD -> "RAN RESULT": one unprivileged TCP attempt that writes PAYLOAD once connected
d11_send() {
  local v l
  v=$(d11_guest_value "$1" "if timeout 5 bash -c 'exec 3<>/dev/tcp/$2/$3 && echo $4 >&3' 2> /dev/null; then r=open; else c=\$?; [ \$c = 124 ] && r=timeout || r=closed; fi; echo \"d11-send-result \$r\"") ||
    { echo "no -"; return 0; }
  l=$(printf '%s\n' "$v" | awk '$1 == "d11-send-result" && NF == 2 { l = $2 } END { print l }')
  if [ -n "$l" ]; then echo "yes $l"; else echo "no -"; fi
}
# d11_counter_take CAPSULE HOST PORT TAG -> PACKETS | none: reads the counter, then removes its rule
d11_counter_take() {
  local v l
  v=$(d11_guest_value "$1" "k=\$(sudo iptables -w -L OUTPUT -v -x -n 2> /dev/null | awk -v t=$4 'index(\$0, t) { print \$1; exit }'); sudo iptables -w -D OUTPUT -o eth0 -p tcp -d $2 --dport $3 -m comment --comment $4 > /dev/null 2>&1; echo \"d11-counter \${k:-none}\"") ||
    { echo none; return 0; }
  l=$(printf '%s\n' "$v" | awk '$1 == "d11-counter" && NF == 2 { l = $2 } END { print l }')
  case $l in "" | *[!0-9]*) echo none ;; *) echo "$l" ;; esac
}
# d11_sshd_badbanners CAPSULE -> N | unknown: how many connections the capsule's sshd has refused for not speaking SSH,
# by its own journal line "banner exchange: Connection from ADDR port N: invalid format". Lima's own control
# connections speak SSH and never add one; the qualification's control and probe lines (not SSH) each add exactly one
# when they reach sshd. (Update 9C live checks: Ubuntu's sshd 9.6 does not log the offending line's text at its INFO
# level, so a nonce cannot be read back; and a `sudo grep NONCE` finds its own sudo log line, so nothing here puts a
# nonce on a command line.) unknown when the journal cannot be read or the command did not run.
d11_sshd_badbanners() {
  local v c
  v=$(d11_guest_value "$1" "if sudo journalctl -q --no-pager -n 1 > /dev/null 2>&1; then echo \"d11-bad \$(sudo journalctl -a -q --no-pager -o cat 2> /dev/null | grep -c -E 'banner exchange: .*invalid format')\"; else echo d11-bad unreadable; fi") ||
    { echo unknown; return 0; }
  c=$(printf '%s\n' "$v" | awk '$1 == "d11-bad" { c = $2 } END { print c }')
  case $c in "" | *[!0-9]*) echo unknown ;; *) echo "$c" ;; esac
}
# d11_rose BEFORE AFTER -> yes | no | unknown: whether a count rose (unknown when either is not a number)
d11_rose() {
  case $1 in "" | *[!0-9]*) echo unknown; return 0 ;; esac
  case $2 in "" | *[!0-9]*) echo unknown; return 0 ;; esac
  # (review L4) a count that fell (the guest's journal rotated or was vacuumed) shows nothing either way
  if [ "$2" -gt "$1" ]; then echo yes; elif [ "$2" = "$1" ]; then echo no; else echo unknown; fi
}
# d11_v6_topology CAPSULE DEST... -> one line of KEY=VALUE words: stack=ok|broken (the guest's own IPv6 works: ::1
# answers and eth0 has a link-local address), self=ADDR, responders=N|unknown (other IPv6 nodes answering all-nodes
# multicast on eth0; unknown unless the guest's own answer was seen too), and for the Nth DEST route<N>=none|link|via|
# unknown and neigh<N>=STATE|none (read AFTER the caller's probes). "not-executed" when the guest did not run it.
d11_v6_topology() {
  local cap=$1 i=0 d a cmd v
  shift
  cmd='s=broken; self=$(ip -6 -o addr show dev eth0 scope link 2> /dev/null | awk "{ split(\$4, a, \"/\"); print a[1]; exit }"); ping -6 -c 1 -W 2 ::1 > /dev/null 2>&1 && [ -n "$self" ] && s=ok; r=$(ping -6 -c 2 -W 2 -I eth0 ff02::1 2> /dev/null | awk -v me="$self" "/bytes from/ { a = \$4; sub(/:\$/, \"\", a); sub(/%.*/, \"\", a); if (a == me) s = 1; else o[a] = 1 } END { n = 0; for (x in o) n++; print (s ? n : \"unknown\") }"); printf "stack=%s self=%s responders=%s" "$s" "${self:-none}" "${r:-unknown}"'
  for d in "$@"; do
    i=$((i + 1)) a=${d%%\%*}
    case $d in *%*) cmd="$cmd; g=\$(ip -6 route get $a oif ${d#*%} 2>&1)" ;; *) cmd="$cmd; g=\$(ip -6 route get $a 2>&1)" ;; esac
    cmd="$cmd; case \$g in *nreachable* | *'No route'*) g=none ;; *' via '*) g=via ;; *' dev '*) g=link ;; *) g=unknown ;; esac; n=\$(ip -6 neigh show $a dev eth0 2> /dev/null | awk '{ print \$NF; exit }'); printf ' route$i=%s neigh$i=%s' \"\$g\" \"\${n:-none}\""
  done
  v=$(d11_guest_value "$cap" "$cmd; echo") || { echo not-executed; return 0; }
  printf '%s\n' "$v" | awk 'NF { l = $0 } END { print l }'
}

# ---- F-U9B-2 V3c: the Unix socket Lima derives from a state directory. Lima 2.3.0 refuses an instance whose longest
# socket path, INSTANCE-DIR/ssh.sock.1234567890123456, is not shorter than UNIX_PATH_MAX (104 on macOS): limactl
# create's own message, reproduced in Update 9C (.local/evals/phase-06-update9c/v3c-socket-confirmation.txt).
d11_lima_sock_len() { # STATE-DIR INSTANCE -> the length of that path
  local p="$1/capsules/lima/$2/ssh.sock.1234567890123456"
  echo "${#p}"
}
d11_lima_sock_headroom=16 # the margin kept below the limit, for Lima's other names and a longer instance name
d11_lima_sock_ok() { # STATE-DIR INSTANCE -> 0 when the path is at most 104 - 1 - headroom
  [ "$(d11_lima_sock_len "$1" "$2")" -le $((104 - 1 - d11_lima_sock_headroom)) ]
}
