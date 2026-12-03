# Phase 6 Update 8C (F-U8B-4): ONE way an operator script finalizes its evidence. Sourced; nothing runs on its own.
#
#   evidence_seal DIR     writes DIR/SHA256SUMS over every regular file under DIR (nested SHA256SUMS included, only
#                         DIR's own excluded), then verifies DIR and every nested manifest; returns 1 when anything
#                         does not verify. The caller seals LAST: every log and result is written and closed first, and
#                         nothing under DIR is written afterwards (a final message goes to the terminal only).
#   evidence_verify DIR   every SHA256SUMS under DIR (DIR's own and nested ones) verifies, and DIR's own exists;
#                         prints each failure; returns 1 on any.
#   evidence_settle FILE  waits (at most 10 s) until FILE stops growing: for a log another process (a tee) may still
#                         be finishing when its writer has returned.
# Paths with newlines are refused (the manifest is line-based).

ev_sha() { if command -v shasum > /dev/null 2>&1; then shasum -a 256 "$@"; else sha256sum "$@"; fi; }
ev_check() { if command -v shasum > /dev/null 2>&1; then shasum -a 256 -c "$@"; else sha256sum -c "$@"; fi; }

evidence_seal() {
  local d=$1 tmp
  [ -d "$d" ] && [ ! -L "$d" ] || { echo "evidence_seal: $d is not a directory" >&2; return 1; }
  if (cd "$d" && find . -type f -name "*
*" | grep -q .); then echo "evidence_seal: a file name under $d holds a newline" >&2; return 1; fi
  tmp=$d/.SHA256SUMS.$$
  (cd "$d" && find . -type f ! -path ./SHA256SUMS ! -path "./.SHA256SUMS.$$" -print | LC_ALL=C sort | while IFS= read -r f; do ev_sha "$f" || exit 1; done) > "$tmp" ||
    { rm -f "$tmp"; echo "evidence_seal: could not hash $d" >&2; return 1; }
  mv -f "$tmp" "$d/SHA256SUMS" || { rm -f "$tmp"; return 1; }
  evidence_verify "$d"
}

evidence_verify() {
  local d=$1 m bad=0 list
  [ -f "$d/SHA256SUMS" ] || { echo "evidence_verify: $d has no SHA256SUMS" >&2; return 1; }
  list=$(cd "$d" && find . -type f -name SHA256SUMS -print | LC_ALL=C sort)
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    [ -s "$d/$m" ] || continue # an empty manifest: an empty directory
    if ! (cd "$d/$(dirname "$m")" && ev_check SHA256SUMS > /dev/null 2> /dev/null); then
      echo "evidence_verify: $d/$m does not verify" >&2
      bad=1
    fi
  done << EOF
$list
EOF
  [ "$bad" = 0 ]
}

evidence_settle() {
  local f=$1 a b i=0
  while [ $i -lt 20 ]; do
    a=$(wc -c < "$f" 2> /dev/null | tr -d ' ')
    sleep 0.5
    b=$(wc -c < "$f" 2> /dev/null | tr -d ' ')
    [ "$a" = "$b" ] && return 0
    i=$((i + 1))
  done
  return 1
}
