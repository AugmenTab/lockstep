#!/usr/bin/env bash
# Optional QEMU test against a prepared installation. Uses a temporary
# verifier, never a project checkout or a live verifier slot.
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd -P)
data_dir=${LOCKSTEP_DATA:-$root/.local/reset}
project=$(printf %s "$1" | tr -d '-')
[[ $project =~ ^[0-9a-f]{32}$ ]]
instance=cache-test-$$
provider_image=lockstep-provider:r5
LOCKSTEP_VM_FIRST_PORT=${LOCKSTEP_CACHE_TEST_PORT:-48740}
. "$root/runtime/vm/vms.sh"
work=$(mktemp -d "$data_dir/cache-test.XXXXXXXX")
live=$vm_dir
vm_dir=$work/vm
log_dir=$work
state_dir=$work
name=verify-1
mkdir "$vm_dir"
cleanup() {
  if [ "$(vm_stop "$name")" = ok ]; then
    docker rm -f "$vm_egress" >/dev/null 2>&1 || true
    rm -rf "$work"
  fi
}
trap cleanup EXIT
for f in base.img provisioned.img provisioned.sha256 provisioned.packages; do
  cp -c "$live/$f" "$vm_dir/$f" || cp "$live/$f" "$vm_dir/$f"
done
vm_prepare_access
guest() {
  ssh -F /dev/null -i "$vm_dir/access/client" -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes -o ConnectTimeout=6 -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$vm_dir/access/known_hosts" -o HostKeyAlias="$name" -p "$(cat "$vm_dir/$name/port")" lockstep@127.0.0.1 "$@"
}
for pass in 1 2; do
  token=$project$(openssl rand -hex 16)
  result=$(vm_start verify "$name" 2 2048 16 "$token")
  [ "$result" = ok ] || { echo "$result" >&2; exit 1; }
  echo verify > "$vm_dir/$name/kind"
  for i in $(seq 1 65); do
    if vm_forwards_running probe 2>/dev/null; then break; fi
    sleep 2
  done
  guest 'sudo /opt/lockstep/guest-exec --restore --protect --workspace /work' </dev/null
  guest 'sudo -iu check podman images --no-trunc -aq' | sort > "$work/$pass.before"
  test -s "$work/$pass.before"
  guest 'sudo -iu check podman rmi -af >/dev/null && sudo -iu check touch /home/check/POISON'
  test -z "$(guest 'sudo -iu check podman images -aq')"
  guest 'sudo /opt/lockstep/guest-exec --clean --workspace /work && test ! -e /home/check/POISON'
  guest 'sudo -iu check podman images --no-trunc -aq' | sort > "$work/$pass.after"
  cmp "$work/1.before" "$work/$pass.before"
  cmp "$work/1.before" "$work/$pass.after"
  [ "$(vm_stop "$name")" = ok ]
done
echo "Verified clean container storage across check and lease boundaries."
