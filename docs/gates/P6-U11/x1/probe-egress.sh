#!/bin/bash
# X1 step 3 (positive controls through the proxy). Runs INSIDE the capsule as root.
set -u
. /etc/environment; export http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy
ok() { echo "PASS $*"; }
bad() { echo "FAIL $*"; }
if apt-get update -q > /tmp/apt-update.log 2>&1; then ok "C10 apt-get update over HTTPS through the proxy"; else bad "C10 apt-get update ($(tail -n 3 /tmp/apt-update.log | tr '\n' ' '))"; fi
if DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends docker.io docker-compose-v2 > /tmp/apt-install.log 2>&1; then
  ok "C11 apt-get install docker.io docker-compose-v2"; else bad "C11 apt install ($(tail -n 3 /tmp/apt-install.log | tr '\n' ' '))"; fi
systemctl daemon-reload; systemctl restart docker
for i in $(seq 1 60); do docker info > /dev/null 2>&1 && break; sleep 1; done
if docker pull -q busybox:1.37 > /tmp/pull.log 2>&1; then ok "C12 docker pull busybox through the proxy"; else bad "C12 docker pull ($(tail -n 2 /tmp/pull.log | tr '\n' ' '))"; fi
mkdir -p /tmp/compose && cat > /tmp/compose/compose.yaml <<'EOF'
services:
  web:
    image: busybox:1.37
    command: ["sh", "-c", "mkdir -p /w && echo lockstep-compose-ok > /w/index.html && httpd -f -p 8080 -h /w"]
  probe:
    image: busybox:1.37
    depends_on: [web]
    command: ["sh", "-c", "sleep 2; wget -q -O - http://web:8080/"]
EOF
out=$(cd /tmp/compose && timeout 120 docker compose up --abort-on-container-exit --exit-code-from probe 2>&1)
case "$out" in *lockstep-compose-ok*) ok "C13 docker compose: two services talk on the guest network";; *) bad "C13 compose ($(printf '%s' "$out" | tail -n 3 | tr '\n' ' '))";; esac
(cd /tmp/compose && docker compose down -q > /dev/null 2>&1)
# a container on the guest's Docker network cannot reach the host either
r=$(timeout 20 docker run --rm busybox:1.37 sh -c "nc -w 5 $1 18811 < /dev/null && echo CONNECTED || echo BLOCKED" 2>&1)
case "$r" in *BLOCKED*) ok "C14 guest container cannot reach the host LAN listener";; *) bad "C14 guest container reached the host LAN listener ($r)";; esac
# 20 concurrent HTTPS downloads through the proxy
n=0; for i in $(seq 1 20); do curl -s -o /dev/null -w '%{http_code}\n' --max-time 60 https://example.com/ > /tmp/conc.$i & done; wait
for i in $(seq 1 20); do [ "$(cat /tmp/conc.$i)" = 200 ] && n=$((n + 1)); done
[ "$n" = 20 ] && ok "C15 20 concurrent proxied downloads all 200" || bad "C15 concurrent downloads: $n/20 succeeded"
