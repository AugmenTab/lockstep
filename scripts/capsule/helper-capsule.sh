# The runner channel's capsule mode (Phase 5; docs/architecture/dev-capsules.md §5, §6, §8; contracts
# C-P5.5, C-P5.6). Sourced by scripts/control-helper; nothing here runs on its own.
#
# Off unless the owner made DIR/capsule (0700) with DIR/capsule/config (0600):
#
#   lockstep-capsule 1
#   runtime-state ABSOLUTE-DIR          the Capsule Runtime's --state
#   capsule NAME                        the Engineer's capsule (provisioned, audited)
#   project NAME                        the project it belongs to
#   verify-capsule NAME                 (optional) a second capsule for verification, with snapshot "verify"
#
# When on, the Supervisor's run requests are unchanged; only where they run changes:
#   run-readonly, run-write   the argument vector runs in the Engineer's capsule (/work/tree); a
#                             writing run's tree comes back as regular files, protected files kept
#   run-verify                the verification capsule, restored from its trusted "verify" snapshot
#                             first, the Supervisor's tree pushed in; never the Engineer's VM. Refused
#                             (verification-environment-missing) when no verification capsule is set
#   run-live-*                the provider container as before, but with NO built-in tool and no tree:
#                             its only tool is the capsule bridge, served by the runtime in the
#                             Engineer's capsule. An argument vector that does not disable the built-in
#                             tools (--tools "") or that names its own MCP configuration is refused.
# The service learns only that capsule mode is on: DIR/runner/capsule ("lockstep-capsule 1 NAME").
#
# Phase 6 Update 5 (E-U4-1): a configuration of version 2 ("lockstep-capsule 2", scripts/capsule/boundary-lib.sh has
# its eleven lines) selects boundary-user execution. Every Capsule Runtime call is then exactly
#   /usr/bin/sudo -n -H -u BOUNDARY-USER -- /usr/local/libexec/lockstep/scripts/capsule-runtime --state STATE OP ARGS
# built by caprt below from the owner's configuration alone (no model, project or guest chooses any part of it),
# and there is no path back to running the runtime as this helper's user: a refused transition, a missing user, a
# runtime that is not the configured root-owned release, a state the user does not own, or a host agent under
# another uid refuses the run (capsule-boundary-refused). The runtime cannot read this helper's private state, so a
# run's tree, input and argument vector go through an exchange directory in the runtime's state (its group is
# shared with this helper's user), and what it brings back is copied out and owned here before it is used. The
# helper announces the mode it runs in: DIR/runner/capsule-boundary (read by the unattended attestation).

capsule_mode=0
capsule_dir=$state/capsule
cap_rt=$root/scripts/capsule-runtime
cap_bridge=$root/scripts/runner/provider/capsule-bridge
cap_state=""
cap_name=""
cap_project=""
cap_verify=""
cap_lockstep_project=""
cap_limit=0
# Boundary-user execution (version 2): off until a version 2 configuration is accepted.
cap_v2=0
cap_user=""
cap_uid=""
cap_gid=""
cap_release=""
cap_rules=""
cap_exchange=""
cap_config_digest=""
if [ -f "$root/scripts/capsule/boundary-lib.sh" ]; then
  # shellcheck source=scripts/capsule/boundary-lib.sh
  . "$root/scripts/capsule/boundary-lib.sh"
fi

# The owner asked for capsule mode (DIR/capsule exists) but it cannot be used: every run is refused
# (capsule-mode-unavailable), never sent to the Phase 4 containers instead (P5.5 review finding 6).
capsule_off() { log "capsule mode UNAVAILABLE, every run is refused: $1"; capsule_mode=2; return 0; }

# The one way the Capsule Runtime is run. Version 2: as the boundary user, through sudo's noninteractive
# transition, the installed runtime only; a refused transition fails the call (never a second try as this user).
caprt() {
  if [ "$cap_v2" = 1 ]; then
    "$bl_sudo" -n -H -u "$cap_user" -- "$cap_rt" --state "$cap_state" "$@"
  else
    "$cap_rt" --state "$cap_state" "$@"
  fi
}

# Version 2: why the boundary path cannot be used now (nothing when it can). Made at start and before every run: the
# configuration unchanged since the start, the host-boundary record still the one it names, the boundary user the
# same, the runtime the configured root-owned release, the state the user's, and every host agent of the two
# capsules running as the user.
capsule_boundary_check() {
  local why hb=$capsule_dir/host-boundary
  [ "$(bl_sha256 "$capsule_dir/config")" = "$cap_config_digest" ] || { echo "the capsule configuration changed since the helper started; restart the helper"; return 0; }
  [ -f "$hb" ] && [ ! -L "$hb" ] && grep -qx "capsule-user $cap_user" "$hb" && grep -qx "rules-sha256 $cap_rules" "$hb" ||
    { echo "the host-boundary record does not name the configured boundary user and policy (stale configuration)"; return 0; }
  [ "$(id -u "$cap_user" 2> /dev/null)" = "$cap_uid" ] || { echo "the boundary user $cap_user is missing or changed"; return 0; }
  why=$(bl_runtime_trusted "$cap_rt" "$cap_release")
  [ -z "$why" ] || { echo "$why"; return 0; }
  why=$(bl_state_ok "$cap_state" "$cap_uid")
  [ -z "$why" ] || { echo "$why"; return 0; }
  why=$(bl_hostagents "$cap_uid" "$cap_state" "$cap_name" "$cap_verify")
  [ -z "$why" ] || { echo "$why"; return 0; }
  why=$(bl_exchange_ok "$cap_exchange" "$cap_gid")
  [ -z "$why" ] || { echo "$why"; return 0; }
}

# Update 8B (R5): the execution boundary of an unattended capsule run. Before EVERY run the boundary path must hold
# (capsule_boundary_check) AND the effective host policy must attest, through the same decision the preflight uses
# (boundary-lib's bl_boundary_attest: the Supervisor's attestation command, read as parseAttestation reads it). A
# preflight that passed earlier authorizes nothing here: a policy lost since (a flushed child, lo0 re-skipped, the
# root helper stopped) refuses the next run (capsule-boundary-refused). Not at the helper's start: the attestation
# requires this helper's own announcement, which follows the start check.
capsule_run_admission() {
  local d why
  d=$(capsule_admission_decision)
  case $(printf '%s\n' "$d" | sed -n '2p') in
    # (review A3) never empty: an empty refusal would admit
    path) why=$(printf '%s\n' "$d" | sed -n '3p'); echo "${why:-the boundary-user path does not hold}" ;;
    attestation)
      case $(printf '%s\n' "$d" | sed -n '1p') in
        pass) ;;
        *) echo "the host boundary does not attest ($(printf '%s\n' "$d" | sed -n '1p')): $(printf '%s\n' "$d" | sed -n '3p')" ;;
      esac ;;
    *) echo "the admission decision could not be made" ;;
  esac
}

# Update 8C (R1): THE admission decision, for the per-run gate above and for the Supervisor's attest-boundary request
# (control-helper execute_attest). Three lines: the decision (pass, fail CODE, unverified), what decided it (path: the
# boundary path does not hold, decision fail capsule-boundary-refused; attestation: bl_boundary_attest's decision),
# and the detail. Made afresh every time: nothing an earlier call found is reused.
capsule_admission_decision() {
  local why att
  if [ "${cap_v3:-0}" = 1 ]; then capsule_v3_decision; return 0; fi
  why=$(capsule_boundary_check)
  if [ -n "$why" ]; then printf 'fail capsule-boundary-refused\npath\n%s\n' "$(printf '%s' "$why" | tr '\n' ' ' | sed 's/^ *//')"; return 0; fi
  att=$(bl_boundary_attest "$state")
  printf '%s\nattestation\n%s\n' "$(printf '%s\n' "$att" | sed -n '1p')" "$(printf '%s\n' "$att" | sed -n '2p')"
}

