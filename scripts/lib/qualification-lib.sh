# Phase 6 Update 8C (F-U8B-2): the qualification lifecycle's decisions, pure over files and values, for
# scripts/capsule/d6-sec-qualify and scripts/lib/check-qualification-lib. Sourced; nothing here runs on its own.

# (Update 8C amendment, F-U8C-1) The qualification decides against the MANDATORY inventory, scripts/lib/d11-inventory.tsv
# (derived from the D-11 specification; its header gives the rules). Presence is required, not only the absence of a
# failure: a criterion with no line is missing evidence, and missing evidence fails.
q_inventory=${q_inventory:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/d11-inventory.tsv}

# q_check_results PHASE RESULTS.TSV EXIT VERDICT-LINE -> "ok" or "fail: REASON" (PHASE attended | post-reboot).
#  1 every line is "DISPOSITION<TAB>ID<TAB>TEXT" with a known disposition (malformed or unknown: fail closed)
#  2 no FAIL, BLOCKED, NOT_RUN or INCONCLUSIVE line
#  3 every id is in the phase's inventory, with a disposition its rows allow (an unknown scenario, a MANUAL or MEASURED
#    line where a PASS is due, an ACCEPTED_RESIDUAL outside V14: fail)
#  4 every row is satisfied: at least its minimum, at most its maximum, one outcome throughout (no contradiction)
#  5 V11e's MEASURED stands only beside a V11m that found the service unreachable (its documented semantics)
#  6 the harness's terminal verdict line is exactly the one these results give, and its exit status is the one that
#    verdict gives; the attended run must be INCOMPLETE (exit 1: only the settled MANUAL lines outstanding), the
#    post-reboot run PASS (exit 0)
q_check_results() {
  local phase=$1 r=$2 ec=$3 vl=$4 out want_v want_ec counts p f b n i m a mn
  [ -f "$q_inventory" ] && [ -s "$q_inventory" ] || { echo "fail: the mandatory inventory $q_inventory cannot be read"; return; }
  [ -f "$r" ] && [ ! -L "$r" ] && [ -s "$r" ] || { echo "fail: no D-11 results"; return; }
  out=$(awk -F '\t' -v phase="$phase" '
    FNR == NR {
      if ($0 ~ /^#/ || $0 == "") next
      if (NF != 6 || $1 !~ /^(attended|post-reboot)$/ || $2 !~ /^[A-Za-z0-9]+$/ || $3 !~ /^[A-Z_]+(\|[A-Z_]+)*$/ ||
        $4 !~ /^[0-9]+$/ || ($5 != "-" && $5 !~ /^[0-9]+$/) || $6 !~ /^(mandatory|owner|reboot|rollback|measured|residual)$/) { badinv = badinv " " FNR; next }
      if ($1 != phase) next
      n++; rid[n] = $2; rds[n] = $3; rmin[n] = $4 + 0; rmax[n] = $5
      k = split($3, ds, "|"); for (j = 1; j <= k; j++) permit[$2 SUBSEP ds[j]] = 1
      known[$2] = 1
      next
    }
    {
      if (NF != 3 || $2 !~ /^[A-Za-z0-9]+$/ || $3 == "") { mal = mal " " FNR; next }
      d = $1; id = $2
      if (d !~ /^(PASS|FAIL|BLOCKED|NOT_RUN|INCONCLUSIVE|MEASURED|ACCEPTED_RESIDUAL|MANUAL)$/) { unkd = unkd " " d "(line " FNR ")"; next }
      cnt[d]++
      if (d ~ /^(FAIL|BLOCKED|NOT_RUN|INCONCLUSIVE)$/) { if (!((d " " id) in negseen)) { negseen[d " " id] = 1; neg = neg " " d ":" id } next }
      if (!(id in known)) { if (!(id in unkseen)) { unkseen[id] = 1; unk = unk " " d ":" id } next }
      if (!((id SUBSEP d) in permit)) { if (!((d " " id) in wseen)) { wseen[d " " id] = 1; wrong = wrong " " d ":" id } next }
      seen[id SUBSEP d]++
      # (review 3) each line is one subcriterion: the same line twice stands in for a missing one
      if ((d SUBSEP id SUBSEP $3) in lineseen) { if (!(id in dupseen)) { dupseen[id] = 1; dup = dup " " id } }
      lineseen[d SUBSEP id SUBSEP $3] = 1
      if (id == "V11m" && $3 ~ / was (refused|unreachable)$/) v11m_unreachable = 1
    }
    END {
      if (badinv != "") { print "fail: the inventory is malformed (lines" badinv ")"; exit }
      if (n == 0) { print "fail: the inventory has no " phase " requirement"; exit }
      if (mal != "") { print "fail: malformed result lines (" substr(mal, 2) ")"; exit }
      if (unkd != "") { print "fail: unknown dispositions:" unkd; exit }
      if (neg != "") { print "fail:" neg; exit }
      if (dup != "") { print "fail: duplicated result lines (one subcriterion counted twice):" dup; exit }
      if (unk != "") { print "fail: scenarios not in the " phase " inventory:" unk; exit }
      if (wrong != "") { print "fail: dispositions the inventory does not allow:" wrong; exit }
      for (i = 1; i <= n; i++) {
        k = split(rds[i], ds, "|"); c = 0; kinds = 0
        for (j = 1; j <= k; j++) { s = seen[rid[i] SUBSEP ds[j]] + 0; c += s; if (s > 0) kinds++ }
        if (c < rmin[i]) miss = miss " " rid[i] " (" rds[i] " " c " of " rmin[i] ")"
        if (rmax[i] != "-" && c > rmax[i] + 0) over = over " " rid[i] " (" rds[i] " " c ", at most " rmax[i] ")"
        if (kinds > 1) mixed = mixed " " rid[i]
      }
      if (miss != "") { print "fail: missing mandatory evidence:" miss; exit }
      if (over != "") { print "fail: contradictory evidence (more lines than the criterion has):" over; exit }
      if (mixed != "") { print "fail: contradictory outcomes for one criterion:" mixed; exit }
      if (seen["V11e" SUBSEP "MEASURED"] > 0 && !v11m_unreachable) { print "fail: V11e is MEASURED, but V11m did not find the service unreachable"; exit }
      printf "ok %d %d %d %d %d %d %d %d\n", cnt["PASS"], cnt["FAIL"], cnt["BLOCKED"], cnt["NOT_RUN"], cnt["INCONCLUSIVE"], cnt["MEASURED"], cnt["ACCEPTED_RESIDUAL"], cnt["MANUAL"]
    }' "$q_inventory" "$r")
  case $out in ok\ *) ;; *) echo "${out:-fail: the results could not be evaluated}"; return ;; esac
  read -r _ p f b n i m a mn <<< "$out"
  # the verdict d11_verdict (scripts/lib/d11-lib.sh) gives for these counts (no negative line is left at this point)
  if [ "$p" = 0 ]; then want_v=BLOCKED; elif [ "$mn" -gt 0 ]; then want_v=INCOMPLETE; else want_v=PASS; fi
  case $phase:$want_v in
    attended:INCOMPLETE) want_ec=1 ;;
    post-reboot:PASS) want_ec=0 ;;
    *) echo "fail: the $phase results give the verdict $want_v (the $phase run must be $([ "$phase" = attended ] && echo INCOMPLETE || echo PASS))"; return ;;
  esac
  counts="pass $p, fail $f, blocked $b, not-run $n, inconclusive $i, measured $m, accepted-residual $a, manual $mn"
  [ "$vl" = "check-d11-host: VERDICT $want_v ($counts)" ] ||
    { echo "fail: the harness's verdict line is not the one its results give (got '${vl:-none}', want 'VERDICT $want_v ($counts)')"; return; }
  [ "$ec" = "$want_ec" ] || { echo "fail: the harness exited ${ec:-unknown}; VERDICT $want_v exits $want_ec"; return; }
  echo ok
}

