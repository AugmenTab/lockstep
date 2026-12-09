# Lockstep's execution VMs, sourced by ./lockstep (nothing here runs on its own).
#
# The service asks for VMs in vms.desired (in the state directory), as it asks
# for folders: a first line "request TAB id", then one line per VM it needs
# running, "dev TAB name TAB cpus TAB memory-mib TAB disk-gib" (a project's
# development VM, whose disk persists while the project exists) or
# "verify TAB name TAB cpus TAB memory-mib TAB disk-gib TAB token" (the shared
# verifier, whose disk is made fresh from the base image every time it starts
# and thrown away when it stops; the token, new for each start, is written
# into it so the service can confirm it reached this start's VM). Every VM not
# named is stopped. The watcher applies a new request (apply_vms) and answers
# in vms.status: "request TAB id", then "vm TAB name TAB started TAB port" or
# "vm TAB name TAB failed TAB reason" for each VM named, and
# "vm TAB name TAB stopped" or "vm TAB name TAB stop-failed TAB reason" for each
# one it stopped. Started means QEMU runs; the service waits for the VM's SSH
# itself. A VM's QEMU is only ever signalled after its identity is checked (the
# process's command line names this VM's disk), never on a PID file alone.
#
# Each VM: QEMU with hardware virtualization, a copy-on-write disk over the
# pinned Ubuntu image, user-mode networking with restrict=on (no route out of
# the VM: no internet, no host services) and one forwarded port, 127.0.0.1 to
# the VM's SSH, for the service. Its first boot (cloud-init) creates the user
# lockstep (the service's own SSH account, with sudo; no role runs as it), the
# user engineer (the Implementer's tools; no sudo) and the user check (the
# Planner's and Reviewer's read-only tools and the checks; no sudo), installs
# the guest executor and a host key made here, so the service knows the key
# before it connects. Since no role's account can become another, killing an
# account's processes ends everything a role started. Nothing of the owner's
# (folders, credentials, Docker) is given to a VM; the provider's sign-in never
# leaves the provider container.
#
# Derived from the Phase 5/6 QEMU backend (scripts/capsule/qemu-backend.sh),
# without its egress proxy, Docker provisioning and audit records.

vm_dir=$data_dir/vm
vm_image_url=https://cloud-images.ubuntu.com/releases/noble/release-20261017/ubuntu-24.04-server-cloudimg-arm64.img
vm_image_digest=50e24e1fb79e89116e939d90aa7738f7af48c442fa1bc2510131e0b39c50348e
vm_first_port=${LOCKSTEP_VM_FIRST_PORT:-47500}

vm_sha() { shasum -a 256 "$1" 2>/dev/null | cut -d ' ' -f 1 || sha256sum "$1" | cut -d ' ' -f 1; }

vm_accel() {
  case $(uname -s) in
    Darwin) echo hvf ;;
    Linux) echo kvm ;;
    *) return 1 ;;
  esac
}

# The pinned base image, downloaded once (or copied from LOCKSTEP_VM_IMAGE, a
# local copy) and checked against its digest whenever a disk is made from it.
# Prints ok or a reason.
vm_image_ready() {
  local img=$vm_dir/base.img part
  if [ ! -f "$img" ]; then
    part=$img.partial
    if [ -n "${LOCKSTEP_VM_IMAGE:-}" ]; then
      cp "$LOCKSTEP_VM_IMAGE" "$part" 2>/dev/null || { rm -f "$part"; echo "the VM image $LOCKSTEP_VM_IMAGE could not be copied"; return; }
    else
      curl -fsSL -o "$part" "$vm_image_url" > /dev/null 2>&1 || { rm -f "$part"; echo "the VM image could not be downloaded"; return; }
    fi
    [ "$(vm_sha "$part")" = "$vm_image_digest" ] || { rm -f "$part"; echo "the VM image is not the pinned one"; return; }
    mv "$part" "$img"
    chmod 444 "$img"
  fi
  [ ! -L "$img" ] && [ "$(vm_sha "$img")" = "$vm_image_digest" ] || { echo "the VM image is not the pinned one"; return; }
  echo ok
}

