# The Dev Capsule's QEMU backend (Phase 6 Update 11; docs/gates/P6-U10/investigation-packet.md section 7, X1).
# Sourced by scripts/capsule-runtime-qemu; nothing here runs on its own. Selected only by the owner-made marker
# STATE/capsules/backend-qemu; a capsule record made by another backend is refused, never run here.
#
# Confinement is the guest's topology, not a host packet filter: one QEMU process per capsule whose only network
# is user-mode networking with restrict=on,ipv6=off (no packet the guest sends is routed anywhere) plus
#   - one inbound control forward: hostfwd 127.0.0.1:SSH-PORT -> guest :22 (Lockstep's own key and ssh config,
#     every forwarding off), and
#   - one outbound path: guestfwd 10.0.2.100:3128 -> a per-connection `nc 127.0.0.1 PROXY-PORT` to this capsule's
#     own egress proxy (scripts/runner/provider/egress-proxy passthrough --policy public): CONNECT to port 443 of
#     a public name only; the host resolves it and refuses loopback, private, link-local, CGNAT, ULA and its own
#     addresses, and connects to the address it checked. No proxy: no egress at all.
# -nodefaults, -monitor none and one -netdev: nothing can add a device after start. The exact argument vector is
# recorded at provision; every start, inspect and admission compares the running process with it (audit).
# The audit is an admission precondition; the guarantee itself is qualified by guest-side probes (D-11R).

qb_image_name=noble-20261017-arm64.img
qb_image_url=https://cloud-images.ubuntu.com/releases/noble/release-20261017/ubuntu-24.04-server-cloudimg-arm64.img
qb_guest_user=lockstep
qb_proxy=$root/scripts/runner/provider/egress-proxy
qb_port_offset=100

qb_dir() { printf '%s/qemu/%s' "$caps" "$1"; }
qb_image() { printf '%s/images/%s' "$caps" "$qb_image_name"; }

qb_sha() { shasum -a 256 "$1" 2>/dev/null | cut -d ' ' -f 1 || sha256sum "$1" | cut -d ' ' -f 1; }

# The pinned base image, downloaded once into the runtime's state and verified every time it is used.
qb_image_ready() { # prints ok or a reason
  local img part want=${approved_image_digest#sha256:}
  img=$(qb_image)
  [ -d "$caps/images" ] || mkdir -m "$dmode" "$caps/images"
  if [ ! -f "$img" ]; then
    part=$img.partial
    curl -fsSL -o "$part" "$qb_image_url" > /dev/null 2>&1 || { rm -f "$part"; echo image-download-failed; return; }
    [ "$(qb_sha "$part")" = "$want" ] || { rm -f "$part"; echo image-digest-mismatch; return; }
    mv "$part" "$img"
    chmod 444 "$img"
  fi
  [ ! -L "$img" ] && [ "$(qb_sha "$img")" = "$want" ] || { echo image-digest-mismatch; return; }
  echo ok
}

qb_accel() {
  case $(uname -s) in
    Darwin) echo hvf ;;
    Linux) echo kvm ;;
    *) return 1 ;;
  esac
}

qb_proxy_port() { echo $(($(record_get "$1" ssh-port) + qb_port_offset)); }
qb_proxy_run() { printf '%s' "$1" | qb_sha /dev/stdin | cut -c 1-32; }

# The launch argument vector, one argument a line: everything Lockstep's own (names, numbers, its own paths).
qb_render_argv() { # CAPSULE
  local d sp pp cpus mem accel
  d=$(qb_dir "$1") sp=$(record_get "$1" ssh-port) pp=$(qb_proxy_port "$1")
  cpus=$(record_get "$1" cpus) mem=$(record_get "$1" memory-gib)
  accel=$(qb_accel) || return 1
  [[ $sp =~ ^[0-9]{5}$ ]] && [[ $cpus =~ ^[0-9]{1,2}$ ]] && [[ $mem =~ ^[0-9]{1,3}$ ]] || return 1
  printf '%s\n' qemu-system-aarch64 -name "lockstep-$1" -machine virt -accel "$accel" -cpu host -smp "$cpus" \
    -m "$((mem * 1024))" -bios edk2-aarch64-code.fd -nodefaults -monitor none -display none \
    -serial "file:$d/serial.log" -drive "if=virtio,file=$d/disk.qcow2" \
    -drive "if=virtio,format=raw,readonly=on,file=$d/seed.iso" \
    -netdev "user,id=n,restrict=on,ipv6=off,hostfwd=tcp:127.0.0.1:$sp-:22,guestfwd=tcp:10.0.2.100:3128-cmd:nc 127.0.0.1 $pp" \
    -device virtio-net-pci,netdev=n -daemonize -pidfile "$d/qemu.pid"
}

