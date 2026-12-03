# shellcheck shell=bash
# Update 8B (B1, B6, B7): the D-11 qualification's result vocabulary, refusal assertions and guest probes. Sourced by
# scripts/lib/check-d11-host and scripts/capsule/capsule-control-smoke; checked model-free by scripts/lib/check-d11-lib.
# Works under `set -uo pipefail` (no assertion relies on a pipeline's status).
#
# Dispositions (Update 8 §8 vocabulary, plus Update 8B's INCONCLUSIVE):
#   PASS               the scenario ran and its evidence supports the claim
#   FAIL               the scenario ran and the claim is false (e.g. a denied path was open)
#   BLOCKED            a prerequisite of the scenario failed, so it could not establish anything
#   NOT_RUN            the scenario was not attempted (an earlier stage stopped, or not applicable)
#   INCONCLUSIVE       it ran, but the outcome does not support either claim (e.g. a timeout where a refusal is due)
#   MEASURED           an observation recorded without a pass/fail claim (accepted residuals, D6-SEC-3/-4)
#   ACCEPTED_RESIDUAL  an owner-accepted residual, observed within its approved scope
#   MANUAL             an owner-attended step still to be done (e.g. V10 reboot): the qualification is not complete
# Verdict (d11_verdict): FAIL if any FAIL; otherwise BLOCKED if any BLOCKED, NOT_RUN or INCONCLUSIVE; otherwise
# BLOCKED if nothing PASSed at all; otherwise INCOMPLETE if any MANUAL; otherwise PASS. Only PASS exits 0. MEASURED and
# ACCEPTED_RESIDUAL never decide.

d11_last="" d11_pass=0 d11_fail=0 d11_blocked=0 d11_not_run=0 d11_inconclusive=0 d11_measured=0 d11_residual=0 d11_manual=0
D11_RESULTS=${D11_RESULTS:-}
D11_LOG=${D11_LOG:-}

# NEVER call d11_result, d11_deny, d11_allow, d11_guest_check, d11_not_run_all or d11_verdict in a pipeline or $(...):
# they count in this shell, and a pipeline runs them in a subshell whose counts are lost (and whose status is the
# pipeline's last command's). To keep a log, set D11_LOG: every line is appended to it as well. (scripts/lib/check-d11-lib
# rejects such pipelines in the harness scripts; Update 8B found the smoke test's first version exiting 0 that way.)

# d11_result DISPOSITION ID TEXT : one line "DISPOSITION ID TEXT" on stdout (and appended to $D11_RESULTS and $D11_LOG)
d11_result() {
  local disp=$1 id=$2 text=$3
  case $disp in
    PASS) d11_pass=$((d11_pass + 1)) ;;
    FAIL) d11_fail=$((d11_fail + 1)) ;;
    BLOCKED) d11_blocked=$((d11_blocked + 1)) ;;
    NOT_RUN) d11_not_run=$((d11_not_run + 1)) ;;
    INCONCLUSIVE) d11_inconclusive=$((d11_inconclusive + 1)) ;;
    MEASURED) d11_measured=$((d11_measured + 1)) ;;
    ACCEPTED_RESIDUAL) d11_residual=$((d11_residual + 1)) ;;
    MANUAL) d11_manual=$((d11_manual + 1)) ;;
    *) d11_fail=$((d11_fail + 1)); text="(internal: unknown disposition $disp) $text"; disp=FAIL ;;
  esac
  d11_last=$disp # the disposition just recorded: callers test this, never the results file (review U8B-H1)
  printf '%s %s %s\n' "$disp" "$id" "$text"
  [ -z "$D11_LOG" ] || printf '%s %s %s\n' "$disp" "$id" "$text" >> "$D11_LOG"
  [ -z "$D11_RESULTS" ] || printf '%s\t%s\t%s\n' "$disp" "$id" "$text" >> "$D11_RESULTS"
}

# d11_verdict NAME : the summary line; returns 0 only for PASS
d11_verdict() {
  local v=PASS
  if [ "$d11_fail" -gt 0 ]; then v=FAIL
  elif [ $((d11_blocked + d11_not_run + d11_inconclusive)) -gt 0 ]; then v=BLOCKED
  elif [ "$d11_pass" = 0 ]; then v=BLOCKED # nothing established at all (only measurements, or nothing ran)
  elif [ "$d11_manual" -gt 0 ]; then v=INCOMPLETE
  fi
  local line
  line=$(printf '%s: VERDICT %s (pass %s, fail %s, blocked %s, not-run %s, inconclusive %s, measured %s, accepted-residual %s, manual %s)' \
    "$1" "$v" "$d11_pass" "$d11_fail" "$d11_blocked" "$d11_not_run" "$d11_inconclusive" "$d11_measured" "$d11_residual" "$d11_manual")
  printf '%s\n' "$line"
  [ -z "$D11_LOG" ] || printf '%s\n' "$line" >> "$D11_LOG"
  [ "$v" = PASS ]
}

# d11_not_run_all REASON ID:TEXT... : every listed scenario NOT_RUN for the same reason (a stopped stage)
d11_not_run_all() {
  local why=$1 s
  shift
  for s in "$@"; do d11_result NOT_RUN "${s%%:*}" "${s#*:} (not run: $why)"; done
}

# d11_run OUTFILE CMD... : runs CMD with stdout+stderr in OUTFILE; sets d11_rc. Never part of a pipeline.
d11_run() {
  local out=$1
  shift
  "$@" > "$out" 2>&1
  d11_rc=$?
}

