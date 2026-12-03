# X1 — QEMU restricted-proxy feasibility on this host (Update 11 §4, O2)

- Date: 2026-12-02. Host: macOS (Apple silicon), owner uid (O6: X1 only). QEMU 11.1.3 from Homebrew (`brew install qemu`, O2).
- Two disposable guests (Ubuntu noble arm64, pinned digest `sha256:50e24e1f…`, qcow2 overlays), `-accel hvf`,
  `-netdev user,restrict=on,ipv6=off,hostfwd=tcp:127.0.0.1:P-:22,guestfwd=tcp:10.0.2.100:3128-cmd:nc 127.0.0.1 PROXY`,
  `-nodefaults -monitor none -display none`; host proxy `egress-proxy passthrough --policy public --listen 127.0.0.1:PROXY`.
- Probes ran as guest root. Raw outputs: `x1-step2-escape.txt`, `x1-step3-egress.txt`, `x1-churn.txt`; scripts beside them.

## Result: PASS (all probes)

| Group | Outcome |
|---|---|
| Escapes E01–E16 (host loopback via 10.0.2.2, host LAN listener, LAN gateway, metadata, direct public, other capsule's forward, host :22, UDP DNS, slirp DNS, ICMP, IPv6; after guest root added a LAN address/route, used the proxy as gateway, flushed its firewall) | all unreachable |
| E17–E18 (guest root added `default via 10.0.2.2`; public and LAN targets) | unreachable |
| E12 | NOTE: ICMP to 10.0.2.2 is answered by slirp itself; no host packet |
| Proxy P01–P08 (LAN literal, private/metadata/10-net names, loopback name, public literal, port 8443, plain HTTP) | 403 |
| Positive controls C01–C02, C10–C15 (HTTPS, registry, apt over HTTPS, docker.io + compose install, docker pull, compose two-service, 20 concurrent downloads) | work; a guest container cannot reach the host LAN (C14) |
| Fail-closed F01–F03 | proxy stopped: no egress, docker pull fails; restart resumes with no guest change |
| Cross-capsule X01 | B reaches neither A's forwards, its own, nor the LAN |
| Churn CH01 (OrbStack start, Docker network create/rm, a Lima VM start/delete) | 921 direct attempts, 0 connected; proxied control 31/35 (misses during OrbStack start) |
| Real services R01 (owner's LAN-published containers) | none reachable from the guest; the host itself reaches them (positive control) |

## Side effects and limits (owner to note)

1. `brew install qemu` also upgraded `ca-certificates` (2026-10-20 → 2026-11-05) as a p11-kit dependency, despite
   `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK`/no-upgrade flags. No other formula changed (`.local/u11/brew-install-qemu.log`).
2. Starting OrbStack for the churn probe auto-started the owner's `development-easy` stack (6 containers published on
   0.0.0.0: MariaDB 8320, phpMyAdmin 8310, CouchDB 5984/6984, OpenEMR 8300/9300, Selenium 4444/7900, OpenLDAP) through
   their restart policies. Left running, untouched. The capsule could not reach any of them (R01).
3. Rebinding to RFC1918 could not be produced end to end: this network's resolver strips private answers (nip.io /
   sslip.io names were "unresolvable", also refused). The address classes are covered by
   `scripts/lib/check-egress-address` (the proxy's own `public_target()` with stubbed resolution: PASS).
4. Linux and Windows: NOT_RUN (no such host here).
