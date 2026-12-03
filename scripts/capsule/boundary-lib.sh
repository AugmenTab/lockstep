# Boundary-user execution (Phase 6 Update 5, E-U4-1): what the trusted capsule helper, the preflight and the
# unattended attestation share. Sourced; nothing here runs on its own, nothing here changes anything.
#
# A capsule configuration of version 2 (DIR/capsule/config, the owner's, mode 0600) selects boundary-user execution
# explicitly and binds every identity it depends on, in this exact order:
#
#   lockstep-capsule 2
#   runtime-state ABSOLUTE-DIR                  owned by the boundary user, its group shared with the owner
#   capsule NAME
#   project NAME
#   verify-capsule NAME
#   lockstep-project UUID
#   execution boundary-user
#   boundary-user USER                          e.g. _lockstep_capsule (never root, never the helper's own user)
#   runtime /usr/local/libexec/lockstep/scripts/capsule-runtime   (the only accepted value)
#   runtime-release sha256:HEX                  the installed release-manifest's digest
#   host-boundary-rules sha256:HEX              the rules-sha256 of DIR/capsule/host-boundary (the policy identity)
#   exchange ABSOLUTE-DIR                       the run exchange: the OWNER's (this helper's user), group the boundary
#                                               user's, mode 0750 (the boundary user reads it, never writes or renames
#                                               in it; only each run's .capsule-out is open to its writes)
#
# The runtime then runs only as `/usr/bin/sudo -n -H -u USER -- RUNTIME --state STATE OP ARGS...`, built here and
# nowhere else; there is no path back to running it as the helper's user. A version 1 configuration is the existing
# attended mode, unchanged. Nothing is inferred from an executable named sudo existing.

bl_runtime_path=/usr/local/libexec/lockstep/scripts/capsule-runtime
bl_sudo=/usr/bin/sudo

# GNU stat first: there `stat -f` means the file system and can succeed with the wrong answer.
bl_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1" 2>/dev/null; }
bl_uid() { stat -c %u "$1" 2>/dev/null || stat -f %u "$1" 2>/dev/null; }
bl_gid() { stat -c %g "$1" 2>/dev/null || stat -f %g "$1" 2>/dev/null; }
bl_sha256() {
  if command -v shasum > /dev/null 2>&1; then shasum -a 256 "$1" | cut -d ' ' -f 1
  else sha256sum "$1" | cut -d ' ' -f 1
  fi
}
# Whether MODE (octal digits) lets group or others write.
bl_writable_by_others() { case $1 in *[2367][0-7] | *[2367]) return 0 ;; *) return 1 ;; esac; }