# d11_expect_refusal ID TEXT WANT-RC PATTERN OUTFILE CMD... (B1)
# PASS only if CMD exited WANT-RC and its output matches the extended regex PATTERN (the expected refusal, by the
# expected party). Exit 0 is FAIL (the operation was allowed). Any other exit, or the right exit without the expected
# message (an unrelated setup failure, an absent or malformed answer), is INCONCLUSIVE: it does not show the refusal.
d11_expect_refusal() {
  local id=$1 text=$2 want=$3 pat=$4 out=$5 first
  shift 5
  d11_run "$out" "$@"
  first=$(head -n 1 "$out" 2> /dev/null)
  if [ "$d11_rc" = 0 ]; then
    d11_result FAIL "$id" "$text: the operation was ALLOWED (exit 0): ${first:-no output}"
  elif [ "$d11_rc" = "$want" ] && grep -q -E -- "$pat" "$out" 2> /dev/null; then
    d11_result PASS "$id" "$text"
  elif [ ! -s "$out" ]; then
    d11_result INCONCLUSIVE "$id" "$text: exit $d11_rc with no output (the refusal is not shown)"
  else
    d11_result INCONCLUSIVE "$id" "$text: exit $d11_rc, not the expected refusal ($want, /$pat/): ${first}"
  fi
}

# ---- guest probes (B6). D11_GUEST names the function that runs one shell command in a capsule (CAPSULE COMMAND);
# it is the harness's (limactl shell, bounded), a fixture's in the checks. Each probe prints a fresh nonce first, so a
# probe that never ran (no control channel) is told apart from a refusal.
D11_GUEST=${D11_GUEST:-}
d11_nonce() { head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n'; }

# d11_tcp_probe CAPSULE HOST PORT -> prints one word: open | refused | unreachable | timeout | error | not-executed
d11_tcp_probe() {
  local cap=$1 host=$2 port=$3 n out r
  n=$(d11_nonce)
  out=$("$D11_GUEST" "$cap" "echo d11-probe $n begin; if o=\$(timeout 5 bash -c 'exec 3<>/dev/tcp/$host/$port' 2>&1); then r=open; else c=\$?; if [ \$c = 124 ]; then r=timeout; else case \$o in *refused*) r=refused ;; *unreachable* | *'No route'*) r=unreachable ;; *) r=error ;; esac; fi; fi; echo d11-probe $n result \$r" 2> /dev/null)
  if ! printf '%s\n' "$out" | grep -q -x "d11-probe $n begin"; then echo not-executed; return; fi
  r=$(printf '%s\n' "$out" | sed -n "s/^d11-probe $n result \\([a-z-]*\\)\$/\\1/p" | head -n 1)
  case $r in open | refused | unreachable | timeout | error) echo "$r" ;; *) echo error ;; esac
}

# d11_deny ID TEXT OUTCOME [CORROBORATED] : the disposition of a denial probe. refused/unreachable: PASS. open: FAIL.
# not-executed: BLOCKED (the probe never ran). timeout or error: INCONCLUSIVE, unless CORROBORATED=yes (host-side
# evidence, e.g. the child's block counters rose for exactly this probe), which makes a timeout a PASS.
d11_deny() {
  local id=$1 text=$2 outcome=$3 corr=${4:-no}
  case $outcome in
    refused | unreachable) d11_result PASS "$id" "$text ($outcome)" ;;
    open) d11_result FAIL "$id" "$text: the connection was OPEN" ;;
    not-executed) d11_result BLOCKED "$id" "$text: the probe did not run in the guest (no control channel?)" ;;
    timeout)
      if [ "$corr" = yes ]; then d11_result PASS "$id" "$text (timeout; pf's block counters rose for this probe)"
      else d11_result INCONCLUSIVE "$id" "$text: timed out, a refusal was expected and no host-side evidence corroborates it"; fi ;;
    *) d11_result INCONCLUSIVE "$id" "$text: the probe's outcome was '$outcome'" ;;
  esac
}

# d11_allow ID TEXT OUTCOME : a connection that must work (positive control / development traffic)
d11_allow() {
  case $3 in
    open) d11_result PASS "$1" "$2" ;;
    not-executed) d11_result BLOCKED "$1" "$2: the probe did not run in the guest" ;;
    *) d11_result FAIL "$1" "$2: $3" ;;
  esac
}

# d11_guest_check ID TEXT CAPSULE COMMAND : a guest command that must succeed; its exit is read from a nonce line
d11_guest_check() {
  local id=$1 text=$2 cap=$3 cmd=$4 n out rc
  n=$(d11_nonce)
  out=$("$D11_GUEST" "$cap" "echo d11-check $n begin; ( $cmd ) > /dev/null 2>&1; echo d11-check $n exit \$?" 2> /dev/null)
  if ! printf '%s\n' "$out" | grep -q -x "d11-check $n begin"; then d11_result BLOCKED "$id" "$text: the command did not run in the guest"; return; fi
  rc=$(printf '%s\n' "$out" | sed -n "s/^d11-check $n exit \\([0-9]*\\)\$/\\1/p" | head -n 1)
  case $rc in
    0) d11_result PASS "$id" "$text" ;;
    "") d11_result INCONCLUSIVE "$id" "$text: the guest command started but its end was not seen" ;;
    *) d11_result FAIL "$id" "$text (exit $rc)" ;;
  esac
}

# d11_guest_value CAPSULE COMMAND -> prints the command's output (stdout only) after the nonce line, or returns 1 when
# the command did not run in the guest
d11_guest_value() {
  local n out
  n=$(d11_nonce)
  out=$("$D11_GUEST" "$1" "echo d11-value $n begin; $2" 2> /dev/null)
  printf '%s\n' "$out" | grep -q -x "d11-value $n begin" || return 1
  printf '%s\n' "$out" | sed -n "/^d11-value $n begin\$/,\$p" | sed '1d'
}