# q_d11_disposition RESULTS.TSV EXIT VERDICT-LINE -> "eligible" or "fail: REASON": the attended run may go on to the
# reboot only when q_check_results accepts it as the complete pre-reboot disposition.
q_d11_disposition() {
  local v
  v=$(q_check_results attended "$@")
  [ "$v" = ok ] && echo eligible || echo "$v"
}

# q_get RECORD KEY: the last value of KEY.
q_get() { sed -n "s/^$2 //p" "$1" 2> /dev/null | tail -n 1; }

# q_resume_refusal RECORD NOW-BOOT HEAD CLEAN(yes|no) MANIFEST-SHA IDENTITY-FILE -> the reason a resume is refused, or
# nothing. The record must await ITS reboot (a failed or incomplete run never resumes), the boot session must have
# changed, and the revision (clean), the package manifest and every installed identity line must be the recorded ones.
q_resume_refusal() {
  local rec=$1 boot=$2 head=$3 clean=$4 man=$5 ident=$6 st k v
  [ -f "$rec" ] && [ ! -L "$rec" ] || { echo "no qualification record"; return; }
  [ "$(sed -n '1p' "$rec")" = "lockstep-qualification 1" ] || { echo "not a qualification record"; return; }
  st=$(q_get "$rec" stage)
  [ "$st" = awaiting-reboot ] || { echo "the qualification is not awaiting its reboot (stage ${st:-none}): a post-reboot check never turns a failed or incomplete run into a pass"; return; }
  [ -n "$boot" ] || { echo "the boot session cannot be read"; return; }
  [ -n "$(q_get "$rec" boot-session)" ] || { echo "the record has no boot session"; return; }
  [ "$boot" != "$(q_get "$rec" boot-session)" ] || { echo "the Mac has not been rebooted since the qualification started (boot session $boot unchanged)"; return; }
  [ "$head" = "$(q_get "$rec" revision)" ] && [ "$clean" = yes ] || { echo "the checkout is not the recorded revision $(q_get "$rec" revision), clean"; return; }
  [ "$man" = "$(q_get "$rec" package-manifest-sha256)" ] || { echo "the package manifest changed"; return; }
  [ -s "$ident" ] || { echo "the installed identity cannot be read"; return; }
  while IFS=' ' read -r k v; do
    [ -n "$k" ] || continue
    [ -n "$(q_get "$rec" "$k")" ] || { echo "the record has no $k"; return; }
    [ "$(q_get "$rec" "$k")" = "$v" ] || { echo "the installed $k is not the qualified one ($v, recorded $(q_get "$rec" "$k"))"; return; }
  done < "$ident"
}

# q_final RECORD ATTENDED-RESULTS POST-RESULTS POST-EXIT POST-VERDICT-LINE SEALS(yes|no) -> PASS or "FAIL (...)".
# The combined verdict is decided again from the evidence itself, never from the stage alone (F-U8C-1): the attended
# results with their recorded exit and verdict are the complete pre-reboot disposition, the record says so, both owner
# observations are "observed", the boot session changed, the post-reboot results are the complete V10 disposition, and
# every seal verifies. A post-reboot pass therefore cannot complete incomplete attended evidence.
q_final() {
  local rec=$1 att=$2 post=$3 pec=$4 pvl=$5 seals=$6 v o b0 b1 sv
  # (review 7) the recorded verdict is the one in the sealed evidence beside the results
  sv=$(grep '^check-d11-host: VERDICT ' "$(dirname "$att")/verdict.txt" 2> /dev/null | tail -n 1)
  [ -n "$sv" ] && [ "$sv" = "$(q_get "$rec" d11-verdict)" ] || { echo "FAIL (the attended verdict in the evidence is not the recorded one)"; return; }
  v=$(q_d11_disposition "$att" "$(q_get "$rec" d11-exit)" "$sv")
  [ "$v" = eligible ] || { echo "FAIL (attended D-11: ${v#fail: })"; return; }
  [ "$(q_get "$rec" d11-disposition)" = eligible ] || { echo "FAIL (the record's attended disposition is '$(q_get "$rec" d11-disposition)')"; return; }
  for o in V16-owner-vms V0d-ssh-auth-sock; do
    [ "$(q_get "$rec" "obligation-$o")" = observed ] || { echo "FAIL (owner observation $o: $(q_get "$rec" "obligation-$o"))"; return; }
  done
  b0=$(q_get "$rec" boot-session) b1=$(q_get "$rec" post-reboot-boot-session)
  [ -n "$b0" ] && [ -n "$b1" ] && [ "$b0" != "$b1" ] || { echo "FAIL (no proven reboot: boot session ${b0:-none} -> ${b1:-none})"; return; }
  v=$(q_check_results post-reboot "$post" "$pec" "$pvl")
  [ "$v" = ok ] || { echo "FAIL (post-reboot: ${v#fail: })"; return; }
  [ "$seals" = yes ] || { echo "FAIL (an evidence seal does not verify)"; return; }
  echo PASS
}

# ---- (Phase 6 Update 9) the noninteractive, non-rebooting qualification (d6-sec-qualify start --noninteractive)
# None of these decides the final verdict: q_final above stays the only PASS, and it still needs the owner's
# observations, a proven reboot and the complete post-reboot run. These decide what a noninteractive run may do, and
# how far it got.