# ---- Update 8B (R5): ONE host-boundary admission decision for the preflight and the execution boundary.
# bl_attestation_decision EXIT OUTPUT -> "pass", "fail CODE" or "unverified": exactly
# Lockstep.Kernel.HostBoundary.parseAttestation (the Supervisor's), proven equal on the shared case table
# test/fixtures/host-boundary/attestation-decisions.txt (scripts/lib/check-r5-admission and HostBoundaryTest).
# The first line mentioning host-boundary-effective decides: PASS (whitespace-trimmed) with exit 0 passes; with exit
# 1, "FAIL host-boundary-effective: CODE: ..." with CODE of a-z and '-' only fails with that code; anything else (a
# WARN, another exit, a mangled line, no line) is unverified.
bl_attestation_decision() {
  local rc=$1 line code LC_ALL=C # [a-z] as Char.isAsciiLower, whatever the caller's locale (review R5-2f)
  line=$(printf '%s\n' "$2" | grep -F -m 1 'host-boundary-effective')
  if [ "$rc" = 0 ] && [ "$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')" = "PASS host-boundary-effective" ]; then
    echo pass
    return
  fi
  if [ "$rc" = 1 ]; then
    case $line in
      "FAIL host-boundary-effective: "*)
        code=${line#FAIL host-boundary-effective: }
        code=${code%%:*}
        if [[ $code =~ ^[a-z-]+$ ]]; then echo "fail $code"; return; fi ;;
    esac
  fi
  echo unverified
}
# bl_boundary_attest HELPER-STATE -> two lines: the decision (as above), then the attestation's own line. The
# attestation is run exactly as the Supervisor runs it (Lockstep.Effects.HostBoundary.attest and
# EngineWorker.boundaryFromEnvironment): the script LOCKSTEP_HOST_BOUNDARY_ATTEST names (absolute; this repository's
# scripts/capsule/host-boundary-effective when unset), arguments --helper-state DIR --unattended, from /, with only
# PATH=/usr/bin:/bin:/usr/sbin:/sbin and LC_ALL=C, at most 10 s and 4096 bytes of output. A script that cannot run,
# runs too long or says too much is unverified, never passed.
bl_lib_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
bl_boundary_attest() {
  local script=${LOCKSTEP_HOST_BOUNDARY_ATTEST:-$bl_lib_dir/host-boundary-effective} out rc d so se
  case $script in /*) ;; *) printf 'unverified\nLOCKSTEP_HOST_BOUNDARY_ATTEST is not an absolute path\n'; return 0 ;; esac
  [ -f "$script" ] && [ -x "$script" ] || { printf 'unverified\nthe attestation %s cannot be run\n' "$script"; return 0; }
  # Review R5-2/9: stdout and stderr go to private files (never $(...): a lingering grandchild holding the pipe would
  # outlast the deadline, and $(...) drops trailing newlines and NUL bytes the Supervisor counts). Each is limited to
  # 4096 BYTES, as runDirect's limitStdoutBytes/limitStderrBytes; over that, or holding a NUL or any non-ASCII byte
  # (which Text decoding would read differently), the attestation is unverified.
  d=$(mktemp -d "${TMPDIR:-/tmp}/lockstep-attest.XXXXXX") || { printf 'unverified\nno temporary directory\n'; return 0; }
  so=$d/stdout se=$d/stderr
  (cd / && exec env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C "$bl_lib_dir/../lib/bounded" 10 "$script" --helper-state "$1" --unattended) > "$so" 2> "$se" < /dev/null
  rc=$?
  if [ "$(wc -c < "$so" | tr -d ' ')" -gt 4096 ] || [ "$(wc -c < "$se" | tr -d ' ')" -gt 4096 ]; then
    rm -rf "$d"; printf 'unverified\nthe attestation printed more than 4096 bytes on a stream\n'; return 0
  fi
  # (counted with wc: a NUL cannot be seen through $(...))
  if [ "$(LC_ALL=C tr -d '\011\012\015\040-\176' < "$so" | wc -c | tr -d ' ')" != 0 ]; then
    rm -rf "$d"; printf 'unverified\nthe attestation printed a NUL, control or non-ASCII byte\n'; return 0
  fi
  out=$(cat "$so")
  rm -rf "$d"
  bl_attestation_decision "$rc" "$out"
  printf '%s\n' "$(printf '%s\n' "$out" | grep -F -m 1 'host-boundary-effective' || echo "no attestation line (exit $rc)")"
}

# bl_config FILE: reads a version 2 configuration into bl_state, bl_capsule, bl_project, bl_verify, bl_lproject,
# bl_user, bl_runtime, bl_release, bl_rules. Prints nothing and returns 0, or prints the reason and returns 1.
bl_config() {
  local f=$1 line n=0
  bl_state="" bl_capsule="" bl_project="" bl_verify="" bl_lproject="" bl_user="" bl_runtime="" bl_release="" bl_rules="" bl_exchange=""
  [ -f "$f" ] && [ ! -L "$f" ] || { echo "the capsule configuration $f is missing"; return 1; }
  if grep -q '[^ -~]' "$f" || [ "$(wc -c < "$f" | tr -d ' ')" -gt 2048 ]; then echo "the capsule configuration is malformed"; return 1; fi
  while IFS= read -r line; do
    n=$((n + 1))
    case $n:$line in
      "1:lockstep-capsule 2") ;;
      2:runtime-state\ /*) bl_state=${line#runtime-state } ;;
      3:capsule\ *) bl_capsule=${line#capsule } ;;
      4:project\ *) bl_project=${line#project } ;;
      5:verify-capsule\ *) bl_verify=${line#verify-capsule } ;;
      6:lockstep-project\ *) bl_lproject=${line#lockstep-project } ;;
      "7:execution boundary-user") ;;
      8:boundary-user\ *) bl_user=${line#boundary-user } ;;
      9:runtime\ *) bl_runtime=${line#runtime } ;;
      10:runtime-release\ sha256:*) bl_release=${line#runtime-release sha256:} ;;
      11:host-boundary-rules\ sha256:*) bl_rules=${line#host-boundary-rules sha256:} ;;
      12:exchange\ /*) bl_exchange=${line#exchange } ;;
      *) echo "the capsule configuration is malformed (line $n)"; return 1 ;;
    esac
  done < "$f"
  [ "$n" = 12 ] || { echo "the capsule configuration is incomplete (version 2 needs 12 lines)"; return 1; }
  [[ $bl_state =~ ^/[A-Za-z0-9._/-]+$ ]] || { echo "runtime-state must be a plain absolute path"; return 1; }
  [[ $bl_exchange =~ ^/[A-Za-z0-9._/-]+$ ]] || { echo "exchange must be a plain absolute path"; return 1; }
  case $bl_exchange/ in "$bl_state"/*) echo "the exchange must not be inside the runtime state (the boundary user's)"; return 1 ;; esac
  [[ $bl_capsule =~ ^[a-z][a-z0-9-]{2,30}[a-z0-9]$ ]] || { echo "invalid capsule name"; return 1; }
  [[ $bl_verify =~ ^[a-z][a-z0-9-]{2,30}[a-z0-9]$ ]] && [ "$bl_verify" != "$bl_capsule" ] || { echo "invalid verify-capsule"; return 1; }
  [[ $bl_project =~ ^[a-z0-9][a-z0-9-]{1,62}$ ]] || { echo "invalid project name"; return 1; }
  [[ $bl_lproject =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || { echo "invalid lockstep-project"; return 1; }
  [[ $bl_user =~ ^_?[a-z][a-z0-9_-]{0,30}$ ]] || { echo "invalid boundary-user"; return 1; }
  [ "$bl_runtime" = "$bl_runtime_path" ] || { echo "runtime must be $bl_runtime_path (the root-owned installed runtime)"; return 1; }
  [[ $bl_release =~ ^[0-9a-f]{64}$ ]] || { echo "invalid runtime-release"; return 1; }
  [[ $bl_rules =~ ^[0-9a-f]{64}$ ]] || { echo "invalid host-boundary-rules"; return 1; }
  return 0
}

# bl_version FILE: the configuration's version line (1, 2, or nothing).
bl_version() { sed -n '1s/^lockstep-capsule \([0-9]\)$/\1/p' "$1" 2>/dev/null; }

# bl_user_ok USER: prints the user's uid; returns 1 (printing the reason) for a user that is missing, root or the
# caller itself.
bl_user_ok() {
  local uid
  uid=$(id -u "$1" 2>/dev/null)
  [[ $uid =~ ^[0-9]+$ ]] || { echo "the boundary user $1 does not exist on this host"; return 1; }
  [ "$uid" != 0 ] || { echo "the boundary user $1 is root"; return 1; }
  [ "$uid" != "$(id -u)" ] || { echo "the boundary user $1 is this helper's own user"; return 1; }
  echo "$uid"
}

# bl_runtime_trusted RUNTIME RELEASE: the installed runtime is a regular root-owned file that no one else can
# change, in root-owned directories no one else can change, beside a root-owned release-manifest whose digest is
# RELEASE. Prints the reason when not; nothing otherwise. (The runtime checks its own files against the manifest.)
bl_runtime_trusted() {
  local rt=$1 want=$2 d root manifest m
  [ -f "$rt" ] && [ ! -L "$rt" ] || { echo "runtime-missing: $rt is not an installed regular file"; return 0; }
  [ "$(bl_uid "$rt")" = 0 ] || { echo "runtime-untrusted: $rt is not owned by root"; return 0; }
  m=$(bl_mode "$rt")
  if bl_writable_by_others "$m"; then echo "runtime-untrusted: $rt is writable by group or others"; return 0; fi
  d=$(dirname "$rt")
  while :; do
    [ -d "$d" ] && [ ! -L "$d" ] || { echo "runtime-untrusted: $d is not a real directory"; return 0; }
    [ "$(bl_uid "$d")" = 0 ] || { echo "runtime-untrusted: $d is not owned by root"; return 0; }
    m=$(bl_mode "$d")
    if bl_writable_by_others "$m"; then echo "runtime-untrusted: $d is writable by group or others"; return 0; fi
    [ "$d" = / ] && break
    d=$(dirname "$d")
  done
  root=$(dirname "$(dirname "$rt")")
  manifest=$root/release-manifest
  [ -f "$manifest" ] && [ ! -L "$manifest" ] && [ "$(bl_uid "$manifest")" = 0 ] || { echo "runtime-untrusted: no root-owned release-manifest beside the runtime"; return 0; }
  m=$(bl_mode "$manifest")
  if bl_writable_by_others "$m"; then echo "runtime-untrusted: the release-manifest is writable by group or others"; return 0; fi
  [ "$(bl_sha256 "$manifest")" = "$want" ] || { echo "runtime-release-wrong: the installed release is not the configured one"; return 0; }
}

# The process-list lines (uid, arguments) of Lima host agents of CAPSULE in this STATE: Lima starts each with its
# instance directory in its arguments (--pidfile STATE/capsules/lima/lockstep-CAPSULE/ha.pid), so a host agent of
# another Lima home, or a process merely named like one elsewhere, is not taken for it (R-U5-B6).
bl_hostagent_lines() { # STATE CAPSULE
  # -ww: never truncated, so the instance directory cannot drop out of a long argument list (R-U5-B11).
  ps -ww -A -o uid= -o args= 2>/dev/null | sed 's/^ *//' | grep -F -- "$1/capsules/lima/lockstep-$2/" | grep -E '^[0-9]+ .*hostagent'
}