# The service's key for every VM, the known host keys and its SSH settings
# (mounted read-only into the service at /vm).
vm_prepare_access() {
  mkdir -p "$vm_dir/access"
  [ -f "$vm_dir/access/client" ] || ssh-keygen -q -t ed25519 -N "" -C lockstep-service -f "$vm_dir/access/client" > /dev/null
  touch "$vm_dir/access/known_hosts" "$vm_dir/access/ssh_config"
}

# A VM's directory, host key and port (kept for its life).
vm_prepare() { # NAME
  local d=$vm_dir/$1 port used
  mkdir -p "$d"
  [ -f "$d/host_key" ] || ssh-keygen -q -t ed25519 -N "" -C "$1" -f "$d/host_key" > /dev/null
  if [ ! -f "$d/port" ]; then
    port=$vm_first_port
    while :; do
      used=$(cat "$vm_dir"/*/port 2>/dev/null | grep -cx "$port" || true)
      [ "$used" = 0 ] && break
      port=$((port + 1))
    done
    printf '%s\n' "$port" > "$d/port"
  fi
}

# The known_hosts and ssh_config the service uses: every VM by its name.
vm_write_access() {
  local d name port known config
  known=$(mktemp "$vm_dir/access/known_hosts.XXXXXX")
  config=$(mktemp "$vm_dir/access/ssh_config.XXXXXX")
  for d in "$vm_dir"/*/; do
    name=$(basename "$d")
    [ -f "$d/host_key.pub" ] && [ -f "$d/port" ] || continue
    port=$(cat "$d/port")
    printf '%s %s\n' "$name" "$(cut -d ' ' -f 1,2 "$d/host_key.pub")" >> "$known"
    printf 'Host %s\n  HostName host.docker.internal\n  Port %s\n  HostKeyAlias %s\n' "$name" "$port" "$name" >> "$config"
  done
  printf 'Host *\n  User lockstep\n  IdentityFile /vm/client\n  IdentitiesOnly yes\n  BatchMode yes\n  StrictHostKeyChecking yes\n  UserKnownHostsFile /vm/known_hosts\n  ClearAllForwardings yes\n  ForwardAgent no\n  ForwardX11 no\n  PermitLocalCommand no\n  ConnectTimeout 5\n  ServerAliveInterval 15\n  ServerAliveCountMax 4\n  LogLevel ERROR\n' >> "$config"
  chmod 644 "$known" "$config"
  mv "$known" "$vm_dir/access/known_hosts"
  mv "$config" "$vm_dir/access/ssh_config"
}

vm_write_seed() { # NAME [TOKEN]
  local d=$vm_dir/$1 s client private public instance token=${2:-none}
  s=$d/seed
  rm -rf "$s" "$d/seed.iso"
  mkdir -m 700 "$s"
  client=$(cat "$vm_dir/access/client.pub")
  public=$(cut -d ' ' -f 1,2 "$d/host_key.pub")
  private=$(sed 's/^/      /' "$d/host_key")
  cat > "$s/user-data" <<EOF
#cloud-config
users:
  - name: lockstep
    shell: /bin/bash
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    lock_passwd: true
    ssh_authorized_keys:
      - $client
  - name: engineer
    shell: /bin/bash
    lock_passwd: true
  - name: check
    shell: /bin/bash
    lock_passwd: true
ssh_pwauth: false
disable_root: true
package_update: false
package_upgrade: false
ssh_deletekeys: true
ssh_genkeytypes: [ed25519]
ssh_keys:
  ed25519_private: |
$private
  ed25519_public: $public
write_files:
  - path: /opt/lockstep/guest-exec
    permissions: "0755"
    encoding: b64
    content: $(base64 < "$root/runtime/vm/guest-exec" | tr -d '\n')
  - path: /opt/lockstep/instance
    permissions: "0644"
    content: $token
EOF
  instance=$(vm_sha "$s/user-data" | cut -c 1-16)
  printf 'instance-id: lockstep-%s-%s\nlocal-hostname: lockstep-%s\n' "$1" "$instance" "$1" > "$s/meta-data"
  if command -v hdiutil > /dev/null 2>&1; then
    hdiutil makehybrid -quiet -iso -joliet -default-volume-name cidata -o "$d/seed.iso" "$s" > /dev/null 2>&1
  elif command -v genisoimage > /dev/null 2>&1; then
    genisoimage -quiet -output "$d/seed.iso" -volid cidata -joliet -rock "$s/user-data" "$s/meta-data" > /dev/null 2>&1
  else
    return 1
  fi
  [ -f "$d/seed.iso" ]
}

# The live QEMU pid of the VM, or nothing: the PID file's process only if it
# is still this VM's QEMU (its command line names this VM and its disk), so a
# number another process took over is never signalled.
vm_pid() { # NAME
  local p args
  p=$(head -n 1 "$vm_dir/$1/qemu.pid" 2>/dev/null | tr -cd '0-9' || true)
  [ -n "$p" ] || return 0
  args=$(ps -ww -p "$p" -o args= 2>/dev/null || true)
  case "$args" in
    *qemu-system-*" -name lockstep-$1 "*"file=$vm_dir/$1/disk.qcow2"*) echo "$p" ;;
  esac
}