# Version 2 (R-U5-B1/B2): this helper never opens, writes, changes or copies a path the boundary user can write. The
# exchange is this user's (0750, the boundary user's group): each run's directory there is this user's too, filled
# and closed (0750) before the boundary user can see it; only its .capsule-out (this user's, 2770) takes the
# runtime's writes, and what is there comes back only as a stream the runtime reads itself (export). The run's
# exchange directory; prints it. Version 1: the run directory itself.
capsule_exchange() { # RUN-DIR RUN
  local dir=$1 run=$2 xd
  if [ "$cap_v2" != 1 ]; then printf '%s' "$dir"; return 0; fi
  # Update 6A: each project's runs in its own place (EXCHANGE/PROJECT/RUN); the runtime refuses one filed elsewhere.
  capsule_project_exchange || return 1
  xd=$cap_exchange/$cap_project/$run
  rm -rf "$xd" && mkdir -m 0700 "$xd" || return 1
  cp -R "$dir/tree" "$xd/tree" && cp -R "$dir/input" "$xd/input" && mkdir "$xd/output" "$xd/.capsule-out" || return 1
  if [ -f "$dir/argv" ]; then cp "$dir/argv" "$xd/argv" || return 1; fi
  chgrp -R "$cap_gid" "$xd" && chmod -R g+rX,g-w,o-rwx "$xd" && chmod 2770 "$xd/.capsule-out" && chmod 0750 "$xd" || return 1
  printf '%s' "$xd"
}

# Version 2: this project's place in the exchange: this user's, a real directory, the boundary user's group, 0750.
capsule_project_exchange() {
  local p=$cap_exchange/$cap_project
  if [ ! -e "$p" ] && [ ! -L "$p" ]; then
    mkdir -m 0700 "$p" && chgrp "$cap_gid" "$p" && chmod 0750 "$p" || return 1
  fi
  [ -d "$p" ] && [ ! -L "$p" ] && [ -O "$p" ] && [ "$(bl_gid "$p")" = "$cap_gid" ] && [ "$(bl_mode "$p")" = 750 ]
}

# A stream the runtime exports from a run's exchange (version 2), into this helper's private FILE.
capsule_export() { # EXCHANGE NAME FILE
  caprt export "$1" "$2" > "$3" 2>> "$(dirname "$3")/.capsule.log"
}

# Version 2: this helper's own copy of what the runtime pulled (NAME .pulled-output or .pulled-tree), in the run
# directory: the archive comes as a stream into a private file, is checked again here (regular files and
# directories only, no "..", sizes capped), and only then extracted. Version 1: nothing to do (the runtime, this
# user's, already extracted the archive it checked).
capsule_collect() { # EXCHANGE RUN-DIR NAME
  [ "$cap_v2" = 1 ] || return 0
  local t=$2/.collect.tar what=output
  [ "$3" = .pulled-tree ] && what=tree
  rm -rf "${2:?}/$3" "$t"
  capsule_export "$1" "$what" "$t" || { rm -f "$t"; return 1; }
  [ "$(wc -c < "$t" | tr -d ' ')" -le 4294967296 ] && bl_tar_safe "$t" || {
    rm -f "$t"
    log "capsule: refused a result whose archive is not regular files and directories ($3)"
    return 1
  }
  mkdir -m 700 "$2/$3" && tar -xof "$t" -C "$2/$3" 2> /dev/null || { rm -rf "${2:?}/$3" "$t"; return 1; }
  rm -f "$t"
  # R-U5-B10: checked again as extracted (regular files and directories only), and no set-id bit kept.
  if [ -n "$(find "$2/$3" ! -type f ! -type d 2> /dev/null | head -n 1)" ]; then
    rm -rf "${2:?}/$3"
    log "capsule: refused a result that extracted to something other than regular files and directories ($3)"
    return 1
  fi
  chmod -R u+rwX,go-w,ug-s "$2/$3" 2> /dev/null
}

# Version 2: the run's output stream NAME (stdout, stderr), as the runtime exports it, at most LIMIT bytes.
capsule_stream() { # EXCHANGE NAME LIMIT
  local t
  t=$(mktemp "$runner/.capsule-stream.XXXXXX") || return 1
  if caprt export "$1" "$2" > "$t" 2> /dev/null; then head -c "$3" "$t"; rm -f "$t"; return 0; fi
  rm -f "$t"
  return 1
}

# A run's cancellation, where the runtime watches for it. Version 2: a directory made in the run's .capsule-out
# (mkdir never follows a link the boundary user could have put there; that directory's parent is this user's).
capsule_cancel() { # RUN
  [ -d "$runner_work/$1/.capsule-out" ] && : > "$runner_work/$1/.capsule-out/.cancel"
  if [ "$cap_v2" = 1 ] && [ -n "$cap_exchange" ]; then mkdir "$cap_exchange/$cap_project/$1/.capsule-out/.cancel" 2> /dev/null; fi
  return 0
}

# Version 2: reads and checks the configuration; sets the capsule's identities and the boundary's. Refuses (capsule
# mode unavailable) on anything that does not hold.
capsule_boundary_config() { # CONFIG
  local msg hb=$capsule_dir/host-boundary
  declare -F bl_config > /dev/null || { capsule_off "boundary-user execution is configured but scripts/capsule/boundary-lib.sh is missing"; return 1; }
  msg=$(bl_config "$1") || { capsule_off "$msg"; return 1; }
  bl_config "$1" > /dev/null
  cap_state=$bl_state cap_name=$bl_capsule cap_project=$bl_project cap_verify=$bl_verify cap_lockstep_project=$bl_lproject
  cap_user=$bl_user cap_rt=$bl_runtime cap_release=$bl_release cap_rules=$bl_rules cap_exchange=$bl_exchange
  cap_uid=$(bl_user_ok "$cap_user") || { capsule_off "$cap_uid"; return 1; }
  cap_gid=$(id -g "$cap_user" 2> /dev/null)
  # This user shares the boundary user's group (D6-SEC): it reads the runtime's records and channel through it, and
  # the boundary user reads the exchange through it. Neither can write the other's.
  id -G | tr ' ' '\n' | grep -qx "$cap_gid" || { capsule_off "this helper's user is not in the boundary user's group (gid $cap_gid); the owner adds it (D6-SEC) and starts a new session"; return 1; }
  [ -f "$hb" ] && [ ! -L "$hb" ] || { capsule_off "boundary-user execution needs the host-boundary record $hb (D6-SEC)"; return 1; }
  cap_config_digest=$(bl_sha256 "$1")
  msg=$(capsule_boundary_check)
  [ -z "$msg" ] || { capsule_off "$msg"; return 1; }
  cap_v2=1
  return 0
}

