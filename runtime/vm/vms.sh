# Lockstep's execution VMs, sourced by ./lockstep (nothing here runs on its own).
#
# The service asks for VMs in vms.desired (in the state directory), as it asks
# for folders: a first line "request TAB id", then one line per VM it needs
# running, "dev TAB name TAB cpus TAB memory-mib TAB disk-gib" (a project's
# development VM, whose disk persists while the project exists) or
# "verify TAB name TAB cpus TAB memory-mib TAB disk-gib TAB token" (a shared
# verifier slot, verify-1 or verify-2, whose disk is made fresh from the base
# image every time it starts and thrown away when it stops; the token, the
# slot's lease, new for each start, is written into it so the service can
# confirm it reached this start's VM, and a later request naming the same
# token keeps that start running), and "stop TAB name" for each VM the service
# needs confirmed stopped, whether or not it was ever made. Every VM not named
# to run is stopped. The watcher applies a new request (apply_vms) and answers
# in vms.status: "request TAB id", then "vm TAB name TAB started TAB port" or
# "vm TAB name TAB failed TAB reason" for each VM named to run, and
# "vm TAB name TAB stopped" (stopped now, or not running: also for a VM named
# in a stop line that was never made) or "vm TAB name TAB stop-failed TAB
# reason" for every other VM it has: a VM is known to be stopped only when the
# answer says so. While a VM could not be
# stopped, no VM is started (what it holds is not given to another). Started
# means QEMU runs; the service waits for the VM's SSH
# itself. A VM's QEMU is only ever signalled after its identity is checked (the
# process's command line names this VM's disk), never on a PID file alone.
#
# Each VM: QEMU with hardware virtualization, a copy-on-write disk over the
# VMs' image (the pinned Ubuntu image with Docker's tools, see vm_provision),
# user-mode networking with restrict=on (no route out of the VM: no host
# services, no address of its own on the internet) and one forward in, from
# 127.0.0.1 to the VM's SSH, for the service. Its one way out is the VM's proxy
# address (vm_proxy, 10.77.0.100:3128, an address of the VM itself), served by
# one SSH connection from this computer (runtime/vm/forward: a remote forward,
# kept up while the VM runs) to the VMs' egress boundary (vm-egress: the
# provider's egress program, in its own container, published on 127.0.0.1
# only). Each of the VM's connections there is a channel of that one
# connection, so it starts no process here, and the forward's descriptors
# (vm_forward_files) bound how many a VM has at once before anything is
# admitted. The boundary passes only HTTPS (CONNECT) and plain HTTP to the
# hosts in vm-network.allow (package registries and source hosts; the owner
# may edit it; with none, every request is refused), and only at public
# addresses: a name is resolved once and connected to at an address checked
# to be public, so an allowed name cannot lead to this computer, its network
# or a VM; it bounds its own connections, a request's head, an idle
# connection and every connection's lifetime (an absolute deadline). This
# controls where the VMs connect, not what an allowed public service carries.
# Every program in the VM is given that proxy (/etc/environment, which
# sudo reads, apt's and the containers' configuration). Its first boot (cloud-init) creates the user
# lockstep (the service's own SSH account, with sudo; no role runs as it), the
# user engineer (the Implementer's tools; no sudo) and the user check (the
# Planner's and Reviewer's read-only tools and the checks; no sudo), installs
# the guest executor and a host key made here, so the service knows the key
# before it connects. Since no role's account can become another, killing an
# account's processes ends everything a role started. Nothing of the owner's
# (folders, credentials, Docker) is given to a VM; the provider's sign-in never
# leaves the provider container.
#
# Docker in the VMs is Podman, rootless, with its docker command and compose:
# each role's containers run as that role's own account, so no role can become
# root or the other through them (a docker group would give it root).
#
# Derived from the Phase 5/6 QEMU backend (scripts/capsule/qemu-backend.sh),
# without its audit records.