# Starts the VM (its disk made first if it has none). Prints ok or a reason. A
# verifier is only ever started fresh: one still running is refused, not reused.
vm_start() { # KIND NAME CPUS MEMORY-MIB DISK-GIB [TOKEN]
  local kind=$1 name=$2 cpus=$3 mem=$4 disk=$5 token=${6:-} d=$vm_dir/$2 why accel
  [[ $cpus =~ ^[0-9]{1,2}$ ]] && [[ $mem =~ ^[0-9]{3,6}$ ]] && [[ $disk =~ ^[0-9]{1,4}$ ]] || { echo "the VM's resources are invalid"; return; }
  if [ "$kind" = verify ]; then
    [[ $token =~ ^[0-9a-f]{16,64}$ ]] || { echo "the verifier's token is invalid"; return; }
    [ -z "$(vm_pid "$name")" ] || { echo "a previous verifier is still running"; return; }
  fi
  [ -n "$(vm_pid "$name")" ] && { echo ok; return; }
  command -v qemu-system-aarch64 > /dev/null 2>&1 || { echo "QEMU is not installed (qemu-system-aarch64)"; return; }
  accel=$(vm_accel) || { echo "this computer has no supported hypervisor"; return; }
  why=$(vm_image_ready)
  [ "$why" = ok ] || { echo "$why"; return; }
  vm_prepare "$name"
  vm_write_access
  vm_write_seed "$name" "$token" || { echo "the VM's first-boot configuration could not be made"; return; }
  # A verifier always starts from the clean image.
  [ "$kind" = verify ] && rm -f "$d/disk.qcow2"
  if [ ! -f "$d/disk.qcow2" ]; then
    qemu-img create -q -f qcow2 -b "$vm_dir/base.img" -F qcow2 "$d/disk.qcow2.partial" "${disk}G" > /dev/null 2>&1 ||
      { rm -f "$d/disk.qcow2.partial"; echo "the VM's disk could not be made"; return; }
    mv "$d/disk.qcow2.partial" "$d/disk.qcow2"
  fi
  qemu-system-aarch64 -name "lockstep-$name" -machine virt -accel "$accel" -cpu host -smp "$cpus" -m "$mem" \
    -bios edk2-aarch64-code.fd -nodefaults -monitor none -display none \
    -serial "file:$d/serial.log" -drive "if=virtio,file=$d/disk.qcow2" \
    -drive "if=virtio,format=raw,readonly=on,file=$d/seed.iso" \
    -netdev "user,id=n,restrict=on,ipv6=off,hostfwd=tcp:127.0.0.1:$(cat "$d/port")-:22" \
    -device virtio-net-pci,netdev=n -device virtio-balloon-pci,free-page-reporting=on \
    -daemonize -pidfile "$d/qemu.pid" > "$d/qemu.log" 2>&1 8>&- 9>&- ||
    { echo "QEMU did not start (see $d/qemu.log)"; return; }
  echo ok
}

