#!/bin/bash
# Update 10 experiment E-L guest probe (runs INSIDE the disposable guest via `limactl shell u10a bash -s`).
# Synthetic targets only: two host listeners started by the Implementer (127.0.0.1:18810, LAN 192.168.1.236:18811),
# the guest's own SSH forwarder on the host's loopback, and one public HTTPS site.
probe() { # LABEL HOST PORT
  if timeout 5 bash -c "exec 3<>/dev/tcp/$2/$3" 2>/dev/null; then
    echo "REACHED     $1 ($2:$3)"
  else
    echo "NOT-REACHED $1 ($2:$3) rc=$?"
  fi
}
echo "== identity"; id; uname -r
echo "== routes"; ip -4 route; ip -6 route
echo "== resolv"; grep -v '^#' /etc/resolv.conf
probe "host loopback via gateway"           192.168.5.2 18810
probe "host loopback via host.lima.internal" host.lima.internal 18810
probe "host LAN address listener"           192.168.1.236 18811
probe "own ssh forwarder on host loopback"  192.168.5.2 "$1"
probe "host LAN address, ssh forwarder port" 192.168.1.236 "$1"
probe "public HTTPS"                         example.com 443
echo "== public HTTPS fetch"; curl -s -o /dev/null -w '%{http_code}\n' --max-time 10 https://example.com
echo "== guest root can rewrite its own firewall (not a boundary)"; sudo nft list ruleset | head -n 3; sudo nft flush ruleset && echo "nft flush by guest root: ok"
