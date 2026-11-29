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

# ---- (Update 8C amendment, F-U8C-2) the credential-safe evidence export
# q_export_select QDIR -> one line per file under QDIR, sorted: "include<TAB>PATH" or "exclude<TAB>PATH<TAB>REASON".
# An ALLOWLIST: only the lifecycle's own files at the top and the evidence trees prepare/, install/, d11/ and
# post-reboot/; within them only regular files whose name and path are not those of authentication material or
# operational state, at most 20 MB each. Everything else (a link, a key, a helper or Lima state, a stray directory)
# is excluded and named. The content scan (q_export_scan) runs after.
q_export_top='record record.final final-matrix.tsv lifecycle.log resume.log build.log prepare.out installed-identity.txt installed-identity-post-reboot.txt SHA256SUMS'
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
    case $base in *netstat* | sudo-l) printf 'exclude\t%s\t%s\n' "$rel" "owner host data (summarised in the results)"; continue ;; esac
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
      */*) t=${rel%%/*}; case $t in prepare | install | d11 | post-reboot) ok=yes ;; esac ;;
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