# Stops the VM: a development VM is asked to power off first (its disk is
# kept); a verifier is ended and its disk thrown away. Only this VM's own QEMU
# is signalled (vm_pid), and only once it is confirmed gone is the VM stopped:
# prints ok, or a reason (its disk and PID file are then kept, so nothing new
# starts over it).
vm_stop() { # NAME
  local d=$vm_dir/$1 pid i
  pid=$(vm_pid "$1")
  if [ -n "$pid" ]; then
    if [ -f "$d/kind" ] && [ "$(cat "$d/kind")" = dev ]; then
      ssh -i "$vm_dir/access/client" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5 \
        -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$vm_dir/access/known_hosts" -o HostKeyAlias="$1" \
        -p "$(cat "$d/port")" lockstep@127.0.0.1 sudo -n systemctl poweroff < /dev/null > /dev/null 2>&1 || true
      for i in $(seq 1 30); do [ -n "$(vm_pid "$1")" ] || break; sleep 1; done
    fi
    [ -n "$(vm_pid "$1")" ] && kill "$pid" 2>/dev/null
    for i in $(seq 1 50); do [ -n "$(vm_pid "$1")" ] || break; sleep 0.1; done
    [ -n "$(vm_pid "$1")" ] && kill -9 "$pid" 2>/dev/null
    for i in $(seq 1 50); do [ -n "$(vm_pid "$1")" ] || break; sleep 0.1; done
    if [ -n "$(vm_pid "$1")" ]; then
      echo "its QEMU process $pid did not end"
      return
    fi
  fi
  rm -f "$d/qemu.pid"
  if [ -f "$d/kind" ] && [ "$(cat "$d/kind")" = verify ]; then
    rm -f "$d/disk.qcow2"
  fi
  echo ok
}

# Decides the current VM request: every VM named is started, every other stopped.
apply_vms() {
  local desired=$state_dir/vms.desired snapshot status request kind name cpus mem disk token why d
  local -a wanted=()
  snapshot=$(mktemp "$state_dir/vms.snapshot.XXXXXX")
  status=$(mktemp "$state_dir/vms.status.XXXXXX")
  cp "$desired" "$snapshot"
  request=$(request_of "$snapshot")
  vm_prepare_access
  printf 'request\t%s\n' "$request" > "$status"
  # Every VM not wanted is stopped first, so a verifier's new start never meets the old one.
  while IFS="$tab" read -r kind name _; do
    case "$kind:$name" in
      dev:dev-[0-9a-f]* | verify:verify) wanted+=("$name") ;;
    esac
  done < <(sed 1d "$snapshot")
  for d in "$vm_dir"/*/; do
    name=$(basename "$d")
    [ "$name" = access ] && continue
    case " ${wanted[*]-} " in
      *" $name "*) ;;
      *)
        [ -f "$d/qemu.pid" ] || continue
        why=$(vm_stop "$name")
        if [ "$why" = ok ]; then
          printf 'vm\t%s\tstopped\n' "$name" >> "$status"
        else
          printf 'vm\t%s\tstop-failed\t%s\n' "$name" "$why" >> "$status"
        fi
        ;;
    esac
  done
  wanted=()
  while IFS="$tab" read -r kind name cpus mem disk token; do
    case "$kind:$name" in
      dev:dev-[0-9a-f]* | verify:verify) ;;
      *) continue ;;
    esac
    [[ $name =~ ^[a-z0-9-]{1,48}$ ]] || continue
    wanted+=("$name")
    mkdir -p "$vm_dir/$name"
    printf '%s\n' "$kind" > "$vm_dir/$name/kind"
    why=$(vm_start "$kind" "$name" "$cpus" "$mem" "$disk" "$token")
    if [ "$why" = ok ]; then
      printf 'vm\t%s\tstarted\t%s\n' "$name" "$(cat "$vm_dir/$name/port")" >> "$status"
    else
      printf 'vm\t%s\tfailed\t%s\n' "$name" "$why" >> "$status"
    fi
  done < <(sed 1d "$snapshot")
  mv "$status" "$state_dir/vms.status"
  printf '%s\n' "$request" > "$snapshot"
  mv "$snapshot" "$state_dir/vms.applied"
}

vms_changed() {
  [ -f "$state_dir/vms.desired" ] || return 1
  [ "$(request_of "$state_dir/vms.desired")" != "$(cat "$state_dir/vms.applied" 2>/dev/null || true)" ]
}

# Stops every VM (when Lockstep stops).
stop_vms() {
  local d
  [ -d "$vm_dir" ] || return 0
  for d in "$vm_dir"/*/; do
    [ "$(basename "$d")" = access ] || vm_stop "$(basename "$d")" > /dev/null
  done
  rm -f "$state_dir/vms.applied"
}