# bl_hostagents UID STATE CAPSULE...: every Lima host agent of these capsules runs as UID. Prints the reason when not.
# (Every guest TCP/UDP socket is the host agent's, M1/M2, so the host firewall's uid rule must match it.)
bl_hostagents() {
  local want=$1 st=$2 c line uid
  shift 2
  # A process list that cannot be read shows nothing, which must not read as "no wrong host agent".
  [ -n "$(ps -A -o pid= 2>/dev/null)" ] || { echo "the process list cannot be read"; return 0; }
  for c in "$@"; do
    [ -n "$c" ] || continue
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      uid=${line%% *}
      if [ "$uid" != "$want" ]; then echo "the host agent of $c runs as uid $uid, not the boundary user's $want"; return 0; fi
    done << EOF
$(bl_hostagent_lines "$st" "$c")
EOF
  done
}

# bl_running_hostagent STATE CAPSULE: whether that capsule's host agent runs.
bl_running_hostagent() {
  [ -n "$(bl_hostagent_lines "$1" "$2")" ]
}

# bl_ancestors_ok DIR: every directory above DIR is a real directory of root's that nobody else can write, or root's
# and sticky (/Users/Shared): no one but root can replace or rename a component of the path (Update 6A, U6-D1).
# Prints the reason when not. (Sticky by test -k: macOS stat %Lp does not show the bit.)
bl_ancestors_ok() {
  local d
  d=$(dirname "$1")
  while :; do
    [ -d "$d" ] && [ ! -L "$d" ] || { echo "$d, above $1, is not a real directory"; return 0; }
    [ "$(bl_uid "$d")" = 0 ] || { echo "$d, above $1, is not root's"; return 0; }
    if [ ! -k "$d" ] && bl_writable_by_others "$(bl_mode "$d")"; then echo "$d, above $1, is writable by group or others"; return 0; fi
    [ "$d" = / ] && break
    d=$(dirname "$d")
  done
}