qb_pid() { # CAPSULE FILE -> the live pid in DIR/FILE, or nothing
  local p
  p=$(head -n 1 "$(qb_dir "$1")/$2" 2>/dev/null | tr -cd '0-9')
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null && echo "$p"
}

qb_status() { # CAPSULE -> Running | Stopped | absent
  local d
  d=$(qb_dir "$1")
  [ -f "$d/disk.qcow2" ] || { echo absent; return; }
  if [ -n "$(qb_pid "$1" qemu.pid)" ]; then echo Running; else echo Stopped; fi
}

qb_port_answers() { # PORT
  if [ "$(uname -s)" = Darwin ]; then nc -z -G 2 127.0.0.1 "$1" > /dev/null 2>&1
  else bash -c "exec 3<>/dev/tcp/127.0.0.1/$1" > /dev/null 2>&1
  fi
}

# The running capsule is exactly what was recorded, and its proxy is its own and answering. ok or a reason.
qb_audit() { # CAPSULE
  local d pid cmd want pp ppid pcmd n
  d=$(qb_dir "$1")
  [ -f "$d/argv" ] && [ ! -L "$d/argv" ] || { echo argv-missing; return; }
  [ "$(qb_render_argv "$1")" = "$(cat "$d/argv")" ] || { echo argv-changed; return; }
  # The recorded vector itself: one netdev, restricted, no IPv6, no defaults, no monitor.
  n=$(grep -cx -- '-netdev' "$d/argv")
  [ "$n" = 1 ] || { echo netdev-count; return; }
  grep -q '^user,id=n,restrict=on,ipv6=off,hostfwd=tcp:127\.0\.0\.1:[0-9]*-:22,guestfwd=tcp:10\.0\.2\.100:3128-cmd:nc 127\.0\.0\.1 [0-9]*$' "$d/argv" ||
    { echo netdev-not-restricted; return; }
  grep -qx -- '-nodefaults' "$d/argv" && grep -qx -- '-monitor' "$d/argv" || { echo defaults-or-monitor; return; }
  pid=$(qb_pid "$1" qemu.pid) || { echo not-running; return; }
  cmd=$(ps -ww -o command= -p "$pid" 2>/dev/null)
  want=$(tr '\n' ' ' < "$d/argv" | sed 's/ $//')
  [ "$cmd" = "$want" ] || { echo process-differs; return; }
  pp=$(qb_proxy_port "$1")
  ppid=$(qb_pid "$1" proxy.pid) || { echo proxy-not-running; return; }
  pcmd=$(ps -ww -o command= -p "$ppid" 2>/dev/null)
  case $pcmd in *"egress-proxy passthrough "*"--policy public --listen 127.0.0.1:$pp") ;; *) echo proxy-differs; return ;; esac
  qb_port_answers "$pp" || { echo proxy-not-answering; return; }
  echo ok
}

# One run of a fixed program in the guest over the capsule's own control channel. The argument vector is quoted
# for the guest's shell (ssh joins its arguments); stdin passes through.
qb_guest() { # CAPSULE ARGV...
  local d remote="" a
  d=$(qb_dir "$1")
  shift
  for a in "$@"; do remote="$remote $(printf '%q' "$a")"; done
  ssh -F "$d/ssh_config" capsule "cd / &&$remote"
}

# The same, for a transport started in the background (`... &`): the subshell becomes ssh itself, so $! is the
# transport and a kill ends it (as limactl shell was). Only ever called with `&`.
qb_guest_bg() { # CAPSULE ARGV...
  local d remote="" a
  d=$(qb_dir "$1")
  shift
  for a in "$@"; do remote="$remote $(printf '%q' "$a")"; done
  exec ssh -F "$d/ssh_config" capsule "cd / &&$remote"
}