# q_sudo_summary SUDO-L-FILE RUNTIME -> lines "key value" from `sudo -n -l` as the owner (it never prompts):
#   root-nopasswd yes|no      the owner may run ANY command as root with NOPASSWD (an authorization that cannot lapse;
#                             a cached timestamp is not one)
#   boundary-rule yes|no      the narrow passwordless rule for the installed runtime as _lockstep_capsule is listed
#   runtime-defaults TEXT     the command-specific Defaults sudo applies to the runtime (one line), or "none"
q_sudo_summary() {
  local f=$1 rt=$2
  awk -v rt="$rt" '
    { sub(/\r$/, "") }
    /^[[:space:]]*$/ { next }
    /^Runas and Command-specific defaults/ { sec = "cmd"; next }
    /may run the following commands/ { sec = "run"; next }
    /^Matching Defaults entries/ { sec = "def"; next }
    sec == "cmd" { gsub(/^[[:space:]]+|[[:space:]]+$/, ""); if ($0 ~ /^Defaults/) { n++; d[n] = $0 } else if (n) d[n] = d[n] " " $0; next }
    sec == "run" { gsub(/^[[:space:]]+|[[:space:]]+$/, ""); if ($0 ~ /^\(/) { m++; e[m] = $0 } else if (m) e[m] = e[m] " " $0; next }
    END {
      rootnp = "no"; brule = "no"; rd = "none"
      for (i = 1; i <= m; i++) {
        t = e[i]; gsub(/[[:space:]]+/, " ", t)
        if (t ~ /^\((root|ALL|ALL ?: ?ALL|root ?: ?[A-Za-z]+)\) NOPASSWD: ALL$/) rootnp = "yes"
        if (t ~ /^\(_lockstep_capsule\) NOPASSWD: / && index(t, rt " --state /Users/Shared/lockstep/cvm-boundary") > 0) brule = "yes"
      }
      for (i = 1; i <= n; i++) { t = d[i]; gsub(/[[:space:]]+/, " ", t); if (index(t, "Defaults!" rt " ") == 1) rd = t }
      print "root-nopasswd " rootnp; print "boundary-rule " brule; print "runtime-defaults " rd
    }' "$f" 2> /dev/null
}

# q_v0d_auto SUDO-SUMMARY -> "PASS <why>" or "FAIL <why>": the automated part of V0d from sudo's own listing. SSH_AUTH_SOCK
# reaches a command only through env_keep (the owner's defaults keep it); the runtime's command-specific Defaults must
# reset the environment and clear env_keep entirely (env_reset, !env_keep) and forbid setenv. The owner's observation
# (sudo -V as root) stays a separate, pending obligation: this never records it.
q_v0d_auto() {
  local d
  d=$(sed -n 's/^runtime-defaults //p' "$1" 2> /dev/null)
  [ -n "$d" ] && [ "$d" != none ] || { echo "FAIL sudo lists no command-specific Defaults for the runtime"; return; }
  case " $d," in *" env_reset,"*) ;; *) echo "FAIL the runtime's Defaults lack env_reset ($d)"; return ;; esac
  case " $d," in *" !env_keep,"*) ;; *) echo "FAIL the runtime's Defaults do not clear env_keep ($d)"; return ;; esac
  case " $d," in *" !setenv,"*) ;; *) echo "FAIL the runtime's Defaults allow setenv ($d)"; return ;; esac
  # (review L2) nothing may add a variable back after the list was cleared
  case " $d" in *" env_keep="* | *" env_keep+="* | *"SSH_AUTH_SOCK"*) echo "FAIL the runtime's Defaults keep a variable again ($d)"; return ;; esac
  echo "PASS sudo applies '$d' to the runtime: the environment is reset and env_keep (which keeps SSH_AUTH_SOCK for the owner's other commands) is cleared for it"
}

# q_ps_table -> the whole process table, one "UID PID LSTART(5 fields) ARGS" line per process; status 1 and nothing
# when it cannot be read completely (Update 9A: enumeration that is unavailable fails closed). Complete means ps
# succeeded and launchd (pid 1, root) is in it: a restricted or empty listing is never taken as "nothing runs".
q_ps_table() {
  local t
  t=$(ps -ww -A -o uid= -o pid= -o lstart= -o args= 2> /dev/null) || return 1
  printf '%s\n' "$t" | awk '$1 == 0 && $2 == 1 { ok = 1 } END { exit !ok }' || return 1
  printf '%s\n' "$t"
}

# q_apple_identity PID IDENTIFIER: the RUNNING process PID is Apple's own code with this signing identifier (Update 9A,
# F-U9-1): codesign's dynamic validation of the process (the kernel's code-signing state of what actually runs, not
# its argument strings) against the requirement 'anchor apple and identifier "IDENTIFIER"'. Unprivileged. A process
# that is gone, unsigned, signed by anyone but Apple, another Apple binary, or a codesign that cannot run: status 1.
q_apple_identity() {
  [[ $1 =~ ^[1-9][0-9]*$ ]] && [[ $2 =~ ^com\.apple\.[A-Za-z0-9.]+$ ]] || return 1
  codesign --verify -R="anchor apple and identifier \"$2\"" "$1" < /dev/null > /dev/null 2>&1
}

# q_boundary_workloads PS-FILE -> the boundary user's processes that are NOT the macOS per-user agents launchd starts
# for any account that has run a process: exactly /usr/sbin/distnoted agent, /usr/libexec/lsd, /usr/sbin/cfprefsd
# agent (the three observed on this Mac for _lockstep_capsule, Update 9 baseline) and /usr/libexec/secd (Update 9B,
# F-U9A-2: started by launchd after the v4.2 smoke test). This is a fixed list, never "any Apple-signed binary", and
# it only classifies processes for the qualification's safety checks: it grants no authority. Printed one per line;
# nothing when only such agents (or nothing) run. PS-FILE is q_ps_table's format ("-": standard input). The
# lifecycle's refusal (host_quiet_refusal, F-U9-1), D-11's fault gate (q_fault_exposure) and the noninteractive
# baseline use it. An agent is exempt only when BOTH its exact executable and arguments match AND the running process
# is verified as Apple's binary of that name (q_apple_identity, Update 9A); a look-alike, an unverifiable one, and
# anything else, a capsule's host agent included, remains. An unreadable PS-FILE prints an UNAVAILABLE line (status 1):
# never "nothing runs".
q_boundary_workloads() {
  local f=$1 t line uid pid l1 l2 l3 l4 l5 args id n=0 want
  [ "$f" != - ] || f=/dev/stdin
  [ "$f" = /dev/stdin ] || [ -r "$f" ] || { echo "UNAVAILABLE the boundary processes cannot be read ($f)"; return 1; }
  t=$(cat "$f") || { echo "UNAVAILABLE the boundary processes cannot be read ($f)"; return 1; }
  want=$(printf '%s\n' "$t" | grep -c .)
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    n=$((n + 1))
    # (Update 9A review L1) a split that cannot run (bash 3.2's here-string needs a temporary file) keeps the line
    uid="" pid="" args=""
    read -r uid pid l1 l2 l3 l4 l5 args <<< "$line" || { printf '%s\n' "$line"; continue; }
    [ -n "$uid" ] || { printf '%s\n' "$line"; continue; }
    case $args in
      "/usr/sbin/distnoted agent") id=com.apple.distnoted ;;
      "/usr/libexec/lsd") id=com.apple.lsd ;;
      "/usr/sbin/cfprefsd agent") id=com.apple.cfprefsd ;;
      # (Update 9B, F-U9A-2) Apple's per-user Security agent, started by launchd beside the three above
      "/usr/libexec/secd") id=com.apple.secd ;;
      *) id="" ;;
    esac
    [ -n "$id" ] && q_apple_identity "$pid" "$id" && continue
    printf '%s\n' "$line"
  done < <(printf '%s\n' "$t")
  # every non-empty line must have been judged; otherwise nothing is concluded from it
  [ "$n" = "$want" ] || { echo "UNAVAILABLE q_boundary_workloads: $n of $want boundary processes were judged"; return 1; }
}