vm_dir=$data_dir/vm
vm_image_url=https://cloud-images.ubuntu.com/releases/noble/release-20261017/ubuntu-24.04-server-cloudimg-arm64.img
vm_image_digest=50e24e1fb79e89116e939d90aa7738f7af48c442fa1bc2510131e0b39c50348e
vm_first_port=${LOCKSTEP_VM_FIRST_PORT:-47500}
# The VMs' egress boundary, on this computer's loopback only.
vm_egress=lockstep-$instance-vm-egress
vm_egress_port=${LOCKSTEP_VM_EGRESS_PORT:-$((vm_first_port - 1))}
vm_allow=$data_dir/vm-network.allow
# The descriptors a VM's forward may hold (its connections to the boundary at
# once, less a few of its own), and the boundary's connections for every VM together.
vm_forward_files=48
vm_egress_connections=128
# The VMs' own network (QEMU's user-mode network), and the proxy's address in
# it: apart from 10.0.2.0/24, which slirp4netns (the containers' network) uses
# inside the VM. (Podman's other choice, pasta, needs a default route the
# restricted network does not give.)
vm_net=10.77.0.0/24
vm_proxy_host=10.77.0.100
vm_proxy_port=3128
vm_proxy=http://$vm_proxy_host:$vm_proxy_port
# What every VMs' image holds beyond the pinned image (./lockstep vm-image adds more).
vm_default_packages="podman podman-docker podman-compose uidmap fuse-overlayfs slirp4netns"

# The hosts the VMs may reach, as the owner can edit them: one name per line
# (a "*.DOMAIN" line allows DOMAIN's subdomains), # comments. Written with the
# defaults the first time.
vm_allow_defaults() {
  cat <<'EOF'
# Hosts Lockstep's VMs may reach (HTTPS on 443, plain HTTP on 80), through
# their egress boundary. One name per line; "*.example.com" allows the
# subdomains of example.com. Every other address is refused, and so is an
# allowed name that resolves to a private or local address. With no name at all
# the VMs are offline: every request is refused (and logged). Changes apply
# when the next VM starts (or ./lockstep stop, then start). What was refused:
# ./lockstep vm-network.
# To permit HTTPS to public DNS hosts across registries, add @public-https.

# Container registries
*.docker.io
*.docker.com
ghcr.io
pkg-containers.githubusercontent.com
quay.io
*.quay.io
mcr.microsoft.com
*.data.mcr.microsoft.com
registry.k8s.io
public.ecr.aws
gcr.io
mirror.gcr.io

# Haskell and related package archives
hackage.haskell.org
hackage-content.haskell.org
hackage-mirror.fpcomplete.com
# Cabal signed index fallback mirrors also use HTTP
hackage.fpcomplete.com
objects-us-east-1.dream.io
www.stackage.org
stackage.org
downloads.haskell.org
get-ghcup.haskell.org

# Additional package registries
api.nuget.org
www.nuget.org
globalcdn.nuget.org
repo.hex.pm
builds.hex.pm
hex.pm
repo.scala-sbt.org
repo.clojars.org
clojars.org
packagist.org
registry.npmjs.com
cpan.org
www.cpan.org
cpan.metacpan.org
cran.r-project.org
cloud.r-project.org
pkg.julialang.org
*.pkg.julialang.org
packages.swift.org
ziglang.org
releases.llvm.org
archive.apache.org

# JavaScript
registry.npmjs.org
registry.yarnpkg.com
repo.yarnpkg.com
nodejs.org

# Python
pypi.org
files.pythonhosted.org

# Rust
crates.io
index.crates.io
static.crates.io
static.rust-lang.org

# Go
proxy.golang.org
sum.golang.org
dl.google.com

# Java
repo.maven.apache.org
repo1.maven.org
plugins.gradle.org
plugins-artifacts.gradle.org
services.gradle.org
downloads.gradle.org

# Ruby, PHP
rubygems.org
index.rubygems.org
repo.packagist.org

# Dart and Flutter (the SDK, packages and the engine's Android artifacts), Android
pub.dev
pub.dartlang.org
storage.googleapis.com
maven.google.com
dl-ssl.google.com

# Source hosts
github.com
api.github.com
codeload.github.com
objects.githubusercontent.com
raw.githubusercontent.com
release-assets.githubusercontent.com
gitlab.com

# Linux package archives (inside containers)
ports.ubuntu.com
archive.ubuntu.com
security.ubuntu.com
deb.debian.org
security.debian.org
dl-cdn.alpinelinux.org
EOF
}