# bl_state_ok STATE UID: the runtime state belongs to the boundary user, its group cannot write it, others cannot
# use it, and its path is root's. Prints the reason.
bl_state_ok() {
  local why
  why=$(bl_ancestors_ok "$1")
  [ -z "$why" ] || { echo "the runtime state's path is not trusted: $why"; return 0; }
  [ -d "$1" ] && [ ! -L "$1" ] || { echo "the runtime state $1 is not a directory"; return 0; }
  [ "$(bl_uid "$1")" = "$2" ] || { echo "the runtime state $1 belongs to uid $(bl_uid "$1"), not the boundary user's $2"; return 0; }
  case $(bl_mode "$1") in *[0-7][0145]0) ;; *) echo "the runtime state $1 is writable by its group or open to others"; return 0 ;; esac
}

# bl_exchange_ok DIR GID: the run exchange is this user's own real directory, its group the boundary user's, mode
# 0750: the boundary user can read what is put there but cannot add, rename or replace anything in it.
bl_exchange_ok() {
  local why
  why=$(bl_ancestors_ok "$1")
  [ -z "$why" ] || { echo "the exchange's path is not trusted: $why"; return 0; }
  [ -d "$1" ] && [ ! -L "$1" ] && [ -O "$1" ] || { echo "the exchange $1 is not a directory of this user's"; return 0; }
  [ "$(bl_gid "$1")" = "$2" ] || { echo "the exchange $1 is not in the boundary user's group"; return 0; }
  [ "$(bl_mode "$1")" = 750 ] || { echo "the exchange $1 must have mode 0750"; return 0; }
}

# bl_tar_safe FILE: an archive the boundary user's runtime sent holds regular files and directories only, relative
# names without "..", at most 200000 entries, no entry over 1 GiB, at most 4 GiB in all (as the runtime checks the
# guest's). The helper checks it again, on its own private copy, before extracting anything.
bl_tar_safe() {
  local line n=0 name size total=0
  while IFS= read -r line; do
    n=$((n + 1))
    [ $n -le 200000 ] || return 1
    case ${line:0:1} in - | d) ;; *) return 1 ;; esac
    case $line in *" link to "* | *" -> "*) return 1 ;; esac
    size=$(printf '%s\n' "$line" | awk '{ for (i = 3; i <= NF; i++) if ($i ~ /^[A-Z][a-z][a-z]$/) { print $(i - 1); exit } }')
    [[ $size =~ ^[0-9]{1,13}$ ]] || return 1
    [ "$size" -le 1073741824 ] || return 1
    total=$((total + size))
    [ "$total" -le 4294967296 ] || return 1
  done < <(tar -tvf "$1" 2>/dev/null)
  while IFS= read -r name; do
    case $name in /* | ../* | */../* | */.. | ..) return 1 ;; esac
  done < <(tar -tf "$1" 2>/dev/null)
  return 0
}