# q_fault_exposure UID BSTATE INSTANCE... < PS-TABLE -> what D-11's deliberate policy loss must NOT expose (Update 9A):
# every process of UID except
#   - the verified launchd agents (q_boundary_workloads);
#   - D-11's own disposable capsules, in exactly the two shapes Lima gives them (review L3): the host agent
#     "…limactl hostagent --pidfile BSTATE/capsules/lima/lockstep-INSTANCE/ha.pid …" and its ssh control master
#     "ssh: BSTATE/capsules/lima/lockstep-INSTANCE/ssh.sock [mux]" (the existing foreign-capsule rule, Update 8C N4);
#   - Apple's Virtualization VM service (exact executable, verified by q_apple_identity), at most one per D-11
#     INSTANCE whose host agent runs (review L2: distinct instances, not host-agent processes; Virtualization.framework
#     runs each VM in one such service as the capsule's user).
# One line per exposed process, or a summary line for VM services beyond D-11's running instances; nothing when the
# fault exposes only D-11's own capsules. PS-TABLE must be q_ps_table's (the caller fails closed when that fails).
q_vm_service=/System/Library/Frameworks/Virtualization.framework/Versions/A/XPCServices/com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine
q_fault_exposure() {
  local u=$1 bs=$2 t line uid pid l1 l2 l3 l4 l5 args i own running="" ha=0 vm=0 vml="" n=0 want
  shift 2
  [[ $u =~ ^[0-9]+$ ]] && [ -n "$bs" ] && [ "$#" -gt 0 ] || { echo "UNAVAILABLE q_fault_exposure: no boundary uid, state or D-11 instance"; return 1; }
  t=$(awk -v u="$u" '$1 == u' | q_boundary_workloads -)
  want=$(printf '%s\n' "$t" | grep -c .)
  # (review L1) fed through a pipe, not a here-string; every non-empty line must be seen, or the result is UNAVAILABLE
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    n=$((n + 1))
    uid="" pid="" args=""
    read -r uid pid l1 l2 l3 l4 l5 args <<< "$line" || { printf '%s\n' "$line"; continue; }
    own=no
    for i in "$@"; do
      # (re-review L2) the host agent's FIRST word is a limactl executable and its arguments start exactly so
      case ${args%% *} in
        */limactl | limactl)
          case ${args#* } in
            "hostagent --pidfile $bs/capsules/lima/lockstep-$i/ha.pid "*)
              own=yes
              case " $running " in *" $i "*) ;; *) running="$running $i" ha=$((ha + 1)) ;; esac ;;
          esac ;;
      esac
      [ "$args" != "ssh: $bs/capsules/lima/lockstep-$i/ssh.sock [mux]" ] || own=yes
    done
    if [ "$own" = yes ]; then :
    elif [ "$args" = "$q_vm_service" ] && q_apple_identity "$pid" com.apple.Virtualization.VirtualMachine; then
      vm=$((vm + 1)) vml="$vml $pid"
    else printf '%s\n' "$line"; fi
  done < <(printf '%s\n' "$t")
  [ "$n" = "$want" ] || echo "UNAVAILABLE q_fault_exposure: $n of $want boundary processes were judged"
  [ "$vm" -le "$ha" ] || echo "$vm Virtualization VM services of uid $u (pids$vml) for $ha running D-11 capsules:$running: a VM that is not D-11's may run"
}

# q_install_outcome EXIT INSTALL-DIR -> the installation's disposition, from the installer's own evidence (its
# install.log) together with its exit status, never from the exit status alone (Update 9B, F-U9A-3: sudo's own exit 1,
# when it cannot authenticate, is not the installer's exit 1):
#   installed                  exit 0 and "RESULT: Update 8B installed and verified."
#   not-run: REASON            no installer evidence directory and exit 1 (sudo: no terminal for the password, or
#                              authentication refused) or 64/65 (the installer's own early checks): nothing changed
#   refused: REASON            exit 65 and its "REFUSED: ... Nothing changed." precondition refusal
#   failed-restored            exit 1 and "RESULT: NOT installed; reverted to the Update 8 installation and verified"
#   failed-unchanged           exit 1 and "RESULT: NOT installed; nothing had changed."
#   recovery-required: REASON  exit 2 (its revert did not verify), whatever else
#   uncertain: REASON          anything else (a status and evidence that do not agree, a kill, no result line)
q_install_outcome() {
  local rc=$1 log=$2/install.log r
  case $rc in 2) echo "recovery-required: the installer's revert did not verify (exit 2; $log)"; return ;; esac
  # (review H1) the installer keeps its log in root's run directory and publishes it to INSTALL-DIR only when it
  # finishes; INSTALL-DIR itself it makes (as the owner) before any change, and every orderly exit after that publishes
  # the log. So: no INSTALL-DIR and sudo's or the installer's own early status = it changed nothing; INSTALL-DIR without
  # a log, or any other status (a kill, a deadline: it may still be running) = uncertain, never "nothing was changed"
  if [ ! -f "$log" ] || ! grep -q 'd6-sec-update8b-install: owner=' "$log" 2> /dev/null; then
    if [ -d "$2" ]; then
      echo "uncertain: exit $rc; the installer had begun (its evidence directory exists) but published no log: it may have changed the host or may still be running (check /var/db/lockstep-update8b/UNFINISHED and lockstep-pf-enforce --check)"
      return
    fi
    case $rc in
      1) echo "not-run: sudo did not run the installer, or it stopped before its evidence directory (exit 1, no installer evidence: no terminal for the password, or authentication refused); nothing is changed before that point" ;;
      64 | 65) echo "not-run: the installer refused at its own checks before its evidence directory (exit $rc; its message is on the terminal, or in lifecycle.log in the noninteractive mode); nothing is changed before that point" ;;
      0) echo "uncertain: exit 0 without the installer's evidence ($log)" ;;
      *) echo "uncertain: exit $rc without the installer's evidence (killed or timed out: it may have changed the host or may still be running; check /var/db/lockstep-update8b/UNFINISHED and lockstep-pf-enforce --check)" ;;
    esac
    return
  fi
  # (review L1) only the installer's own lines ("HH:MM:SSZ RESULT: ..." / "... REFUSED: ..."), never embedded output
  r=$(grep -E '^[0-9]{2}:[0-9]{2}:[0-9]{2}Z (RESULT|REFUSED): ' "$log" | tail -n 1)
  r=${r#* }
  case $rc:$r in
    "0:RESULT: Update 8B installed and verified."*) echo installed ;;
    "65:REFUSED: "*) echo "refused: ${r#REFUSED: }" ;;
    "1:RESULT: NOT installed; reverted to the Update 8 installation and verified"*) echo failed-restored ;;
    "1:RESULT: NOT installed; nothing had changed."*) echo failed-unchanged ;;
    *) echo "uncertain: exit $rc with the installer's last result '${r:-none}' ($log)" ;;
  esac
}

# q_same_boot_check RESULTS -> "ok" or "fail: REASON": the same-boot verification (scripts/capsule/d6-sec-same-boot)
# passed: exactly its 11 V10S lines, all PASS, none twice. It never stands in for the post-reboot V10 rows.
q_same_boot_check() {
  local f=$1
  [ -f "$f" ] && [ ! -L "$f" ] && [ -s "$f" ] || { echo "fail: no same-boot results"; return; }
  awk -F '\t' '
    NF != 3 || $2 != "V10S" { bad++; next }
    $1 != "PASS" { neg = neg " " $1 }
    { if ($3 in seen) dup++; seen[$3] = 1; n++ }
    END {
      if (bad) { print "fail: " bad " lines that are not V10S results"; exit }
      if (neg != "") { print "fail:" neg; exit }
      if (dup) { print "fail: a line twice"; exit }
      if (n != 11) { print "fail: " n " of 11 lines"; exit }
      print "ok"
    }' "$f"
}