# The allowed list as the egress boundary takes it: each name on 443 and 80.
vm_allow_targets() {
  local line out=""
  [ -f "$vm_allow" ] || vm_allow_defaults > "$vm_allow"
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%%#*}
    line=$(printf '%s' "$line" | tr -d ' \t\r' | tr '[:upper:]' '[:lower:]')
    if [ "$line" = @public-https ]; then
      out="$out,@public-https:443"
      continue
    fi
    [[ $line =~ ^(\*\.)?[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] || continue
    out="$out,$line:443,$line:80"
  done < "$vm_allow"
  printf '%s' "${out#,}"
}

# The VMs' egress boundary, started if it is not running as the allowed list
# now says: no capabilities, read-only, as nobody, published on 127.0.0.1 only,
# public addresses only, its connections bounded. An empty list is an offline
# policy: the boundary runs and refuses (and logs) every request. Prints ok or
# a reason.
vm_ensure_egress() {
  local targets digest
  targets=$(vm_allow_targets)
  digest=$(printf 'public-only-v3 %s %s' "$vm_egress_connections" "$targets" | shasum -a 256 2>/dev/null | cut -c 1-16 || true)
  if [ "$(docker container inspect -f '{{.State.Running}} {{index .Config.Labels "lockstep.allow"}}' "$vm_egress" 2>/dev/null || true)" = "true $digest" ]; then
    echo ok
    return
  fi
  docker rm -f "$vm_egress" > /dev/null 2>&1 || true
  docker run -d \
    --name "$vm_egress" \
    --label "lockstep.instance=$instance" \
    --label "lockstep.allow=$digest" \
    --network bridge \
    --publish "127.0.0.1:$vm_egress_port:3128" \
    --user 65534:65534 \
    --cap-drop ALL \
    --security-opt no-new-privileges \
    --read-only \
    "$provider_image" /opt/lockstep/egress serve --listen 0.0.0.0:3128 --allow "$targets" --http \
    --public-only --max-connections "$vm_egress_connections" \
    >> "$log_dir/vm-egress.log" 2>&1 || { echo "the VMs' egress boundary did not start (see $log_dir/vm-egress.log)"; return; }
  echo ok
}

vm_egress_running() { [ "$(docker container inspect -f '{{.State.Running}}' "$vm_egress" 2>/dev/null || echo false)" = true ]; }

vm_sha() {
  if command -v openssl >/dev/null; then
    openssl dgst -sha256 < "$1" | awk '{print $NF}'
  elif command -v sha256sum >/dev/null; then
    sha256sum "$1" | cut -d ' ' -f 1
  else
    shasum -a 256 "$1" | cut -d ' ' -f 1
  fi
}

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
bootcmd:
  - [ip, address, replace, ${vm_proxy_host}/32, dev, lo]
write_files:
  - path: /etc/ssh/sshd_config.d/50-lockstep.conf
    permissions: "0644"
    content: |
      AllowTcpForwarding remote
      GatewayPorts clientspecified
      PermitListen ${vm_proxy_host}:${vm_proxy_port}
      AllowStreamLocalForwarding no
      PermitTunnel no
      X11Forwarding no
  - path: /opt/lockstep/guest-exec
    permissions: "0755"
    encoding: b64
    content: $(base64 < "$root/runtime/vm/guest-exec" | tr -d '\n')
  - path: /opt/lockstep/instance
    permissions: "0644"
    content: $token
  - path: /etc/environment
    append: true
    content: |
      CARGO_NET_RETRY=3
      PIP_RETRIES=3
      npm_config_fetch_retries=3
      BUILDAH_LAYERS=true
      http_proxy=$vm_proxy
      https_proxy=$vm_proxy
      HTTP_PROXY=$vm_proxy
      HTTPS_PROXY=$vm_proxy
      no_proxy=localhost,127.0.0.1,::1
      NO_PROXY=localhost,127.0.0.1,::1
  - path: /etc/apt/apt.conf.d/95lockstep-proxy
    permissions: "0644"
    content: |
      Acquire::Retries "3";
      Acquire::http::Proxy "$vm_proxy";
      Acquire::https::Proxy "$vm_proxy";
  - path: /etc/containers/registries.conf.d/50-lockstep.conf
    permissions: "0644"
    content: |
      unqualified-search-registries = ["docker.io"]
      short-name-mode = "permissive"
  - path: /etc/containers/containers.conf.d/50-lockstep.conf
    permissions: "0644"
    content: |
      [containers]
      http_proxy = true
      [engine]
      cgroup_manager = "cgroupfs"
      events_logger = "file"
      compose_providers = ["/usr/bin/podman-compose"]
      compose_warning_logs = false
      [network]
      default_rootless_network_cmd = "slirp4netns"
  - path: /etc/containers/nodocker
    permissions: "0644"
    content: ""
EOF
  instance=$(vm_sha "$s/user-data" | cut -c 1-16)
  printf 'instance-id: lockstep-%s-%s\nlocal-hostname: lockstep-%s\n' "$1" "$instance" "$1" > "$s/meta-data"
  vm_make_iso "$s" "$d/seed.iso"
}

# A cloud-init seed (cidata) image of the folder's user-data and meta-data.
vm_make_iso() { # FOLDER ISO
  if command -v hdiutil > /dev/null 2>&1; then
    hdiutil makehybrid -quiet -iso -joliet -default-volume-name cidata -o "$2" "$1" > /dev/null 2>&1
  elif command -v genisoimage > /dev/null 2>&1; then
    genisoimage -quiet -output "$2" -volid cidata -joliet -rock "$1/user-data" "$1/meta-data" > /dev/null 2>&1
  else
    return 1
  fi
  [ -f "$2" ]
}

# The image VMs start from: the one provisioned from the pinned image with the
# default packages (and any ./lockstep vm-image added). Prints its path, or a
# reason (one that is missing, lacks a default package or is not the one
# recorded is refused).
vm_backing() {
  local p=$vm_dir/provisioned
  if ! vm_image_current; then
    echo "the VMs' image is not prepared; stop Lockstep (./lockstep stop) and start it again (./lockstep start) to prepare it"
  elif [ -f "$p.sha256" ] && [ ! -L "$p.img" ] && [ "$(vm_sha "$p.img")" = "$(cat "$p.sha256")" ]; then
    echo "$p.img"
  else
    echo "the provisioned VM image is not the one ./lockstep vm-image made; run it again"
  fi
}

# Whether the provisioned image exists and holds every default package.
vm_image_current() {
  local p=$vm_dir/provisioned package
  [ -f "$p.img" ] && [ -f "$p.packages" ] || return 1
  for package in $vm_default_packages; do
    grep -qx "$package" "$p.packages" || return 1
  done
}

# The packages the provisioned image holds beyond the defaults.
vm_extra_packages() {
  local package
  [ -f "$vm_dir/provisioned.packages" ] || return 0
  while IFS= read -r package; do
    case " $vm_default_packages " in
      *" $package "*) ;;
      *) [ -n "$package" ] && printf '%s\n' "$package" ;;
    esac
  done < "$vm_dir/provisioned.packages"
}