# Phase 6 Update 11: version 3 ("lockstep-capsule 3"), the restricted-network QEMU backend (scripts/capsule/
# qemu-backend.sh). The runtime runs as this helper's user, which the owner accepts explicitly (O6) by naming its uid:
#
#   lockstep-capsule 3
#   runtime-state ABSOLUTE-DIR          its capsules/backend-qemu marker selects the QEMU backend (required)
#   capsule NAME
#   project NAME
#   verify-capsule NAME                 required: independent verification and the read-only roles
#   [lockstep-project ID]
#   runtime-uid-accepted UID            the owner's acceptance that the runtime runs as this uid (must be this helper's)
#
# The boundary is the guest's topology (restrict=on user networking, one control forward, one proxy forward), not a
# host packet filter. Its admission, at the helper's start, before every run and for attest-boundary: the
# configuration unchanged, the backend marker present, both capsules QEMU capsules whose running process and proxy
# match their records (inspect: audit=ok, network=restricted-proxy; a stopped verification capsule: its recorded
# vector only, audited again when restore starts it), the trusted snapshot present. scripts/service makes the
# boundary REQUIRED for any configuration other than version 1, bound to this file's digest.
cap_v3=0
cap_v3_uid=""

capsule_v3_check() { # prints why the version 3 boundary does not hold now, or nothing
  local out
  [ "$(cfg_sha256 "$capsule_dir/config")" = "$cap_config_digest" ] || { echo "the capsule configuration changed since the helper started; restart the helper"; return 0; }
  [ "$(id -u)" = "$cap_v3_uid" ] || { echo "the runtime would run as uid $(id -u), not the accepted uid $cap_v3_uid"; return 0; }
  [ -f "$cap_state/capsules/backend-qemu" ] && [ ! -L "$cap_state/capsules/backend-qemu" ] || { echo "the runtime state does not select the QEMU backend"; return 0; }
  out=$(caprt inspect "$cap_name" "$cap_project" 2>&1)
  [[ $out =~ ^capsule-runtime\ 1\ inspect\ ok\ .*backend=qemu\ status=Running\ .*audit=ok\ .*network=restricted-proxy ]] ||
    { echo "the capsule $cap_name is not a running restricted QEMU capsule ($(printf '%s' "$out" | clean_detail))"; return 0; }
  out=$(caprt inspect "$cap_verify" "$cap_project" 2>&1)
  [[ $out =~ ^capsule-runtime\ 1\ inspect\ ok\ .*backend=qemu\ status=Running\ .*audit=ok\ .*network=restricted-proxy ]] ||
    [[ $out =~ ^capsule-runtime\ 1\ inspect\ ok\ .*backend=qemu\ status=Stopped\ .*audit=not-running ]] ||
    { echo "the verification capsule $cap_verify is not a restricted QEMU capsule ($(printf '%s' "$out" | clean_detail))"; return 0; }
  [ -f "$cap_state/capsules/snapshots/$cap_verify/verify.disk" ] || { echo "the verification capsule has no 'verify' snapshot"; return 0; }
}

capsule_v3_decision() { # the three lines of capsule_admission_decision
  local why
  why=$(capsule_v3_check)
  if [ -n "$why" ]; then printf 'fail capsule-boundary-refused\npath\n%s\n' "$(printf '%s' "$why" | tr '\n' ' ' | sed 's/^ *//')"; return 0; fi
  printf 'pass\nattestation\nqemu restricted-proxy capsules %s %s, runtime uid %s (owner-accepted)\n' "$cap_name" "$cap_verify" "$cap_v3_uid"
}

cfg_sha256() { shasum -a 256 "$1" 2> /dev/null | cut -d ' ' -f 1; }

capsule_v3_config() { # CONFIG
  local f=$1 line n=0 key val
  while IFS= read -r line; do
    n=$((n + 1))
    key=${line%% *} val=${line#* }
    case $n:$key in
      1:lockstep-capsule) [ "$val" = 3 ] || { capsule_off "$f is malformed (line 1)"; return 1; } ;;
      2:runtime-state) cap_state=$val ;;
      3:capsule) cap_name=$val ;;
      4:project) cap_project=$val ;;
      [5-8]:verify-capsule) cap_verify=$val ;;
      [5-8]:lockstep-project) cap_lockstep_project=$val ;;
      [5-8]:runtime-uid-accepted) cap_v3_uid=$val ;;
      # (Caesura launch amendment) the one added project folder the owner lets the service write (scripts/service
      # mounts it read-write); part of this configuration's digest, so the Supervisor's boundary is bound to it too.
      [5-8]:project-folder) [[ $val =~ ^/[A-Za-z0-9._/-]+$ ]] || { capsule_off "project-folder must be a plain absolute path"; return 1; } ;;
      *) capsule_off "$f is malformed (line $n)"; return 1 ;;
    esac
  done < "$f"
  [ -n "$cap_verify" ] || { capsule_off "version 3 needs a verify-capsule"; return 1; }
  [[ $cap_v3_uid =~ ^[0-9]{1,10}$ ]] || { capsule_off "version 3 needs runtime-uid-accepted (the owner's acceptance of the runtime's uid)"; return 1; }
  [ "$cap_v3_uid" = "$(id -u)" ] || { capsule_off "runtime-uid-accepted $cap_v3_uid is not this helper's uid $(id -u)"; return 1; }
  cap_config_digest=$(cfg_sha256 "$f")
  [ -n "$cap_config_digest" ] || { capsule_off "the configuration's digest cannot be made"; return 1; }
  # The QEMU backend's own runtime (scripts/capsule-runtime stays the installed package's, Lima).
  cap_rt=$root/scripts/capsule-runtime-qemu
  [ -x "$cap_rt" ] || { capsule_off "version 3 needs scripts/capsule-runtime-qemu"; return 1; }
  v3_lines=$n
  return 0
}

# The calling (sub)shell's process id. macOS's bash 3.2 has no BASHPID, and under set -u reading it
# ends the run's subshell before it can answer; the parent of a child shell is the caller.
self_pid() { sh -c 'echo "$PPID"'; }