# q_scenario_matrix ATTENDED-RESULTS POST-RESULTS SAME-BOOT-RESULTS D11-STATE -> the complete scenario matrix
# (tab-separated: phase, id, class, required, status, detail), one row per inventory row and nothing left out (Update 9
# §10): every mandatory scenario stays visible whatever ran. status is the count of matching result lines when the
# harness ran (e.g. "PASS 5/5"), and otherwise: DEFERRED_OWNER_OBSERVATION (owner rows), DEFERRED_ACTUAL_REBOOT
# (reboot rows and the post-reboot V10), NOT_APPLICABLE (rollback), or the D11-STATE given (e.g. "BLOCKED: <why>").
# The same-boot V10S lines are shown beside the post-reboot V10 row, labelled; they never fill it.
q_scenario_matrix() {
  local att=$1 post=$2 sb=$3 st=$4
  printf 'phase\tid\tclass\trequired\tstatus\tdetail\n'
  awk -F '\t' -v att="$att" -v post="$post" -v sb="$sb" -v st="$st" '
    FILENAME == att { c["attended" SUBSEP $2 SUBSEP $1]++; ran["attended"] = 1; neg["attended" SUBSEP $2] = neg["attended" SUBSEP $2] ($1 ~ /^(FAIL|BLOCKED|NOT_RUN|INCONCLUSIVE)$/ ? " " $1 : ""); next }
    FILENAME == post { c["post-reboot" SUBSEP $2 SUBSEP $1]++; ran["post-reboot"] = 1; next }
    FILENAME == sb { sbn++; if ($1 == "PASS") sbp++; next }
    !/^#/ && NF == 6 { rows[++n] = $0 }
    END {
      for (i = 1; i <= n; i++) {
        split(rows[i], f, "\t"); ph = f[1]; id = f[2]; ds = f[3]; mn = f[4]; cl = f[6]
        req = mn (f[5] == "-" ? "+" : (f[5] == mn ? "" : "-" f[5]))
        k = split(ds, d, "|"); got = 0; s = ""
        for (j = 1; j <= k; j++) { v = c[ph SUBSEP id SUBSEP d[j]] + 0; got += v; if (v) s = s (s == "" ? "" : "+") d[j] }
        if (cl == "owner") { status = "DEFERRED_OWNER_OBSERVATION"; det = "the owner'"'"'s observation (d6-sec-qualify observe)" }
        else if (cl == "rollback") { status = "NOT_APPLICABLE"; det = "only at a separately authorized rollback" }
        else if (cl == "reboot" || ph == "post-reboot") {
          status = "DEFERRED_ACTUAL_REBOOT"; det = "after an actual reboot: d6-sec-qualify resume"
          if (ph == "post-reboot" && (ph in ran)) { status = (got >= mn ? "PASS" : "INCOMPLETE") " " got "/" mn; det = "post-reboot run" }
          if (ph == "post-reboot" && sbn) det = det "; same-boot V10S (does not satisfy it): " sbp + 0 " of " sbn " PASS"
        }
        else if (ph in ran) {
          if (got >= mn) { status = (s == "" ? ds : s) " " got "/" req; det = "" } else { status = "MISSING " got "/" req; det = "" }
          if (neg[ph SUBSEP id] != "") det = "also:" neg[ph SUBSEP id]
        }
        else { status = st; det = "" }
        printf "%s\t%s\t%s\t%s\t%s\t%s\n", ph, id, cl, req, status, det
      }
    }' "${att:-/dev/null}" "${post:-/dev/null}" "${sb:-/dev/null}" "$q_inventory"
}

# q_d11_fault_deferred RESULTS -> "ok" or "fail: REASON" (review M2): the attended results fall short ONLY because the
# fault stage was deferred (check-d11-host's noninteractive gate: every negative line is a NOT_RUN of a fault
# scenario), and everything else is the complete disposition: the results without the fault scenarios, judged by the
# unchanged q_check_results against the inventory without the fault rows. It only tells BLOCKED from FAILED; it never
# makes a run eligible (q_d11_disposition and q_final are unchanged).
q_fault_ids="V11 V11b V12 V12b V11m V12c V12d V11e"
q_d11_fault_deferred() {
  local r=$1 d neg vl v
  [ -f "$r" ] && [ -s "$r" ] || { echo "fail: no D-11 results"; return; }
  neg=$(awk -F '\t' -v ids=" $q_fault_ids " '$1 ~ /^(FAIL|BLOCKED|NOT_RUN|INCONCLUSIVE)$/ { n++; if ($1 != "NOT_RUN" || index(ids, " " $2 " ") == 0) bad = 1 } END { print (n > 0 && !bad) ? "only" : "other" }' "$r")
  [ "$neg" = only ] || { echo "fail: not only the fault stage is missing"; return; }
  d=$(mktemp -d "${TMPDIR:-/tmp}/q-fault.XXXXXX") || { echo "fail: no temporary directory"; return; }
  awk -F '\t' -v ids=" $q_fault_ids " 'index(ids, " " $2 " ") == 0' "$r" > "$d/results"
  awk -F '\t' -v ids=" $q_fault_ids " '/^#/ || NF != 6 || index(ids, " " $2 " ") == 0' "$q_inventory" > "$d/inventory"
  vl=$(awk -F '\t' '{ c[$1]++ } END { printf "check-d11-host: VERDICT INCOMPLETE (pass %d, fail %d, blocked %d, not-run %d, inconclusive %d, measured %d, accepted-residual %d, manual %d)\n", c["PASS"], c["FAIL"], c["BLOCKED"], c["NOT_RUN"], c["INCONCLUSIVE"], c["MEASURED"], c["ACCEPTED_RESIDUAL"], c["MANUAL"] }' "$d/results")
  v=$(q_inventory=$d/inventory q_check_results attended "$d/results" 1 "$vl")
  rm -rf "$d"
  [ "$v" = ok ] && echo ok || echo "$v"
}

# q_interim RECORD -> the lifecycle disposition of a noninteractive run (never a final verdict):
#   "ALL AVAILABLE AUTOMATED CHECKS PASSED — FINAL QUALIFICATION PENDING" only when the attended D-11 is the complete
#     pre-reboot disposition (d11-disposition eligible, its seal verified), the same-boot verification passed, the
#     automated V16 comparison found no change, and nothing is blocked; the owner's observations and the reboot are
#     then all that remain
#   "BLOCKED (...)", "FAILED (...)" or "RECOVERY_REQUIRED (...)" otherwise, from the record
q_interim() {
  local rec=$1 b
  case $(q_get "$rec" stage) in
    recovery-required) echo "RECOVERY_REQUIRED ($(q_get "$rec" final))"; return ;;
    uncertain) echo "UNCERTAIN ($(q_get "$rec" final))"; return ;; # (Update 9B, F-U9A-3)
  esac
  b=$(sed -n 's/^blocked-\([^ ]*\) .*/\1/p' "$rec" | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//')
  case $(q_get "$rec" d11-disposition) in
    fail:*) [ "$(q_get "$rec" d11-fault-deferred)" = ok ] && [ -n "$(q_get "$rec" blocked-fault)" ] ||
      { echo "FAILED (attended D-11: $(q_get "$rec" d11-disposition | sed 's/^fail: //'))"; return; } ;;
  esac
  [ -z "$(q_get "$rec" failed)" ] || { echo "FAILED ($(q_get "$rec" failed))"; return; }
  [ -z "$b" ] || { echo "BLOCKED (stages: $b)"; return; }
  [ "$(q_get "$rec" d11-disposition)" = eligible ] && [ "$(q_get "$rec" seal-d11)" = verified ] || { echo "BLOCKED (the attended D-11 is not the complete pre-reboot disposition)"; return; }
  [ "$(q_get "$rec" same-boot)" = ok ] || { echo "BLOCKED (same-boot verification: $(q_get "$rec" same-boot))"; return; }
  [ "$(q_get "$rec" v16-automated)" = same ] || { echo "BLOCKED (automated V16: $(q_get "$rec" v16-automated))"; return; }
  echo "ALL AVAILABLE AUTOMATED CHECKS PASSED — FINAL QUALIFICATION PENDING"
}