# Makes the provisioned image: the pinned image with these Ubuntu packages
# installed, by booting it once with an unrestricted network (the only time
# a VM has one) and nothing of Lockstep's; it is checked to hold every package, cleaned for
# a first boot, and recorded with its digest and packages. Prints ok or a
# reason. Its log is $vm_dir/image/serial.log.
vm_provision() { # PACKAGE...
  local b=$vm_dir/image p=$vm_dir/provisioned accel why i pid
  accel=$(vm_accel) || { echo "this computer has no supported hypervisor"; return; }
  command -v qemu-system-aarch64 > /dev/null 2>&1 || { echo "QEMU is not installed (qemu-system-aarch64)"; return; }
  why=$(vm_image_ready)
  [ "$why" = ok ] || { echo "$why"; return; }
  rm -rf "$b"
  mkdir -p "$b/seed"
  {
    printf '#cloud-config\npackage_update: true\npackages:\n'
    printf '  - %s\n' "$@"
    printf 'runcmd:\n'
    printf '  - [sh, -c, "dpkg -s %s > /dev/null && echo LOCKSTEP-PACKAGES-INSTALLED > /dev/ttyAMA0"]\n' "$*"
    printf '  - [cloud-init, clean, --logs, --machine-id, --seed]\n'
    printf 'power_state:\n  mode: poweroff\n  condition: true\n'
  } > "$b/seed/user-data"
  printf 'instance-id: lockstep-image-%s\nlocal-hostname: lockstep-image\n' "$(vm_sha "$b/seed/user-data" | cut -c 1-16)" > "$b/seed/meta-data"
  vm_make_iso "$b/seed" "$b/seed.iso" || { echo "the image's first-boot configuration could not be made"; return; }
  # 8 GiB, the smallest disk a VM may have: its first boot grows the root
  # partition to the disk, and a VM's disk over this image is never smaller.
  qemu-img create -q -f qcow2 -b "$vm_dir/base.img" -F qcow2 "$b/disk.qcow2" 8G > /dev/null 2>&1 || { echo "the image's disk could not be made"; return; }
  qemu-system-aarch64 -name lockstep-image -machine virt -accel "$accel" -cpu host -smp 2 -m 2048 \
    -bios edk2-aarch64-code.fd -nodefaults -monitor none -display none \
    -serial "file:$b/serial.log" -drive "if=virtio,file=$b/disk.qcow2" \
    -drive "if=virtio,format=raw,readonly=on,file=$b/seed.iso" \
    -netdev user,id=n,ipv6=off -device virtio-net-pci,netdev=n \
    -daemonize -pidfile "$b/qemu.pid" > "$b/qemu.log" 2>&1 8>&- 9>&- || { echo "QEMU did not start (see $b/qemu.log)"; return; }
  pid=$(cat "$b/qemu.pid")
  # It powers itself off when the packages are installed (at most 30 minutes).
  for i in $(seq 1 1800); do kill -0 "$pid" 2> /dev/null || break; sleep 1; done
  if kill -0 "$pid" 2> /dev/null; then
    kill "$pid" 2> /dev/null
    echo "the image was not ready within 30 minutes (see $b/serial.log)"
    return
  fi
  grep -q LOCKSTEP-PACKAGES-INSTALLED "$b/serial.log" || { echo "not every package was installed (see $b/serial.log)"; return; }
  qemu-img convert -q -O qcow2 "$b/disk.qcow2" "$p.img.partial" > /dev/null 2>&1 || { rm -f "$p.img.partial"; echo "the image could not be written"; return; }
  chmod 444 "$p.img.partial"
  vm_sha "$p.img.partial" > "$p.sha256.partial"
  printf '%s\n' "$@" > "$p.packages"
  mv "$p.img.partial" "$p.img"
  mv "$p.sha256.partial" "$p.sha256"
  rm -rf "$b"
  echo ok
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

# The QEMU pid of some running VM of this installation, or nothing.
vm_pid_any() {
  local d
  [ -d "$vm_dir" ] || return 0
  for d in "$vm_dir"/*/; do
    [ -d "$d" ] || continue
    vm_pid "$(basename "$d")"
  done | head -n 1
}

# Starts the VM (its disk made first if it has none). Prints ok or a reason. A
# verifier slot is only ever started fresh for a lease: the one running is
# this lease's start (the same token, as a later request naming it again
# says), or it is refused, never reused for another lease.
vm_start() { # KIND NAME CPUS MEMORY-MIB DISK-GIB [TOKEN]
  local kind=$1 name=$2 cpus=$3 mem=$4 disk=$5 token=${6:-} d=$vm_dir/$2 why accel backing key
  [[ $cpus =~ ^[0-9]{1,2}$ ]] && [[ $mem =~ ^[0-9]{3,6}$ ]] && [[ $disk =~ ^[0-9]{1,4}$ ]] || { echo "the VM's resources are invalid"; return; }
  if [ "$kind" = verify ]; then
    [[ $token =~ ^[0-9a-f]{16,64}$ ]] || { echo "the verifier's token is invalid"; return; }
    if [ -n "$(vm_pid "$name")" ]; then
      [ "$(cat "$d/token" 2>/dev/null || true)" = "$token" ] && { vm_forward_ensure "$name"; echo ok; return; }
      echo "a previous verifier is still running"
      return
    fi
  fi
  if [ -n "$(vm_pid "$name")" ]; then
    # Running already: only as the size asked for (the service stops it before it asks for another).
    [ "$(cat "$d/size" 2>/dev/null || true)" = "$(printf '%s\t%s\t%s' "$cpus" "$mem" "$disk")" ] && { vm_forward_ensure "$name"; echo ok; return; }
    echo "it is running with another size"
    return
  fi
  command -v qemu-system-aarch64 > /dev/null 2>&1 || { echo "QEMU is not installed (qemu-system-aarch64)"; return; }
  accel=$(vm_accel) || { echo "this computer has no supported hypervisor"; return; }
  why=$(vm_image_ready)
  [ "$why" = ok ] || { echo "$why"; return; }
  backing=$(vm_backing)
  [ -f "$backing" ] || { echo "$backing"; return; }
  key="$backing $vm_image_digest"
  [ "$backing" = "$vm_dir/base.img" ] || key="$backing $(cat "$vm_dir/provisioned.sha256")"
  # The disk's size is part of what it was made as: asked for at another size, it is made again at that size.
  key="$key ${disk}G"
  why=$(vm_ensure_egress)
  [ "$why" = ok ] || { echo "$why"; return; }
  vm_prepare "$name"
  vm_write_access
  local -a extra_drive=()
  if [ -n "${vm_build_cache:-}" ]; then
    extra_drive=(-drive "if=virtio,format=qcow2,file=$vm_build_cache")
  elif [ "$kind" = verify ] && [ "${#token}" = 64 ]; then
    local store=$data_dir/dependencies/${token:0:32} base digest
    if [ -f "$store/current" ] && read -r base digest < "$store/current" &&
       [ "$base" = "$(cat "$vm_dir/provisioned.sha256")" ] &&
       [[ $digest =~ ^[a-f0-9]{64}$ ]] && [ ! -L "$store/$digest.qcow2" ]; then
      if [ -f "$store/$digest.qcow2" ] && [ "$(vm_sha "$store/$digest.qcow2")" = "$digest" ]; then
        extra_drive=(-drive "if=virtio,format=qcow2,readonly=on,file=$store/$digest.qcow2")
        echo "$name dependency store $digest" >> "$log_dir/vm-cache.log"
      else
        echo "$name rejected dependency store $digest (missing or corrupt)" >> "$log_dir/vm-cache.log"
      fi
    fi
  fi
  vm_write_seed "$name" "$token" || { echo "the VM's first-boot configuration could not be made"; return; }
  # A verifier always starts from the clean image; a development VM's disk is
  # made again when the image or its size changed (it holds nothing a run
  # needs: each step restores its workspace), so the size recorded is the
  # disk's own.
  [ "$kind" = verify ] && rm -f "$d/disk.qcow2"
  [ "$(cat "$d/backing" 2>/dev/null || true)" = "$key" ] || rm -f "$d/disk.qcow2"
  if [ ! -f "$d/disk.qcow2" ]; then
    qemu-img create -q -f qcow2 -b "$backing" -F qcow2 "$d/disk.qcow2.partial" "${disk}G" > /dev/null 2>&1 ||
      { rm -f "$d/disk.qcow2.partial"; echo "the VM's disk could not be made"; return; }
    mv "$d/disk.qcow2.partial" "$d/disk.qcow2"
    printf '%s\n' "$key" > "$d/backing"
  fi
  qemu-system-aarch64 -name "lockstep-$name" -machine virt -accel "$accel" -cpu host -smp "$cpus" -m "$mem" \
    -bios edk2-aarch64-code.fd -nodefaults -monitor none -display none \
    -serial "file:$d/serial.log" -drive "if=virtio,file=$d/disk.qcow2" \
    -drive "if=virtio,format=raw,readonly=on,file=$d/seed.iso" \
    ${extra_drive[@]+"${extra_drive[@]}"} \
    -netdev "user,id=n,restrict=on,ipv6=off,net=$vm_net,hostfwd=tcp:127.0.0.1:$(cat "$d/port")-:22" \
    -device virtio-net-pci,netdev=n -device virtio-balloon-pci,free-page-reporting=on \
    -daemonize -pidfile "$d/qemu.pid" > "$d/qemu.log" 2>&1 8>&- 9>&- ||
    { echo "QEMU did not start (see $d/qemu.log)"; return; }
  printf '%s\t%s\t%s\n' "$cpus" "$mem" "$disk" > "$d/size"
  if [ "$kind" = verify ]; then printf '%s\n' "$token" > "$d/token"; else rm -f "$d/token"; fi
  vm_forward_ensure "$name"
  echo ok
}

# The pid of the VM's forward (runtime/vm/forward), or nothing: only if that
# process is still the forward of this VM.
vm_forward_pid() { # NAME
  local p args
  p=$(head -n 1 "$vm_dir/$1/forward.pid" 2>/dev/null | tr -cd '0-9' || true)
  [ -n "$p" ] || return 0
  args=$(ps -ww -p "$p" -o args= 2>/dev/null || true)
  case "$args" in
    *"runtime/vm/forward $vm_dir/$1 $1 "*) echo "$p" ;;
  esac
}

# Starts the running VM's forward unless it runs: the VM's one way out, while its QEMU runs.
vm_forward_ensure() { # NAME
  local d=$vm_dir/$1 qemu
  [ -z "$(vm_forward_pid "$1")" ] || return 0
  qemu=$(vm_pid "$1")
  [ -n "$qemu" ] || return 0
  nohup bash "$root/runtime/vm/forward" "$d" "$1" "$qemu" "$vm_proxy_host:$vm_proxy_port" "$vm_egress_port" "$vm_forward_files" "$vm_dir/access" \
    >> "$d/forward.log" 2>&1 < /dev/null 8>&- 9>&- &
  printf '%s\n' "$!" > "$d/forward.pid"
}

# Whether every running VM has its forward.
vm_forwards_running() { # supervisor | probe
  local d name
  [ -d "$vm_dir" ] || return 0
  for d in "$vm_dir"/*/; do
    name=$(basename "$d")
    [ -n "$(vm_pid "$name")" ] || continue
    if [ "$1" = supervisor ]; then
      [ -n "$(vm_forward_pid "$name")" ] || return 1
    else
      perl -e 'alarm 10; exec @ARGV or die "cannot run ssh: $!\n"' \
        ssh -F /dev/null -i "$vm_dir/access/client" -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes \
        -o ConnectTimeout=5 -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$vm_dir/access/known_hosts" \
        -o HostKeyAlias="$name" -p "$(cat "$d/port")" lockstep@127.0.0.1 python3 -I - 0 \
        < "$root/runtime/vm/probe-forward" || return 1
    fi
  done
}

# Ends the VM's forward (and its ssh) if it runs.
vm_forward_stop() { # NAME
  local p
  p=$(vm_forward_pid "$1")
  [ -n "$p" ] || return 0
  pkill -P "$p" 2>/dev/null || true
  kill "$p" 2>/dev/null || true
}

# What Lockstep's VMs use of this computer, measured now, in vms.usage (the
# service shows it beside what it reserved): "host TAB cpus TAB memory-mib TAB
# free-disk-gib", then for each running VM "vm TAB name TAB cpus TAB
# memory-mib TAB disk-gib TAB resident-kib TAB cpu-percent TAB disk-used-kib"
# (its reservation, then its QEMU process's resident memory and CPU, and what
# its disk holds). A value that could not be measured is "-".
measure_vms() {
  local usage cpus mem free d name pid size rss cpu used
  [ -d "$vm_dir" ] || return 0
  usage=$(mktemp "$state_dir/vms.usage.XXXXXX")
  case $(uname -s) in
    Darwin)
      cpus=$(sysctl -n hw.ncpu 2>/dev/null || echo -)
      mem=$(sysctl -n hw.memsize 2>/dev/null || echo -)
      [ "$mem" = - ] || mem=$((mem / 1048576))
      ;;
    *)
      cpus=$(nproc 2>/dev/null || echo -)
      mem=$(awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo 2>/dev/null || echo -)
      ;;
  esac
  free=$(df -Pk "$vm_dir" 2>/dev/null | awk 'NR == 2 {print int($4 / 1048576)}' || true)
  printf 'host\t%s\t%s\t%s\n' "${cpus:--}" "${mem:--}" "${free:--}" > "$usage"
  for d in "$vm_dir"/*/; do
    name=$(basename "$d")
    pid=$(vm_pid "$name")
    [ -n "$pid" ] || continue
    size=$(cat "$d/size" 2>/dev/null || printf -- '-\t-\t-')
    # The VM may end while it is measured: that is an unknown value, never a failed look.
    rss=$(ps -o rss= -p "$pid" 2>/dev/null | tr -d ' ' || true)
    cpu=$(ps -o %cpu= -p "$pid" 2>/dev/null | tr -d ' ' || true)
    used=$(du -k "$d/disk.qcow2" 2>/dev/null | cut -f 1 || true)
    printf 'vm\t%s\t%s\t%s\t%s\t%s\n' "$name" "$size" "${rss:--}" "${cpu:--}" "${used:--}" >> "$usage"
  done
  chmod 644 "$usage"
  mv "$usage" "$state_dir/vms.usage"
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
  vm_forward_stop "$1"
  rm -f "$d/qemu.pid" "$d/token" "$d/forward.pid"
  if [ -f "$d/kind" ] && [ "$(cat "$d/kind")" = verify ]; then
    rm -f "$d/disk.qcow2"
  fi
  echo ok
}

# Decides the current VM request: every VM named is started, every other stopped.
apply_vms() {
  local desired=$state_dir/vms.desired snapshot status request kind name cpus mem disk token why d stuck=""
  local -a wanted=() confirm=()
  snapshot=$(mktemp "$state_dir/vms.snapshot.XXXXXX")
  status=$(mktemp "$state_dir/vms.status.XXXXXX")
  cp "$desired" "$snapshot"
  request=$(request_of "$snapshot")
  vm_prepare_access
  printf 'request\t%s\n' "$request" > "$status"
  # Every VM not wanted is stopped first, so a verifier's new start never meets the old one.
  while IFS="$tab" read -r kind name _; do
    case "$kind:$name" in
      dev:dev-[0-9a-f]* | verify:verify-[0-9]) wanted+=("$name") ;;
      stop:dev-[0-9a-f]* | stop:verify-[0-9])
        [[ $name =~ ^[a-z0-9-]{1,48}$ ]] && confirm+=("$name")
        ;;
    esac
  done < <(sed 1d "$snapshot")
  for d in "$vm_dir"/*/; do
    name=$(basename "$d")
    case "$name" in
      dev-[0-9a-f]* | verify-[0-9]) ;;
      *) continue ;;
    esac
    case " ${wanted[*]-} " in
      *" $name "*) ;;
      *)
        # A VM without a PID file is not running: its file goes only once its QEMU is confirmed gone.
        why=ok
        [ -f "$d/qemu.pid" ] && why=$(vm_stop "$name")
        if [ "$why" = ok ]; then
          printf 'vm\t%s\tstopped\n' "$name" >> "$status"
        else
          printf 'vm\t%s\tstop-failed\t%s\n' "$name" "$why" >> "$status"
          stuck="$stuck $name"
        fi
        ;;
    esac
  done
  # A VM the service asks about that was never made (no folder, so no QEMU of it) is not running.
  for name in ${confirm[@]+"${confirm[@]}"}; do
    case " ${wanted[*]-} " in
      *" $name "*) continue ;;
    esac
    [ -d "$vm_dir/$name" ] || printf 'vm\t%s\tstopped\n' "$name" >> "$status"
  done
  wanted=()
  while IFS="$tab" read -r kind name cpus mem disk token; do
    case "$kind:$name" in
      dev:dev-[0-9a-f]* | verify:verify-[0-9]) ;;
      *) continue ;;
    esac
    [[ $name =~ ^[a-z0-9-]{1,48}$ ]] || continue
    wanted+=("$name")
    mkdir -p "$vm_dir/$name"
    printf '%s\n' "$kind" > "$vm_dir/$name/kind"
    if [ -n "$stuck" ] && [ -z "$(vm_pid "$name")" ]; then
      why="no VM is started while another could not be stopped:$stuck"
    else
      why=$(vm_start "$kind" "$name" "$cpus" "$mem" "$disk" "$token")
    fi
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