init_capsule() {
  local f=$capsule_dir/config line n=0 out tmp
  rm -f "$runner/capsule" "$runner/capsule-boundary"
  [ -e "$capsule_dir" ] || [ -L "$capsule_dir" ] || return 0
  private_dir "$capsule_dir" || { capsule_off "$capsule_dir must be a directory owned by this user with mode 0700"; return 0; }
  [ -f "$f" ] && [ ! -L "$f" ] && [ -O "$f" ] || { capsule_off "$f is missing"; return 0; }
  case $(mode_of "$f") in *00) ;; *) capsule_off "$f must have mode 0600"; return 0 ;; esac
  if grep -q '[^ -~]' "$f" || [ "$(wc -c < "$f" | tr -d ' ')" -gt 2048 ]; then capsule_off "$f is malformed"; return 0; fi
  # Update 5 (E-U4-1): version 2 is boundary-user execution, explicitly; anything else is read as version 1.
  if [ "$(sed -n '1p' "$f")" = "lockstep-capsule 2" ]; then
    capsule_boundary_config "$f" || return 0
    n=11
  elif [ "$(sed -n '1p' "$f")" = "lockstep-capsule 3" ]; then
    capsule_v3_config "$f" || return 0
    n=$v3_lines
  else
    [ "$(wc -c < "$f" | tr -d ' ')" -le 1024 ] || { capsule_off "$f is malformed"; return 0; }
    while IFS= read -r line; do
      n=$((n + 1))
      case $n:$line in
        "1:lockstep-capsule 1") ;;
        2:runtime-state\ /*) cap_state=${line#runtime-state } ;;
        3:capsule\ *) cap_name=${line#capsule } ;;
        4:project\ *) cap_project=${line#project } ;;
        [56]:verify-capsule\ *) cap_verify=${line#verify-capsule } ;;
        [56]:lockstep-project\ *) cap_lockstep_project=${line#lockstep-project } ;;
        *) capsule_off "$f is malformed (line $n)"; return 0 ;;
      esac
    done < "$f"
  fi
  [ $n -ge 4 ] || { capsule_off "$f is incomplete"; return 0; }
  [[ $cap_state =~ ^/[A-Za-z0-9._/-]+$ ]] || { capsule_off "runtime-state must be a plain absolute path"; return 0; }
  [[ $cap_name =~ ^[a-z][a-z0-9-]{2,30}[a-z0-9]$ ]] || { capsule_off "invalid capsule name"; return 0; }
  [[ $cap_project =~ ^[a-z0-9][a-z0-9-]{1,62}$ ]] || { capsule_off "invalid project name"; return 0; }
  # The Lockstep project (its id) whose page shows this capsule and may stop its run; optional.
  if [ -n "$cap_lockstep_project" ]; then
    [[ $cap_lockstep_project =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || { capsule_off "invalid lockstep-project"; return 0; }
  fi
  if [ -n "$cap_verify" ]; then
    [[ $cap_verify =~ ^[a-z][a-z0-9-]{2,30}[a-z0-9]$ ]] && [ "$cap_verify" != "$cap_name" ] || { capsule_off "invalid verify-capsule"; return 0; }
  fi
  # The capsule must exist, belong to the project and pass the runtime's configuration audit.
  caprt start "$cap_name" "$cap_project" > /dev/null 2>&1
  out=$(caprt inspect "$cap_name" "$cap_project" 2>&1)
  # Version 2: a refused privilege transition is said as such (and never retried as this helper's user).
  if [ "$cap_v2" = 1 ] && [[ $out =~ ^sudo: ]]; then
    cap_v2=0
    capsule_off "the noninteractive transition to $cap_user was refused ($(printf '%s' "$out" | clean_detail))"
    return 0
  fi
  [[ $out =~ ^capsule-runtime\ 1\ inspect\ ok\ .*status=Running.*audit=ok ]] || { capsule_off "the capsule is not ready ($(printf '%s' "$out" | clean_detail))"; return 0; }
  # Made from today's template, or not used (P5.5 review 3, M1): reconfigure it, or reprovision it.
  [[ $out =~ template=current ]] || { capsule_off "the capsule was made from an older template; run capsule-runtime reconfigure (or reprovision for a new base image)"; return 0; }
  cap_limit=$(sed -n 's/^exec-limit //p' "$cap_state/capsules/records/$cap_name")
  [[ $cap_limit =~ ^[0-9]{1,6}$ ]] || { capsule_off "the capsule has no limit"; return 0; }
  if [ -n "$cap_verify" ]; then
    # Version 3: a stopped QEMU capsule cannot be audited as a process; the decision below accepts it stopped.
    [ "$cap_v3_uid" != "" ] && caprt start "$cap_verify" "$cap_project" > /dev/null 2>&1
    out=$(caprt inspect "$cap_verify" "$cap_project" 2>&1)
    [[ $out =~ ^capsule-runtime\ 1\ inspect\ ok\ .*audit=ok.*template=current ]] || { capsule_off "the verification capsule is not ready or not current ($(printf '%s' "$out" | clean_detail))"; return 0; }
    [ -f "$cap_state/capsules/snapshots/$cap_verify/verify.disk" ] || { capsule_off "the verification capsule has no 'verify' snapshot"; return 0; }
  fi
  # Version 2: the started capsule's host agent runs as the boundary user (and no host agent of either capsule as
  # anyone else): the host firewall's uid rule matches its traffic.
  if [ "$cap_v2" = 1 ]; then
    bl_running_hostagent "$cap_state" "$cap_name" || { cap_v2=0; capsule_off "no host agent runs for the started capsule $cap_name"; return 0; }
    out=$(capsule_boundary_check)
    [ -z "$out" ] || { cap_v2=0; capsule_off "$out"; return 0; }
  fi
  # Version 3: the restricted QEMU boundary holds now, or capsule mode is unavailable (never a run without it).
  if [ -n "$cap_v3_uid" ]; then
    out=$(capsule_v3_check)
    [ -z "$out" ] || { capsule_off "$out"; return 0; }
    cap_v3=1
  fi
  # A capsule run left behind by a helper that crashed (kill -9; P5.5 review 3, M4): its guest program is
  # cancelled (the runtime ends it and stops the VM) and its process killed, before anything else, so it
  # can neither bring a tree back nor answer; the journal recovery then answers it interrupted.
  local pidfile opid
  for pidfile in "$runner_work"/*/.capsule-pid; do
    [ -f "$pidfile" ] || continue
    opid=$(cat "$pidfile" 2>/dev/null)
    capsule_cancel "$(basename "$(dirname "$pidfile")")"
    # Only a process that still is a helper's (a reused process id is left alone).
    if [[ $opid =~ ^[0-9]+$ ]] && kill -0 "$opid" 2>/dev/null && ps -p "$opid" -o command= 2>/dev/null | grep -q control-helper; then
      kill -9 "$opid" 2>/dev/null
      log "capsule: ended the orphaned run $(basename "$(dirname "$pidfile")") (process $opid)"
    fi
    rm -f "$pidfile"
  done
  # An invocation still open from before this helper started cannot be live (the helper ran it): close
  # it, so it holds no writer slot (P5.5 review finding 11).
  local b
  for b in "$cap_state"/capsules/invocations/*/binding; do
    [ -f "$b" ] || continue
    grep -qx "project $cap_project" "$b" || continue
    [ -e "$(dirname "$b")/closed" ] && continue
    caprt close "$(basename "$(dirname "$b")")" > /dev/null 2>&1
    log "capsule: closed the stale invocation $(basename "$(dirname "$b")")"
  done
  # Version 2: an exchange a crashed run left is removed (its run was answered interrupted above).
  if [ "$cap_v2" = 1 ]; then
    local x try
    for x in "$cap_exchange/$cap_project"/*; do
      [ -d "$x" ] && [ ! -L "$x" ] || continue
      # Its runtime call was just cancelled and may still be ending (it writes there until it does).
      for try in 1 2 3 4 5; do
        rm -rf "$x" 2> /dev/null && break
        sleep 1
      done
      [ ! -e "$x" ] || log "capsule: could not remove the stale exchange $(basename "$x")"
    done
  fi
  tmp=$(mktemp "$runner/.capsule.XXXXXX") || { capsule_off "runner/capsule cannot be written"; return 0; }
  printf 'lockstep-capsule 1 %s\n' "$cap_name" > "$tmp"
  chmod 600 "$tmp"
  place "$tmp" "$runner/capsule" || { rm -f "$tmp"; capsule_off "runner/capsule cannot be written"; return 0; }
  if [ "$cap_v2" = 1 ]; then
    # What the unattended attestation checks this helper runs as (host-boundary-effective, Update 5).
    tmp=$(mktemp "$runner/.capsule-boundary.XXXXXX") || { capsule_off "runner/capsule-boundary cannot be written"; return 0; }
    printf 'lockstep-capsule-boundary 1\nconfig-sha256 %s\nuser %s\nuid %s\nruntime %s\nruntime-release %s\n' \
      "$cap_config_digest" "$cap_user" "$cap_uid" "$cap_rt" "$cap_release" > "$tmp"
    chmod 600 "$tmp"
    place "$tmp" "$runner/capsule-boundary" || { rm -f "$tmp"; capsule_off "runner/capsule-boundary cannot be written"; return 0; }
  fi
  capsule_mode=1
  capsule_status_write - - = =
  log "capsule mode on: capsule $cap_name, project $cap_project, verification ${cap_verify:-none}, command limit ${cap_limit}s, runtime as $([ "$cap_v2" = 1 ] && echo "$cap_user (uid $cap_uid), release sha256:$cap_release" || { [ "$cap_v3" = 1 ] && echo "this helper's user (uid $cap_v3_uid, owner-accepted), QEMU restricted-proxy boundary"; } || echo "this helper's user (attended)")"
}

# The status the service shows the operator (DIR/runner/capsule-status; Lockstep.Application.CapsuleStatus).
# Arguments: ACTIVE-RUN ACTIVE-OP LAST-RUN LAST-FAILURE; "-" for none, "=" to keep what the file says.
capsule_status_write() {
  local f=$runner/capsule-status tmp out vm audit template prev_last prev_fail last fail
  out=$(caprt inspect "$cap_name" "$cap_project" 2>/dev/null)
  vm=$(printf '%s' "$out" | sed -n 's/.* status=\([A-Za-z]*\).*/\1/p')
  audit=$(printf '%s' "$out" | sed -n 's/.* audit=\([a-z0-9-]*\).*/\1/p')
  template=$(printf '%s' "$out" | sed -n 's/.* template=\([a-z]*\).*/\1/p')
  prev_last=$(sed -n 's/^last-run //p' "$f" 2>/dev/null)
  prev_fail=$(sed -n 's/^last-failure //p' "$f" 2>/dev/null)
  last=$3
  fail=$4
  [ "$last" = "=" ] && last=${prev_last:--}
  [ "$fail" = "=" ] && fail=${prev_fail:--}
  tmp=$(mktemp "$runner/.capsule-status.XXXXXX") || return 0
  {
    printf 'lockstep-capsule-status 1\n'
    printf 'capsule %s\n' "$cap_name"
    printf 'project %s\n' "${cap_lockstep_project:--}"
    printf 'verify %s\n' "${cap_verify:--}"
    printf 'vm %s\n' "${vm:-unknown}"
    printf 'audit %s\n' "${audit:-unknown}"
    printf 'template %s\n' "${template:-unknown}"
    printf 'active-run %s\n' "$1"
    printf 'active-op %s\n' "$2"
    printf 'last-run %s\n' "$(printf '%s' "$last" | clean_detail)"
    printf 'last-failure %s\n' "$(printf '%s' "$fail" | clean_detail)"
    printf 'updated %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } > "$tmp"
  chmod 600 "$tmp"
  place "$tmp" "$f" || rm -f "$tmp"
}