# ---- (Update 8C amendment, F-U8C-2) the credential-safe evidence export
# q_export_select QDIR -> one line per file under QDIR, sorted: "include<TAB>PATH" or "exclude<TAB>PATH<TAB>REASON".
# An ALLOWLIST: only the lifecycle's own files at the top and the evidence trees prepare/, install/, d11/ and
# post-reboot/; within them only regular files whose name and path are not those of authentication material or
# operational state, at most 20 MB each. Everything else (a link, a key, a helper or Lima state, a stray directory)
# is excluded and named. The content scan (q_export_scan) runs after.
q_export_top='record record.final final-matrix.tsv lifecycle.log resume.log build.log prepare.out installed-identity.txt installed-identity-post-reboot.txt SHA256SUMS scenario-matrix.tsv blocked.txt summary.txt observe.log'
# (Update 9) the noninteractive run's trees: the host baseline and final state, the privilege preflight, the automated
# observations and the same-boot verification
q_export_trees='prepare install d11 post-reboot baseline host-final privilege observations same-boot'
q_export_select() {
  local d=$1 rel base t ok sz
  (cd "$d" && find . ! -type d -print) | LC_ALL=C sort | while IFS= read -r rel; do
    rel=${rel#./}
    base=${rel##*/}
    # (review 1) a name with a tab or another control character would split this line format: never selected, and
    # its own name is not printed either
    case $rel in *[[:cntrl:]]*) printf 'exclude\t%s\t%s\n' "(a name with a control character)" "unsafe file name"; continue ;; esac
    if [ -L "$d/$rel" ] || [ ! -f "$d/$rel" ]; then printf 'exclude\t%s\t%s\n' "$rel" "not a regular file"; continue; fi
    # (review 4) the owner's host data that the qualification's results already summarise: the host's socket table,
    # the owner's sudo rules
    case $base in *netstat* | sudo-l | sudo-V*) printf 'exclude\t%s\t%s\n' "$rel" "owner host data (summarised in the results)"; continue ;; esac
    case /$rel/ in
      */helper/* | */pane/* | */runner/* | */capsule/* | */lima/* | */_config/* | */.lima/* | */d11-helper*/* | */*-control/*)
        printf 'exclude\t%s\t%s\n' "$rel" "operational state"; continue ;;
    esac
    case $base in
      *.key | *key | *.pem | *.p12 | *.pfx | id_rsa* | id_ecdsa* | id_ed25519* | id_dsa* | authorized_keys | known_hosts | *.sock | *token* | *credential* | *secret* | *password* | .env | *.env | *.ovpn)
        printf 'exclude\t%s\t%s\n' "$rel" "authentication material (by name)"; continue ;;
    esac
    ok=no
    case $rel in
      */*) t=${rel%%/*}; case " $q_export_trees " in *" $t "*) ok=yes ;; esac ;;
      *) for t in $q_export_top; do [ "$rel" = "$t" ] && ok=yes; done ;;
    esac
    [ "$ok" = yes ] || { printf 'exclude\t%s\t%s\n' "$rel" "not on the export allowlist"; continue; }
    sz=$(wc -c < "$d/$rel" | tr -d ' ')
    [ "$sz" -le 20971520 ] || { printf 'exclude\t%s\t%s\n' "$rel" "larger than 20 MB"; continue; }
    printf 'include\t%s\n' "$rel"
  done
}

# q_export_scan DIR [PATTERN-FILE...] -> the files under DIR (relative paths, one per line) that hold authentication
# material: a private-key block, a provider token or key assignment, or any line of a PATTERN-FILE as a literal string
# (q_export writes one from the qualification's own key files). Prints nothing when DIR is clean.
q_export_scan() {
  local d=$1 s
  shift
  (cd "$d" && grep -r -l -E -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'sk-ant-[A-Za-z0-9_-]{8,}' \
    -e '(ANTHROPIC_API_KEY|CLAUDE_CODE_OAUTH_TOKEN|OPENAI_API_KEY|AWS_SECRET_ACCESS_KEY)=[^[:space:]]' . 2> /dev/null)
  for s in "$@"; do
    [ -f "$s" ] && [ -s "$s" ] || continue
    (cd "$d" && grep -r -l -F -f "$s" . 2> /dev/null)
  done
}

# q_export QDIR EXPORT-DIR -> prints the archive EXPORT-DIR/<ID>-evidence.tar.gz (ID = QDIR's name); its unpacked
# view stays beside it as EXPORT-DIR/<ID>-evidence/. q_export_select's allowlist is copied; every copied file is then
# content-scanned (q_export_scan) against private-key blocks, provider tokens and the literal value of each operational
# secret of this qualification (the key files under the record's operational-state and under QDIR itself); a hit is
# removed and named. EXPORT-README.txt, EXPORT-MANIFEST (SHA-256 of every exported file) and EXPORT-EXCLUDED.txt (path
# and reason, never content) are added, scanned again, and the archive must list exactly the staged files. Returns 1,
# leaving no archive, when the export cannot be made clean. Nothing under QDIR or the operational state is changed.
q_export() {
  local qd=$1 ed=$2 id stg arc ost what rel why hits f n=0 x=0 sealv pat pdir qdp
  id=$(basename "$qd")
  stg=$ed/$id-evidence arc=$ed/$id-evidence.tar.gz
  [ -d "$qd" ] && [ ! -L "$qd" ] && [ -f "$qd/record" ] || { echo "export: $qd is not a qualification directory" >&2; return 1; }
  case $ed/ in "$qd"/*) echo "export: the export directory must be outside $qd" >&2; return 1 ;; esac
  qdp=$(cd -P "$qd" && pwd) || return 1
  ( umask 077 && mkdir -p "$ed" ) && chmod 700 "$ed" || return 1
  rm -rf "$stg" "$arc" "$stg.selection" # only this id's earlier export
  ( umask 077 && mkdir "$stg" ) || return 1
  # the literal secrets: every line of 16 characters or more of each key file of the operational state and of the
  # qualification directory (a shorter line cannot be key material and would match innocent text); kept in a private
  # file of the 0700 export directory, never on a command line, and removed before this returns
  ost=$(q_get "$qd/record" operational-state)
  # (review 2) the owner may remove the operational state once the qualification is final: then only QDIR's own key
  # files (if any) give literal patterns
  [ -n "$ost" ] && [ -d "$ost" ] && [ ! -L "$ost" ] || ost=""
  # (beside the secrets themselves when the operational state exists, so an interrupted export leaves no copy elsewhere)
  if [ -n "$ost" ]; then pat=$ost/.export-patterns.$$; else pat=$ed/.patterns.$$; fi
  (umask 077 && find "$qd" ${ost:+"$ost"} -type f \( -name '*.key' -o -name 'id_rsa' -o -name 'id_ed25519' -o -name 'id_ecdsa' -o -path '*/_config/user' \) -exec awk '{ sub(/\r$/, "") } length($0) >= 16' {} + 2> /dev/null > "$pat") ||
    { rm -f "$pat"; rm -rf "$stg"; return 1; }
  q_export_select "$qd" > "$stg.selection"
  : > "$stg/EXPORT-EXCLUDED.txt"
  while IFS=$'\t' read -r what rel why; do
    if [ "$what" = include ]; then
      # (review 1) checked again at the copy, and copied without following a link (a file replaced after selection)
      if [ -L "$qd/$rel" ] || [ ! -f "$qd/$rel" ]; then printf '%s\t%s\n' "$rel" "not a regular file (at copy)" >> "$stg/EXPORT-EXCLUDED.txt"; x=$((x + 1)); continue; fi
      # (amendment re-review 4) no directory on the way may have become a link: the file's physical directory must be
      # the one under QDIR its path names
      pdir=$(dirname "$rel")
      if [ "$pdir" != . ] && [ "$(cd -P "$qd/$pdir" 2> /dev/null && pwd)" != "$qdp/$pdir" ]; then
        printf '%s\t%s\n' "$rel" "a directory on its path is a link (at copy)" >> "$stg/EXPORT-EXCLUDED.txt"; x=$((x + 1)); continue
      fi
      mkdir -p "$stg/$(dirname "$rel")" && cp -P -p "$qd/$rel" "$stg/$rel" || { rm -rf "$stg" "$stg.selection" "$pat"; return 1; }
      [ ! -L "$stg/$rel" ] || { rm -rf "$stg" "$stg.selection" "$pat"; echo "export: $rel became a link while it was copied" >&2; return 1; }
      n=$((n + 1))
    else printf '%s\t%s\n' "$rel" "$why" >> "$stg/EXPORT-EXCLUDED.txt"; x=$((x + 1)); fi
  done < "$stg.selection"
  rm -f "$stg.selection"
  hits=$(q_export_scan "$stg" "$pat" | sed 's|^\./||' | LC_ALL=C sort -u)
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    rm -f "$stg/$f"
    printf '%s\t%s\n' "$f" "authentication material (content)" >> "$stg/EXPORT-EXCLUDED.txt"
    n=$((n - 1)) x=$((x + 1))
  done << EOF
$hits
EOF
  sealv="not checked"
  if command -v evidence_verify > /dev/null 2>&1; then
    if evidence_verify "$stg" 2> /dev/null; then sealv=yes; else sealv="no (an excluded file was sealed, or the qualification did not finish)"; fi
  fi
  {
    echo "D6-SEC v4.2 qualification $id: credential-safe evidence export (scripts/capsule/d6-sec-qualify export)"
    echo "stage $(q_get "$qd/record" stage); final $(q_get "$qd/record" final)"
    echo "revision $(q_get "$qd/record" revision); package commit $(q_get "$qd/record" package-commit)"
    echo "exported at $(date -u +%Y-%m-%dT%H:%M:%SZ): $n files; $x excluded (EXPORT-EXCLUDED.txt names them, no content)"
    echo "the qualification's own seals verify inside this export: $sealv"
    echo "rules: scripts/lib/qualification-lib.sh q_export_select (allowlist) and q_export_scan (content)"
  } > "$stg/EXPORT-README.txt"
  (cd "$stg" && find . -type f ! -name EXPORT-MANIFEST -print | LC_ALL=C sort | while IFS= read -r f; do if command -v shasum > /dev/null 2>&1; then shasum -a 256 "$f"; else sha256sum "$f"; fi; done) > "$stg/EXPORT-MANIFEST"
  hits=$(q_export_scan "$stg" "$pat" | sed 's|^\./||' | LC_ALL=C sort -u | tr '\n' ' ')
  rm -f "$pat"
  [ -z "$hits" ] || { echo "export: authentication material remains in: $hits; no archive made" >&2; rm -rf "$stg"; return 1; }
  tar -czf "$arc" -C "$ed" "$id-evidence" || { rm -f "$arc"; return 1; }
  [ "$(tar -tzf "$arc" | grep -v '/$' | sed "s|^$id-evidence/||" | LC_ALL=C sort)" = "$(cd "$stg" && find . -type f -print | sed 's|^\./||' | LC_ALL=C sort)" ] ||
    { echo "export: the archive does not list exactly the staged files" >&2; rm -f "$arc"; return 1; }
  chmod 600 "$arc"
  echo "$arc"
}

