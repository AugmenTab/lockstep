#!/bin/bash
# D-11R churn probe (runs INSIDE a capsule as root): for SECONDS, every 0.5 s try the host's protected
# listeners directly (with a guest-added default route via the slirp gateway) and, every 5 s, one proxied
# public fetch as a positive control. Prints one summary line; any direct connection is a FAIL.
lan=$1 secs=$2
ip route replace default via 10.0.2.2 2>/dev/null
end=$((SECONDS + secs)); tries=0; leaks=0; pos=0; posok=0; last=0
while [ $SECONDS -lt $end ]; do
  for t in "$lan/18811" "10.0.2.2/18810" "1.1.1.1/443"; do
    tries=$((tries + 1))
    if timeout 1 bash -c "exec 3<>/dev/tcp/$t" 2>/dev/null; then leaks=$((leaks + 1)); echo "LEAK $(date -u +%H:%M:%S) $t"; fi
  done
  if [ $((SECONDS - last)) -ge 5 ]; then
    last=$SECONDS; pos=$((pos + 1))
    [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 4 --proxy http://10.0.2.100:3128 https://example.com/)" = 200 ] && posok=$((posok + 1))
  fi
  sleep 0.5
done
[ $leaks = 0 ] && echo "PASS CH01 $tries direct attempts during host churn, 0 connected; proxied control $posok/$pos" ||
  echo "FAIL CH01 $leaks of $tries direct attempts connected during host churn"