vm_status_of() { # CAPSULE
  caprt inspect "$1" "$cap_project" 2>/dev/null | sed -n 's/.* status=\([A-Za-z]*\).*/\1/p'
}

# A run's tree returned from the guest replaces the run's tree, except: protected files (the Supervisor's
# own copies are kept, as a read-only mount kept them in Phase 4) and the host tree's .git.
capsule_take_tree() { # RUN-DIR -> prints the number of protected files the guest had changed
  local dir=$1 p changed=0
  [ -d "$dir/.pulled-tree" ] || { echo 0; return 1; }
  if [ -f "$dir/protected" ]; then
    while IFS= read -r p; do
      [[ $p =~ $re_protected ]] || continue
      if ! cmp -s "$dir/tree/$p" "$dir/.pulled-tree/$p" 2>/dev/null; then changed=$((changed + 1)); fi
      # A guest that put a file where a parent directory belongs makes the restore fail: the run fails,
      # the Supervisor's tree is left as it was.
      if ! { rm -rf "${dir:?}/.pulled-tree/$p" && mkdir -p "$(dirname "$dir/.pulled-tree/$p")" && cp -p "$dir/tree/$p" "$dir/.pulled-tree/$p"; } 2>/dev/null; then
        rm -rf "$dir/.pulled-tree"
        echo "$changed"
        return 1
      fi
    done < "$dir/protected"
  fi
  if [ -d "$dir/tree/.git" ] && [ ! -L "$dir/tree/.git" ]; then
    rm -rf "$dir/.pulled-tree/.git"
    mv "$dir/tree/.git" "$dir/.pulled-tree/.git"
  fi
  rm -rf "$dir/.tree-before"
  mv "$dir/tree" "$dir/.tree-before" && mv "$dir/.pulled-tree" "$dir/tree" && rm -rf "$dir/.tree-before"
  echo "$changed"
}

capsule_take_output() { # RUN-DIR
  local dir=$1 f
  [ -d "$dir/.pulled-output" ] || return 1
  for f in "$dir/.pulled-output"/* "$dir/.pulled-output"/.[!.]*; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    [ "$(wc -c < "$f" | tr -d ' ')" -le 8388608 ] || continue
    cp "$f" "$dir/output/${f##*/}"
  done
  rm -rf "$dir/.pulled-output"
}