# ---- (Update 9C, F-U9B-2) the V3c control capsule's operational state: a SHORT private directory
# Lima 2.3.0 refuses an instance whose longest socket path, LIMA_HOME/INSTANCE/ssh.sock.1234567890123456, is not
# shorter than UNIX_PATH_MAX (104 on macOS). Under .local/qualification-state/<ID>/ (F-U8C-2) that path was 154 bytes and
# V3c's control capsule could never be created (vm-create-failed; limactl's own message reproduced in Update 9C). The
# control state is therefore allocated under the owner's home, outside every evidence tree, as
#   $HOME/.lockstep-q/XXXXXX          (0700, the owner's; mktemp's unique name; never a link)
# bound to its qualification by a marker file, and released only by that qualification. Its Lima home holds the
# control capsule's generated ssh key: it is never exported, and it is removed after D-11.
q_control_base() { printf '%s\n' "${LOCKSTEP_QSTATE_SHORT_BASE:-$HOME/.lockstep-q}"; }
q_control_instance=lockstep-d11c
q_control_headroom=16
# q_control_sock_len DIR -> the length of the longest socket path Lima derives for the control instance in DIR
q_control_sock_len() { local p="$1/capsules/lima/$q_control_instance/ssh.sock.1234567890123456"; echo "${#p}"; }
# q_control_sock_refusal DIR -> nothing when that path stays at least the headroom below the limit, or the reason
q_control_sock_refusal() {
  local n
  n=$(q_control_sock_len "$1")
  [ "$n" -le $((104 - 1 - q_control_headroom)) ] ||
    echo "the control capsule's Lima socket path would be $n bytes ($1/capsules/lima/$q_control_instance/ssh.sock.1234567890123456); macOS allows fewer than 104 and this check keeps $q_control_headroom in reserve"
}
q_owner_private_dir() { # DIR -> 0 when DIR is a real directory (not a link) of this user, mode 0700, without an ACL
  local l
  [ -d "$1" ] && [ ! -L "$1" ] || return 1
  [ "$(stat -f %u "$1" 2> /dev/null || stat -c %u "$1" 2> /dev/null)" = "$(id -u)" ] || return 1
  [ "$(stat -f %Lp "$1" 2> /dev/null || stat -c %a "$1" 2> /dev/null)" = 700 ] || return 1
  l=$(ls -lde "$1" 2> /dev/null) || return 1
  [ "$(printf '%s\n' "$l" | wc -l | tr -d ' ')" = 1 ] || return 1
  case $(printf '%s\n' "$l" | awk 'NR == 1 { print $1 }') in *+) return 1 ;; esac
  return 0
}
# q_control_alloc QID -> prints the new directory (exit 0), or the reason (exit 1). Nothing that exists is reused.
q_control_alloc() {
  local qid=$1 base d why
  [[ $qid =~ ^q-[0-9]{8}t[0-9]{6}z-[0-9a-f]{6}$ ]] || { echo "not a qualification id: $qid"; return 1; }
  base=$(q_control_base)
  case $base in /*) ;; *) echo "the control-state base $base is not absolute"; return 1 ;; esac
  if [ ! -e "$base" ] && [ ! -L "$base" ]; then (umask 077 && mkdir "$base") || { echo "$base cannot be made"; return 1; }; fi
  q_owner_private_dir "$base" || { echo "$base is not this user's private directory (a link, another owner, a mode other than 0700, or an ACL)"; return 1; }
  # the realpath is what Lima will use; it must be short too
  base=$(cd -P "$base" && pwd -P) || { echo "$base cannot be resolved"; return 1; }
  why=$(q_control_sock_refusal "$base/XXXXXX")
  [ -z "$why" ] || { echo "$why"; return 1; }
  d=$(umask 077 && mktemp -d "$base/XXXXXX") || { echo "a unique directory under $base cannot be made"; return 1; }
  q_owner_private_dir "$d" || { rm -rf "$d"; echo "$d is not private after creation"; return 1; }
  printf 'lockstep-control-state 1\nqualification %s\ncreated %s\n' "$qid" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$d/.lockstep-qualification" ||
    { rm -rf "$d"; echo "$d cannot be marked"; return 1; }
  printf '%s\n' "$d"
}
# q_control_release DIR QID -> "released", "absent" or the reason it was kept. Only a directory directly under the
# base, private, marked for exactly this qualification, with no process naming it, is removed (with what is in it).
q_control_release() {
  local d=$1 qid=$2 base procs
  [ -n "$d" ] || { echo absent; return 0; }
  if [ ! -e "$d" ] && [ ! -L "$d" ]; then echo absent; return 0; fi
  base=$(cd -P "$(q_control_base)" 2> /dev/null && pwd -P) || { echo "kept $d: the base cannot be resolved"; return 0; }
  [ "$(dirname "$d")" = "$base" ] || { echo "kept $d: not directly under $base"; return 0; }
  q_owner_private_dir "$d" || { echo "kept $d: not this user's private directory"; return 0; }
  [ "$(sed -n 's/^qualification //p' "$d/.lockstep-qualification" 2> /dev/null)" = "$qid" ] || { echo "kept $d: not marked for $qid"; return 0; }
  # (decided by the captured table, never by a pipeline's status: under pipefail an early grep -q exit would SIGPIPE ps
  # and read as "nothing uses it")
  # (review L1) a control capsule's record left behind (its destroy failed) keeps the state for the named recovery
  [ ! -e "$d/capsules/records/d11c" ] || { echo "kept $d: the control capsule d11c remains (its record)"; return 0; }
  procs=$(ps -ww -A -o args= 2> /dev/null) && [ -n "$procs" ] || { echo "kept $d: the process table cannot be read"; return 0; }
  procs="$procs"$'\n'
  case $procs in *"$d/"* | *"$d "* | *"$d"$'\t'* | *"$d"$'\n'*) echo "kept $d: a process still uses it"; return 0 ;; esac
  rm -rf "$d" && echo released || echo "kept $d: it could not be removed"
}

# ---- (Update 9C §8) what a qualification that did not pass needs next, from its own results (never "a new package"
# by default). One line per kind present:
#   recovery   a RECOVERY REQUIRED line                                      -> recover the host first
#   exposure   a FAIL showing an exposure (an open path, a delivered nonce, an admission during the loss, a
#              connection outliving the restore) or of the installed policy's own identity (V0, V0b, V1, V1b, V1c, V2)
#                                                                             -> a possible runtime or firewall defect
#   other      any other FAIL                                                 -> diagnose; a harness defect needs a revision
#   missing    BLOCKED or NOT_RUN                                             -> a prerequisite was missing
#   uncertain  INCONCLUSIVE                                                   -> the evidence was incomplete
q_failure_kinds() { # RESULTS.TSV -> the kinds present, in that order, one per line ("none" without results)
  [ -f "$1" ] || { echo none; return 0; }
  awk -F '\t' '
    $3 ~ /RECOVERY REQUIRED/ { k["recovery"] = 1 }
    $1 == "FAIL" && ($3 ~ /was OPEN|received the probe|recorded the probe|ADMITTED|delivers after the restore|reached the host|received data|\(delivered\)|a run during the loss|the loss was not detected|reads A.s workspace|reached the host.s LAN/ ||
      $2 ~ /^(V1|V2|V1b|V1c|V0|V0b)$/) { k["exposure"] = 1; next }
    $1 == "FAIL" { k["other"] = 1 }
    $1 == "BLOCKED" || $1 == "NOT_RUN" { k["missing"] = 1 }
    $1 == "INCONCLUSIVE" { k["uncertain"] = 1 }
    END { n = split("recovery exposure other missing uncertain", o, " "); for (i = 1; i <= n; i++) if (o[i] in k) print o[i] }' "$1" 2> /dev/null
  return 0
}
q_failure_next() { # RESULTS.TSV -> one sentence for NEXT (no reboot in any case)
  local k s=""
  for k in $(q_failure_kinds "$1"); do
    case $k in
      recovery) s="$s recover the host first (the RECOVERY line);" ;;
      exposure) s="$s a FAIL shows an exposure or a policy-identity failure: a possible runtime or firewall defect, for a separate decision (a new package only if the policy or runtime is at fault; never an automatic rollback);" ;;
      other) s="$s other FAILs need diagnosis (a qualification-harness defect needs a new revision; the installed package stays);" ;;
      missing) s="$s BLOCKED or NOT_RUN criteria lacked a prerequisite: provide it, then start again (the installed package is recognised);" ;;
      uncertain) s="$s INCONCLUSIVE criteria lacked decisive evidence: the qualification harness must obtain it;" ;;
      none) s="$s there are no D-11 results: the record and lifecycle.log name what stopped it;" ;;
    esac
  done
  [ -n "$s" ] || s=" the results name no failing criterion: read the record (the failure is the lifecycle's own);"
  printf '%s\n' "${s# }"
}
