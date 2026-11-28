# Phase 6 Update 8C (F-U8B-2): the qualification lifecycle's decisions, pure over files and values, for
# scripts/capsule/d6-sec-qualify and scripts/lib/check-qualification-lib. Sourced; nothing here runs on its own.

# The MANUAL lines of the attended D-11 that the lifecycle itself settles (docs/gates/P6-U8C/obligations.md):
#   V10 the post-reboot checks (resume), V16 and V0d the owner's observations, V17 a rollback-only check.
q_known_manual=$'^MANUAL\t(V10|V16|V17|V0d)\t'
q_manual_line=$'^MANUAL\t'

# q_d11_disposition RESULTS.TSV -> "eligible" or "fail: REASON". Eligible for the reboot only when the attended run has
# no FAIL, BLOCKED, NOT_RUN or INCONCLUSIVE line, every MANUAL line is one the lifecycle settles, and V21 (the product
# admission) passed. MEASURED and ACCEPTED_RESIDUAL lines decide nothing.
q_d11_disposition() {
  local r=$1 bad unknown
  [ -s "$r" ] || { echo "fail: no D-11 results"; return; }
  bad=$(awk -F '\t' '$1 == "FAIL" || $1 == "BLOCKED" || $1 == "NOT_RUN" || $1 == "INCONCLUSIVE" { print $1 " " $2 }' "$r" | sort | uniq -c | tr '\n' ';')
  unknown=$(grep "$q_manual_line" "$r" | grep -v -E "$q_known_manual" | cut -f 2 | tr '\n' ' ')
  [ -z "$bad" ] || { echo "fail: $bad"; return; }
  [ -z "$unknown" ] || { echo "fail: unreconciled MANUAL lines: $unknown"; return; }
  awk -F '\t' '$1 == "PASS" && $2 == "V21" { f = 1 } END { exit !f }' "$r" || { echo "fail: no PASS for V21 (the product admission)"; return; }
  awk -F '\t' '$1 == "PASS" && $2 == "SMOKE" { f = 1 } END { exit !f }' "$r" || { echo "fail: no PASS for the capsule-control smoke test"; return; }
  echo eligible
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

# q_final POST-EXIT SEALS(yes|no) POST-VERDICT-LINE -> PASS or "FAIL (...)": only a post-reboot run that exited 0 with
# VERDICT PASS, every seal verifying, makes the qualification PASS (its attended part was already eligible).
q_final() {
  case $1:$2:$3 in
    0:yes:*"VERDICT PASS "*) echo PASS ;;
    *) echo "FAIL (post-reboot: ${3:-no verdict}; seals $2)" ;;
  esac
}