# One deterministic or scripted run in a capsule (run-readonly, run-write, run-verify).
execute_capsule_run() { # ID OP RUN
  local id=$1 op=$2 run=$3 dir=$runner_work/$3 wall outlim errlim lim target=$cap_name
  local ipad=$ripad opad=$ropad results=$runner_results journal_file=$helper/runner-journal
  local started finished rc=125 outcome reply changed=0 out_bytes err_bytes p timed
  read -r wall outlim errlim <<< "$(runner_limits "$op")"
  # A capsule run's wall clock is the capsule's command limit (a real build is not a 600 s check).
  wall=$cap_limit
  started=$(date +%s)
  journal "start $id $op"
  # This run's process, so a helper that starts after a crash can end it (P5.5 review 3, M4).
  self_pid > "$dir/.capsule-pid"
  if [ "$op" = run-verify ] && [ -z "$cap_verify" ]; then
    finished=$(date +%s)
    write_result "$id" "$op" refused verification-environment-missing "$started" "$finished" "" "capsule $cap_name" || true
    journal "end $id refused"
    rm -f "$dir/.capsule-pid"
    return
  fi
  # Version 2 (E-U4-1): the boundary path must hold at this execution boundary too, or nothing runs.
  local refusal=""
  { [ "$cap_v2" = 1 ] || [ "$cap_v3" = 1 ]; } && refusal=$(capsule_run_admission)
  if [ -n "$refusal" ]; then
    finished=$(date +%s)
    log "$op $id: refused, the boundary-user path does not hold: $refusal"
    write_result "$id" "$op" refused capsule-boundary-refused "$started" "$finished" "$(printf '%s' "$refusal" | clean_detail)" "capsule $cap_name" || true
    journal "end $id refused"
    rm -f "$dir/.capsule-pid"
    return
  fi
  # Cancellable from here on, the restore included (M3): the cancel file and the status come first.
  rm -rf "$dir/.capsule-out"
  mkdir -m 700 "$dir/.capsule-out"
  capsule_status_write "$run" "$op" = =
  outcome=launch-failed
  local mode=keep-ignored go=yes xd
  # Where the runtime finds the run (version 2: its own exchange copy; version 1: the run directory).
  xd=$(capsule_exchange "$dir" "$run") || { xd=$dir; go=no; log "$op $id: the run could not be put in the exchange"; }
  if [ "$op" = run-verify ]; then
    target=$cap_verify
    # The trusted verification environment, fresh: nothing an earlier run left there survives.
    # (restore keeps a stopped VM stopped; the run needs it started.)
    if ! { caprt restore "$cap_verify" "$cap_project" verify &&
      caprt start "$cap_verify" "$cap_project"; } > "$dir/.capsule.log" 2>&1; then
      go=no
    fi
    lim=$(sed -n 's/^exec-limit //p' "$cap_state/capsules/records/$cap_verify")
    [[ $lim =~ ^[0-9]{1,6}$ ]] && wall=$lim
    # Verification gets exactly the Supervisor's tree; the Engineer's runs keep its ignored build output.
    mode=exact
  elif [ "$(vm_status_of "$target")" != Running ]; then
    # A capsule a cancelled or crashed run left stopped is started (the runtime audits before it starts).
    caprt start "$target" "$cap_project" >> "$dir/.capsule.log" 2>&1 || go=no
  fi
  # Version 2: a capsule just started has its host agent under the boundary user, or the run does not go on.
  if [ "$cap_v2" = 1 ] && [ "$go" = yes ]; then
    refusal=$(bl_hostagents "$cap_uid" "$cap_state" "$target")
    bl_running_hostagent "$cap_state" "$target" || refusal="no host agent runs for the capsule $target"
    [ -z "$refusal" ] || { go=no; log "$op $id: $refusal"; }
  fi
  [ -e "$dir/.cancelled" ] || [ -e "$dir/.capsule-out/.cancel" ] || [ -e "$xd/.capsule-out/.cancel" ] && { outcome=cancelled; go=no; }
  if [ "$go" = yes ] && caprt push "$target" "$cap_project" "$xd" "$mode" >> "$dir/.capsule.log" 2>&1 &&
    { [ ! -e "$dir/.cancelled" ] || { outcome=cancelled; false; }; }; then
    reply=$(caprt exec-argv "$target" "$cap_project" "$xd/argv" "$wall" "$xd/.capsule-out" 2>>"$dir/.capsule.log")
    if [[ $reply =~ exec-argv\ exited\ .*exit=([0-9]+)\ timed-out=(yes|no) ]]; then
      rc=${BASH_REMATCH[1]}
      timed=${BASH_REMATCH[2]}
      outcome=exited
      [ "$timed" = yes ] && outcome=timed-out
      if [ -e "$dir/.cancelled" ] || [[ $reply =~ cancelled=yes ]]; then outcome=cancelled; fi
      # Only a run that ended by itself is collected: a cancelled or timed-out run's tree never comes back.
      if [ "$outcome" = exited ]; then
        caprt pull "$target" "$cap_project" "$xd" output >> "$dir/.capsule.log" 2>&1 && capsule_collect "$xd" "$dir" .pulled-output && capsule_take_output "$dir"
        if [ "$op" = run-write ]; then
          if caprt pull "$target" "$cap_project" "$xd" tree >> "$dir/.capsule.log" 2>&1 &&
            capsule_collect "$xd" "$dir" .pulled-tree && changed=$(capsule_take_tree "$dir"); then
            :
          else
            outcome=launch-failed
          fi
        fi
      fi
    fi
    # Anything else (the VM went away under the program) stays launch-failed: what it did is unknown.
  fi
  # A VM the runtime stopped (deadline, cancel) is started again for the next run. Version 2 (Update 8C, review P14):
  # only while the boundary admits (a stopped guest is never restarted under a lost policy; the next run starts it
  # after its own admission).
  if [ "$(vm_status_of "$target")" != Running ]; then
    if { [ "$cap_v2" != 1 ] && [ "$cap_v3" != 1 ]; } || [ -z "$(capsule_run_admission)" ]; then
      caprt start "$target" "$cap_project" >> "$dir/.capsule.log" 2>&1
    else log "$op $id: the stopped capsule $target is left stopped: the boundary does not admit now"; fi
  fi
  # Version 2: the boundary user can no longer add, rename or replace anything there before it is read.
  if [ "$xd" != "$dir" ]; then
    # Version 2: the program's streams as the runtime exports them (never read here from its files).
    capsule_stream "$xd" stdout $((outlim + 1)) > "$dir/stdout" 2>/dev/null || : > "$dir/stdout"
    capsule_stream "$xd" stderr $((errlim + 1)) > "$dir/stderr" 2>/dev/null || : > "$dir/stderr"
  else
    head -c $((outlim + 1)) "$dir/.capsule-out/stdout" > "$dir/stdout" 2>/dev/null || : > "$dir/stdout"
    head -c $((errlim + 1)) "$dir/.capsule-out/stderr" > "$dir/stderr" 2>/dev/null || : > "$dir/stderr"
  fi
  rm -rf "$dir/.capsule-out" "$dir/.cancelled" "$dir/.capsule-pid"
  if [ "$xd" != "$dir" ]; then rm -rf "$xd" 2> /dev/null || log "$op $id: the exchange could not be removed"; fi
  out_bytes=$(wc -c < "$dir/stdout" | tr -d ' ')
  err_bytes=$(wc -c < "$dir/stderr" | tr -d ' ')
  if [ "$outcome" = exited ] && { [ "$out_bytes" -gt "$outlim" ] || [ "$err_bytes" -gt "$errlim" ]; }; then outcome=output-limit; fi
  for p in stdout stderr; do
    lim=$outlim
    [ $p = stderr ] && lim=$errlim
    if [ "$(wc -c < "$dir/$p" | tr -d ' ')" -gt "$lim" ]; then
      head -c "$lim" "$dir/$p" > "$dir/.$p.cut" && place "$dir/.$p.cut" "$dir/$p"
    fi
  done
  # The operator's status first: once the result exists the run is over, and the next request may come.
  capsule_status_write - - "$op $outcome exit $rc" "$([ "$outcome" = exited ] && echo = || echo "$op: $outcome")"
  finished=$(date +%s)
  write_result "$id" "$op" "$outcome" - "$started" "$finished" "" \
    "exit $rc" "run $run" "image capsule:$target" \
    "stdout-bytes $out_bytes" "stderr-bytes $err_bytes" \
    "stdout-sha256 $(sha256 < "$dir/stdout")" "stderr-sha256 $(sha256 < "$dir/stderr")" \
    "limits $wall $outlim $errlim" "capsule $target" "protected-changed $changed" || true
  journal "end $id $outcome"
  log "$op $id: $outcome (exit $rc, capsule $target)"
}

# The argument vector of a live run in capsule mode: the built-in tools must be off (--tools "") and no
# MCP configuration of its own; the helper adds the bridge. Prints the refusal code, or nothing.
capsule_live_refusal() { # ARGV...
  local tools=0 tools_off=no prev="" a
  for a in "$@"; do
    case $a in
      --mcp-config | --mcp-config=* | --tools=* | --setting-sources* | --settings | --settings=* | --add-dir* | \
        --plugin-dir* | --plugin-url* | --agents | --agents=* | --agent | --agent=* | --allowedTools* | --allowed-tools* | \
        --bare | --ide | --chrome)
        echo argv-not-allowed-in-capsule-mode; return ;;
      --tools) tools=$((tools + 1)) ;;
    esac
    if [ "$prev" = --tools ]; then
      [ -z "$a" ] && tools_off=yes || { echo built-in-tools-not-disabled; return; }
    fi
    prev=$a
  done
  # Exactly one --tools, and its value empty.
  [ "$tools" = 1 ] && [ "$tools_off" = yes ] || echo built-in-tools-not-disabled
}

