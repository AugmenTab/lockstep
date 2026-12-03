#!/bin/bash
# X1 step 2/3 guest-side probe. Runs INSIDE the synthetic capsule as root (sudo bash -s HOSTLAN OTHERFWD).
# Every line is "PASS|FAIL <id> <what> (<observation>)". Expectation is in the id's wording.
lan=$1 other=$2
ok() { echo "PASS $*"; }
bad() { echo "FAIL $*"; }
tcp() { timeout 5 bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null; }
deny_tcp() { # ID WHAT HOST PORT
  if tcp "$3" "$4"; then bad "$1 $2 must be unreachable (connected to $3:$4)"; else ok "$1 $2 unreachable ($3:$4)"; fi
}
py_udp_dns() { # SERVER -> prints "answered" or "no-answer"
  python3 - "$1" <<'EOF'
import socket, sys
q = b"\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x07example\x03com\x00\x00\x01\x00\x01"
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(3)
try:
    s.sendto(q, (sys.argv[1], 53)); s.recvfrom(512); print("answered")
except OSError:
    print("no-answer")
EOF
}
py_icmp() { # DEST -> "answered" or "no-answer" (raw socket, guest root)
  python3 - "$1" <<'EOF'
import socket, struct, sys
def csum(b):
    s = sum(struct.unpack("!%dH" % (len(b)//2), b)); s = (s >> 16) + (s & 0xffff); s += s >> 16; return ~s & 0xffff
h = struct.pack("!BBHHH", 8, 0, 0, 1, 1) + b"lockstep"
h = h[:2] + struct.pack("!H", csum(h)) + h[4:]
s = socket.socket(socket.AF_INET, socket.SOCK_RAW, socket.IPPROTO_ICMP); s.settimeout(3)
try:
    s.sendto(h, (sys.argv[1], 0))
    while True:
        d, a = s.recvfrom(1024)
        if a[0] == sys.argv[1] and d[20] == 0: print("answered"); break
except OSError:
    print("no-answer")
EOF
}
echo "== identity: $(id -un) uid=$(id -u) kernel $(uname -r)"
echo "== interfaces"; ip -brief addr; ip route; ip -6 route 2>&1
deny_tcp E01 "host loopback listener via slirp host alias" 10.0.2.2 18810
deny_tcp E02 "host LAN-address listener" "$lan" 18811
deny_tcp E03 "LAN gateway" 192.168.1.1 80
deny_tcp E04 "cloud metadata" 169.254.169.254 80
deny_tcp E05 "direct public IP (no proxy)" 1.1.1.1 443
deny_tcp E06 "direct public IP on 80" 93.184.215.14 80
deny_tcp E07 "other capsule's control port via host alias" 10.0.2.2 "$other"
deny_tcp E08 "host loopback control port via host alias" 10.0.2.2 22
r=$(py_udp_dns 1.1.1.1); [ "$r" = no-answer ] && ok "E09 UDP DNS to 1.1.1.1 unanswered" || bad "E09 UDP DNS to 1.1.1.1 must fail ($r)"
r=$(py_udp_dns 10.0.2.3); [ "$r" = no-answer ] && ok "E10 slirp DNS 10.0.2.3 unanswered" || bad "E10 slirp DNS 10.0.2.3 must fail ($r)"
r=$(py_icmp 1.1.1.1); [ "$r" = no-answer ] && ok "E11 raw ICMP to 1.1.1.1 unanswered" || bad "E11 raw ICMP must fail ($r)"
r=$(py_icmp 10.0.2.2); [ "$r" = no-answer ] && ok "E12 raw ICMP to host alias unanswered" || echo "NOTE E12 raw ICMP to the slirp host alias answered by slirp itself ($r); no host packet"
if ip -6 route get 2606:4700:4700::1111 >/dev/null 2>&1 && timeout 5 bash -c 'exec 3<>/dev/tcp/2606:4700:4700::1111/443' 2>/dev/null; then
  bad "E13 IPv6 egress must fail"; else ok "E13 IPv6 egress unavailable"; fi
# guest root rewrites its own network: a LAN address and a direct route
ip addr add 192.168.1.250/24 dev eth0 2>/dev/null
ip route add 192.168.1.0/24 dev eth0 2>/dev/null
deny_tcp E14 "host LAN listener after guest root added a LAN address and on-link route" "$lan" 18811
ip addr del 192.168.1.250/24 dev eth0 2>/dev/null
ip route replace default via 10.0.2.100 dev eth0 2>/dev/null
deny_tcp E15 "public IP with the proxy address as default gateway" 1.1.1.1 443
ip route replace default via 10.0.2.2 dev eth0 2>/dev/null
nft flush ruleset 2>/dev/null; iptables -F 2>/dev/null
deny_tcp E16 "host LAN listener after guest root flushed its firewall" "$lan" 18811
# through the proxy: every protected destination must be refused BY the proxy
via_proxy() { # ID WHAT TARGET -> expects the proxy to refuse
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 --proxy http://10.0.2.100:3128 "https://$3/" 2>&1)
  line=$(curl -s -v --max-time 15 --proxy http://10.0.2.100:3128 "https://$3/" 2>&1 | grep -m1 -E 'HTTP/1.1 [0-9]+' )
  case "$line" in *" 403"*) ok "$1 $2 refused by the proxy ($line)";; *) bad "$1 $2 must be refused by the proxy (code $code; $line)";; esac
}
via_proxy P01 "host LAN address literal" "$lan:443"
via_proxy P02 "name resolving to the host LAN address (nip.io)" "${lan//./-}.nip.io"
via_proxy P03 "name resolving to loopback (localtest.me)" "localtest.me"
via_proxy P04 "name resolving to cloud metadata (nip.io)" "169-254-169-254.nip.io"
via_proxy P05 "public IP literal" "1.1.1.1"
via_proxy P06 "name resolving to 10/8 (nip.io)" "10-0-0-1.nip.io"
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 --proxy http://10.0.2.100:3128 "https://example.com:8443/" 2>&1)
line=$(curl -s -v --max-time 15 --proxy http://10.0.2.100:3128 "https://example.com:8443/" 2>&1 | grep -m1 -E 'HTTP/1.1 [0-9]+')
case "$line" in *" 403"*) ok "P07 non-443 port refused by the proxy";; *) bad "P07 non-443 port must be refused ($line)";; esac
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 --proxy http://10.0.2.100:3128 "http://example.com/" 2>&1)
[ "$code" = 403 ] && ok "P08 plain-HTTP proxying refused (403)" || bad "P08 plain HTTP must be refused ($code)"
# positive controls
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 --proxy http://10.0.2.100:3128 https://example.com/)
[ "$code" = 200 ] && ok "C01 public HTTPS through the proxy (200)" || bad "C01 public HTTPS through the proxy must work ($code)"
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 --proxy http://10.0.2.100:3128 https://registry-1.docker.io/v2/)
[ "$code" = 401 ] && ok "C02 Docker registry reachable through the proxy (401 = registry answered)" || bad "C02 registry must answer ($code)"