qb_write_ssh_config() { # CAPSULE
  local d sp
  d=$(qb_dir "$1") sp=$(record_get "$1" ssh-port)
  printf 'Host capsule\n  HostName 127.0.0.1\n  Port %s\n  User %s\n  IdentityFile %s/id\n  IdentitiesOnly yes\n  BatchMode yes\n  ClearAllForwardings yes\n  ForwardAgent no\n  ForwardX11 no\n  PermitLocalCommand no\n  StrictHostKeyChecking accept-new\n  UserKnownHostsFile %s/known_hosts\n  ConnectTimeout 10\n  ServerAliveInterval 15\n  ServerAliveCountMax 4\n  LogLevel ERROR\n' \
    "$sp" "$qb_guest_user" "$d" "$d" > "$d/ssh_config"
}

qb_write_seed() { # CAPSULE
  local d s key
  d=$(qb_dir "$1") s=$(qb_dir "$1")/seed
  rm -rf "$s" "$d/seed.iso"
  mkdir -m 700 "$s"
  key=$(cat "$d/id.pub")
  printf 'instance-id: lockstep-%s\nlocal-hostname: lockstep-%s\n' "$1" "$1" > "$s/meta-data"
  cat > "$s/user-data" <<EOF
#cloud-config
users:
  - name: $qb_guest_user
    shell: /bin/bash
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    lock_passwd: true
    ssh_authorized_keys:
      - $key
ssh_pwauth: false
disable_root: true
package_update: false
package_upgrade: false
write_files:
  - path: /etc/apt/apt.conf.d/90lockstep-proxy
    content: |
      Acquire::http::Proxy "http://10.0.2.100:3128";
      Acquire::https::Proxy "http://10.0.2.100:3128";
  - path: /etc/environment
    content: |
      PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
      http_proxy=http://10.0.2.100:3128
      https_proxy=http://10.0.2.100:3128
      HTTP_PROXY=http://10.0.2.100:3128
      HTTPS_PROXY=http://10.0.2.100:3128
      no_proxy=localhost,127.0.0.1
      NO_PROXY=localhost,127.0.0.1
  - path: /etc/systemd/system/docker.service.d/proxy.conf
    content: |
      [Service]
      Environment="HTTP_PROXY=http://10.0.2.100:3128" "HTTPS_PROXY=http://10.0.2.100:3128" "NO_PROXY=localhost,127.0.0.1"
  - path: /etc/needrestart/conf.d/lockstep.conf
    content: |
      \$nrconf{restart} = 'l';
runcmd:
  - sed -i 's|http://ports.ubuntu.com|https://ports.ubuntu.com|g' /etc/apt/sources.list.d/ubuntu.sources
EOF
  if command -v hdiutil > /dev/null 2>&1; then
    hdiutil makehybrid -quiet -iso -joliet -default-volume-name cidata -o "$d/seed.iso" "$s" > /dev/null 2>&1
  elif command -v cloud-localds > /dev/null 2>&1; then
    cloud-localds "$d/seed.iso" "$s/user-data" "$s/meta-data" > /dev/null 2>&1
  elif command -v genisoimage > /dev/null 2>&1; then
    genisoimage -quiet -output "$d/seed.iso" -volid cidata -joliet -rock "$s/user-data" "$s/meta-data" > /dev/null 2>&1
  else
    return 1
  fi
  [ -f "$d/seed.iso" ]
}