# One native live role run whose tools execute in the Engineer's capsule.
execute_capsule_live_run() { # ID OP RUN
  local id=$1 op=$2 run=$3 dir=$runner_work/$3 name=$runner_name_prefix$3 wall outlim errlim
  local results=$runner_results journal_file=$helper/runner-journal
  local net=$live_net_prefix$3 filter=$egress_prefix$3 role=reviewer bind_role summary=$provider_dir/ledger/runs/$3
  local started finished rc=125 outcome marker=$runner_work/$3/.timed-out failed=$runner_work/$3/.egress-failed
  local watchdog p out_bytes err_bytes n status tokens inv tx chan serve_pid="" refusal changed=0 mcp refused_hosts
  local -a argv=() args=() filter_args=()
  [ "$op" = run-live-write ] && role=implementer
  read -r wall outlim errlim <<< "$(runner_limits "$op")"
  while IFS= read -r -d '' p; do argv+=("$p"); done < "$dir/argv"
  refusal=$(capsule_live_refusal "${argv[@]}")
  [ -z "$refusal" ] || { refuse "$id" "$op" "$refusal"; return; }
  [ "$live_native" = 1 ] || { refuse "$id" "$op" capsule-mode-needs-native-auth; return; }
  case "$(id -u) $(id -g)" in
    "0 "* | "$provider_cli_uid "* | *" $provider_cli_uid") refuse "$id" "$op" isolation-unavailable; return ;;
  esac
  status=$(docker run --rm --user "$provider_cli_uid:$provider_cli_uid" --read-only --tmpfs /tmp --network none \
    --cap-drop ALL --security-opt no-new-privileges --log-driver none \
    --env HOME=/tmp --env CLAUDE_CONFIG_DIR=/auth --mount "type=volume,source=$auth_volume,target=/auth" \
    "$provider_image" claude auth status --json 2>/dev/null < /dev/null || true)
  case $status in *'"loggedIn": true'*) ;; *) refuse "$id" "$op" not-authenticated; return ;; esac
  started=$(date +%s)
  journal "start $id $op"
  self_pid > "$dir/.capsule-pid"
  # Version 2 (E-U4-1): the boundary path must hold at this execution boundary too, or nothing runs.
  local xd=$dir
  if [ "$cap_v2" = 1 ] || [ "$cap_v3" = 1 ]; then
    refusal=$(capsule_run_admission)
    [ -n "$refusal" ] || xd=$(capsule_exchange "$dir" "$run") || refusal="the run could not be put in the exchange"
    if [ -n "$refusal" ]; then
      finished=$(date +%s)
      log "$op $id: refused, the boundary-user path does not hold: $refusal"
      write_result "$id" "$op" refused capsule-boundary-refused "$started" "$finished" "$(printf '%s' "$refusal" | clean_detail)" "capsule $cap_name" || true
      journal "end $id refused"
      rm -f "$dir/.capsule-pid"
      return
    fi
  fi
  # Where the role works. The Implementer: its own capsule, its ignored build output kept. A read-only
  # role (Planner, Challenger, Reviewer): the verification capsule, restored from its trusted snapshot,
  # with exactly the Supervisor's tree, so nothing an Implementer left running can show it other code
  # or change what it reads (P5.5 review finding 1). No verification capsule: refused.
  local target=$cap_name mode=keep-ignored tlimit=$cap_limit
  if [ "$role" != implementer ]; then
    if [ -z "$cap_verify" ]; then
      finished=$(date +%s)
      write_result "$id" "$op" refused verification-environment-missing "$started" "$finished" "a read-only role needs the verification capsule" "capsule $cap_name" || true
      journal "end $id refused"
      return
    fi
    target=$cap_verify
    mode=exact
    tlimit=$(sed -n 's/^exec-limit //p' "$cap_state/capsules/records/$cap_verify")
    if ! { caprt restore "$cap_verify" "$cap_project" verify &&
      caprt start "$cap_verify" "$cap_project"; } > "$dir/.capsule.log" 2>&1; then
      finished=$(date +%s)
      write_result "$id" "$op" launch-failed - "$started" "$finished" "verification capsule restore failed" "capsule $cap_verify" || true
      journal "end $id launch-failed"
      return
    fi
  fi
  outcome=launch-failed
  # Version 2: the capsule the role uses has its host agent under the boundary user.
  if [ "$cap_v2" = 1 ]; then
    refusal=$(bl_hostagents "$cap_uid" "$cap_state" "$target")
    bl_running_hostagent "$cap_state" "$target" || refusal="no host agent runs for the capsule $target"
    if [ -n "$refusal" ]; then
      finished=$(date +%s)
      write_result "$id" "$op" refused capsule-boundary-refused "$started" "$finished" "$(printf '%s' "$refusal" | clean_detail)" "capsule $target" || true
      journal "end $id refused"
      rm -rf "$xd"
      return
    fi
  fi
  if ! caprt push "$target" "$cap_project" "$xd" "$mode" >> "$dir/.capsule.log" 2>&1; then
    finished=$(date +%s)
    write_result "$id" "$op" launch-failed - "$started" "$finished" "capsule push failed" "capsule $target" || true
    journal "end $id launch-failed"
    return
  fi
  inv=$run
  tx=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
  if ! caprt bind "$inv" "$target" "$cap_project" "$tx" "$role" "$tlimit" >> "$dir/.capsule.log" 2>&1; then
    finished=$(date +%s)
    write_result "$id" "$op" refused capsule-bind-refused "$started" "$finished" "$(tail -n 1 "$dir/.capsule.log" | clean_detail)" "capsule $cap_name" || true
    journal "end $id refused"
    return
  fi
  chan=$cap_state/capsules/invocations/$inv/channel
  capsule_status_write "$run" "$op" = =
  caprt serve "$inv" >> "$dir/.capsule.log" 2>&1 &
  serve_pid=$!
  mcp="{\"mcpServers\":{\"capsule\":{\"type\":\"stdio\",\"command\":\"/usr/bin/python3\",\"args\":[\"/opt/lockstep/capsule-bridge\",\"--channel\",\"/bridge\",\"--role\",\"$([ "$role" = implementer ] && echo write || echo readonly)\",\"--wait-limit\",\"$((cap_limit + 60))\",\"--input-dir\",\"/input\",\"--answer-dir\",\"/output\"]}}}"
  rm -f "$marker" "$failed" "$summary" "$summary.ready"
  mkdir -p "$provider_dir/ledger/runs" 2>/dev/null || true
  filter_args=(--run "$run" --ledger /ledger --allow "$egress_hosts")
  [ -n "$test_upstream" ] && filter_args+=(--map "$(offline_map)")
  rc=125
  if docker network create --internal "$net" >/dev/null 2>&1 &&
    docker run -d --name "$filter" --network "$net" --network-alias lockstep-egress --read-only \
      --tmpfs /tmp:rw,nosuid,nodev,size=16777216 --cap-drop ALL --security-opt no-new-privileges \
      --pids-limit 64 --memory 256m --memory-swap 256m --cpus 1 --user "$(id -u):$(id -g)" --log-driver none \
      --env HOME=/tmp --env PATH=/usr/local/bin:/usr/bin:/bin --env LANG=C.UTF-8 --env TZ=UTC \
      --mount "type=bind,source=$provider_dir/ledger,target=/ledger" \
      "$provider_image" python3 /opt/lockstep/egress-proxy passthrough "${filter_args[@]}" < /dev/null >/dev/null 2>&1; then
    n=0
    while [ ! -f "$summary.ready" ] && [ $n -lt 150 ]; do sleep 0.1; n=$((n + 1)); done
    if [ -f "$summary.ready" ] && docker network connect "$egress_network" "$filter" >/dev/null 2>&1; then
      # As execute_native_run, except: no tree, input or output mount (the role works in the capsule);
      # the channel's requests/ read-write and results/ read-only; the bridge; the CLI's MCP config.
      args=(run --rm --name "$name" --network "$net" --read-only
        --tmpfs /tmp:rw,nosuid,nodev,size=268435456
        --cap-drop ALL --cap-add SETUID --cap-add SETGID --cap-add DAC_OVERRIDE --cap-add KILL
        --security-opt no-new-privileges
        --pids-limit 256 --memory 4g --memory-swap 4g --cpus 2
        --user 0:0
        --env HOME=/tmp --env PATH=/usr/local/bin:/usr/bin:/bin --env LANG=C.UTF-8 --env LC_ALL=C.UTF-8 --env TZ=UTC
        --env HTTPS_PROXY=http://lockstep-egress:8080 --env HTTP_PROXY=http://lockstep-egress:8080
        --env NO_PROXY= --env no_proxy=
        --env CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 --env DISABLE_AUTOUPDATER=1
        --env DISABLE_TELEMETRY=1 --env DISABLE_ERROR_REPORTING=1
        --env "CLAUDE_CODE_MAX_OUTPUT_TOKENS=$live_max_tokens"
        --env "MCP_TOOL_TIMEOUT=$(((cap_limit + 120) * 1000))"
        --env CLAUDE_CONFIG_DIR=/auth
        --mount "type=volume,source=$auth_volume,target=/auth"
        --mount "type=bind,source=$cap_bridge,target=/opt/lockstep/capsule-bridge,readonly"
        --mount "type=bind,source=$chan/requests,target=/bridge/requests"
        --mount "type=bind,source=$chan/results,target=/bridge/results,readonly"
        --mount "type=bind,source=$dir/input,target=/input,readonly"
        --mount "type=bind,source=$dir/output,target=/output"
        --log-driver none --workdir /tmp)
      [ -n "$test_ca" ] && args+=(--env NODE_EXTRA_CA_CERTS=/etc/lockstep/ca.pem
        --mount "type=bind,source=$test_ca,target=/etc/lockstep/ca.pem,readonly")
      args+=("$provider_image" /opt/lockstep/agent-entry "$(id -u)" "$(id -g)" "${argv[0]}" --mcp-config "$mcp" "${argv[@]:1}")
      # A capsule role may build for a long time: its wall clock is the role limit or the command limit.
      [ "$cap_limit" -gt "$wall" ] && wall=$((cap_limit + 300))
      (
        deadline=$(($(date +%s) + wall))
        while [ "$(date +%s)" -lt "$deadline" ]; do
          sleep 1
          if [ "$(docker container inspect --format '{{.State.Running}}' "$filter" 2>/dev/null)" != true ]; then
            : > "$failed"; docker kill "$name" >/dev/null 2>&1; exit 0
          fi
        done
        : > "$marker"; docker kill "$name" >/dev/null 2>&1
      ) &
      watchdog=$!
      # A cancel that came during the setup: the CLI is never started.
      if [ -e "$runner_work/$run/.cancelled" ]; then : > "$dir/stdout"; : > "$dir/stderr"
      else docker "${args[@]}" < /dev/null 2> >(head -c $((errlim + 1)) > "$dir/stderr") | head -c $((outlim + 1)) > "$dir/stdout"
      fi
      rc=${PIPESTATUS[0]}
      kill "$watchdog" 2>/dev/null
      pkill -P "$watchdog" 2>/dev/null
      wait "$watchdog" 2>/dev/null
      [ "$(docker container inspect --format '{{.State.Running}}' "$filter" 2>/dev/null)" = true ] || : > "$failed"
    else
      : > "$failed"
    fi
  else
    : > "$failed"
  fi
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker stop --time 3 "$filter" >/dev/null 2>&1 || true
  docker rm -f "$filter" >/dev/null 2>&1 || true
  docker network rm "$net" >/dev/null 2>&1 || true
  # The invocation ends: its channel is closed and served no more (the server, the boundary user's in version 2,
  # sees the closed mark and stops by itself).
  caprt close "$inv" >/dev/null 2>&1
  [ -n "$serve_pid" ] && { kill "$serve_pid" 2>/dev/null; wait "$serve_pid" 2>/dev/null; }
  # The role's answer is already in the run's own output (the bridge wrote it there, on the host side).
  # The Implementer's tree comes back from its capsule, only after a run that ended by itself.
  local collect=ok
  if [ "$role" = implementer ] && [ ! -e "$runner_work/$run/.cancelled" ] && [ ! -e "$marker" ] && [ ! -e "$failed" ]; then
    if caprt pull "$cap_name" "$cap_project" "$xd" tree >> "$dir/.capsule.log" 2>&1 &&
      capsule_collect "$xd" "$dir" .pulled-tree && changed=$(capsule_take_tree "$dir"); then
      :
    else
      collect=failed
    fi
  fi
  if [ "$xd" != "$dir" ]; then rm -rf "$xd" 2> /dev/null || log "$op $id: the exchange could not be removed"; fi
  sleep 0.2
  finished=$(date +%s)
  touch "$dir/stdout" "$dir/stderr"
  out_bytes=$(wc -c < "$dir/stdout" | tr -d ' ')
  err_bytes=$(wc -c < "$dir/stderr" | tr -d ' ')
  tokens=$(native_tokens "$dir/stdout")
  refused_hosts=$(native_refused_hosts "$summary")
  if [ -e "$runner_work/$run/.cancelled" ]; then outcome=cancelled
  elif [ -e "$marker" ]; then outcome=timed-out
  elif [ -e "$failed" ]; then outcome=provider-stopped
  elif [ "$out_bytes" -gt "$outlim" ] || [ "$err_bytes" -gt "$errlim" ]; then outcome=output-limit
  elif [ "$rc" = 125 ]; then outcome=launch-failed
  elif [ "$collect" = failed ]; then outcome=launch-failed
  else outcome=exited
  fi
  rm -f "$marker" "$runner_work/$run/.cancelled"
  # The operator's status first: once the result exists the run is over, and the next request may come.
  capsule_status_write - - "$op $outcome exit $rc" "$([ "$outcome" = exited ] && echo = || echo "$op: $outcome")"
  if [ "$outcome" = provider-stopped ]; then
    write_result "$id" "$op" provider-stopped - "$started" "$finished" "" \
      "exit $rc" "run $run" "image $provider_image" "provider-stop egress-failed" \
      "egress.micro 0" "egress.tokens $tokens" "egress.refused $refused_hosts" "capsule $target" || true
  elif [ "$collect" = failed ]; then
    write_result "$id" "$op" launch-failed - "$started" "$finished" "the capsule's tree could not be collected safely" \
      "exit $rc" "run $run" "image $provider_image" "egress.micro 0" "egress.tokens $tokens" \
      "egress.refused $refused_hosts" "capsule $target" || true
  else
    write_result "$id" "$op" "$outcome" - "$started" "$finished" "" \
      "exit $rc" "run $run" "image $provider_image" \
      "stdout-bytes $out_bytes" "stderr-bytes $err_bytes" \
      "stdout-sha256 $(sha256 < "$dir/stdout")" "stderr-sha256 $(sha256 < "$dir/stderr")" \
      "limits $wall $outlim $errlim" "egress.micro 0" "egress.tokens $tokens" \
      "egress.refused $refused_hosts" "capsule $target" "invocation $inv" "protected-changed $changed" || true
  fi
  rm -f "$failed" "$dir/.capsule-pid"
  journal "end $id $outcome"
  log "$op $id: $outcome (exit $rc, $tokens tokens, capsule $target)$(native_refusal_note "$refused_hosts")"
}