# The capsule's proxy, then QEMU, then its control channel. ok or a reason.
qb_launch() { # CAPSULE
  local d pp i
  d=$(qb_dir "$1") pp=$(qb_proxy_port "$1")
  command -v qemu-system-aarch64 > /dev/null 2>&1 || { echo qemu-missing; return; }
  if [ -z "$(qb_pid "$1" proxy.pid)" ]; then
    qb_port_answers "$pp" && { echo proxy-port-in-use; return; }
    mkdir -p -m 700 "$d/proxy"
    nohup python3 "$qb_proxy" passthrough --run "$(qb_proxy_run "$1")" --ledger "$d/proxy" --allow - \
      --policy public --listen "127.0.0.1:$pp" < /dev/null >> "$d/proxy.log" 2>&1 &
    echo $! > "$d/proxy.pid"
    for i in $(seq 1 50); do qb_port_answers "$pp" && break; sleep 0.1; done
    qb_port_answers "$pp" || { echo proxy-start-failed; return; }
  fi
  if [ -z "$(qb_pid "$1" qemu.pid)" ]; then
    qb_port_answers "$(record_get "$1" ssh-port)" && { echo ssh-port-in-use; return; }
    qb_render_argv "$1" > "$d/argv" || { echo argv-render-failed; return; }
    local -a argv=()
    while IFS= read -r i; do argv+=("$i"); done < "$d/argv"
    "${argv[@]}" >> "$d/qemu.log" 2>&1 || { echo qemu-start-failed; return; }
  fi
  for i in $(seq 1 180); do
    qb_guest "$1" true < /dev/null > /dev/null 2>&1 && { echo ok; return; }
    [ -n "$(qb_pid "$1" qemu.pid)" ] || { echo qemu-exited; return; }
    sleep 1
  done
  echo control-channel-timeout
}

qb_stop() { # CAPSULE [force]
  local d pid i
  d=$(qb_dir "$1")
  pid=$(qb_pid "$1" qemu.pid)
  if [ -n "$pid" ]; then
    if [ "${2:-}" != force ]; then
      qb_guest "$1" sudo -n systemctl poweroff < /dev/null > /dev/null 2>&1
      for i in $(seq 1 60); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    fi
    kill "$pid" 2>/dev/null
    for i in $(seq 1 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    kill -9 "$pid" 2>/dev/null
  fi
  pid=$(qb_pid "$1" proxy.pid)
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null
    # Gone, and its port released, before anything starts again.
    for i in $(seq 1 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    kill -9 "$pid" 2>/dev/null
  fi
  rm -f "$d/qemu.pid" "$d/proxy.pid"
  return 0
}

# A new capsule's disk, key, seed and first boot, then the guest's base tools (through its own proxy). ok or a reason.
qb_provision() { # CAPSULE
  local d img why
  d=$(qb_dir "$1")
  [ -d "$caps/qemu" ] || mkdir -m "$dmode" "$caps/qemu"
  [ -d "$d" ] || mkdir -m 700 "$d"
  if [ ! -f "$d/disk.qcow2" ]; then
    why=$(qb_image_ready)
    [ "$why" = ok ] || { echo "$why"; return; }
    img=$(qb_image)
    [ -f "$d/id" ] || ssh-keygen -q -t ed25519 -N "" -C "lockstep-$1" -f "$d/id" > /dev/null 2>&1 || { echo key-failed; return; }
    qb_write_ssh_config "$1"
    qb_write_seed "$1" || { echo seed-failed; return; }
    qemu-img create -q -f qcow2 -b "$img" -F qcow2 "$d/disk.qcow2.partial" "$(record_get "$1" disk-gib)G" > /dev/null 2>&1 ||
      { rm -f "$d/disk.qcow2.partial"; echo disk-create-failed; return; }
    mv "$d/disk.qcow2.partial" "$d/disk.qcow2"
  fi
  why=$(qb_launch "$1")
  [ "$why" = ok ] || { echo "$why"; return; }
  qb_guest "$1" cloud-init status --wait < /dev/null > "$d/cloud-init.log" 2>&1
  qb_guest "$1" sudo -n bash -c 'set -e; export DEBIAN_FRONTEND=noninteractive; . /etc/environment; export http_proxy https_proxy; if ! command -v docker >/dev/null 2>&1; then apt-get update -q; apt-get install -y -q --no-install-recommends docker.io docker-compose-v2 docker-buildx git build-essential ca-certificates curl python3 jq rsync; fi; systemctl daemon-reload; systemctl enable --now docker' \
    < /dev/null > "$d/setup.log" 2>&1 || { echo guest-setup-failed; return; }
  echo ok
}
