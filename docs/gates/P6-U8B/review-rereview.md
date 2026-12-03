# Update 8B — re-review of the corrections

Date: 2026-11-28. An independent, read-only reviewer was given the earlier findings and the corrected files. It ran
these checks, each with 0 failures:
- `check-d6-sec-update8b-install` (43)
- `check-host-boundary-effective-u8b`
- `check-d11-lib`
- `check-bounded`
- `check-r5-admission`

**Result: no HIGH finding remains.** S1 and S2 are verified fixed. The reviewer confirmed:
- `flags A/A` on the reply rule passes SYN-ACK and every later segment, but never a connection's first SYN, and an
  unprivileged uid-401 process cannot send ACK-only segments outside a connection;
- the installer's `{ … }` wrapping is correct;
- every file the installer executes or installs comes from the stage;
- root writes only into `/var/db/lockstep-update8b`.

| # | Sev | Finding | Disposition |
|---|---|---|---|
| 1 | MEDIUM | A signal during the first daemon bootout reported "nothing changed" without reverting, and left the marker. | **Fixed.** `changed=yes` is set before the bootout; a stop that changed nothing removes the marker. |
| 2 | LOW | Early refusals published no evidence (`work_root` was 0700 to the owner). | **Fixed.** `publish` makes the work directory traversable. The backups and the stage stay 0700. |
| 3 | MEDIUM | V8b (and V19) passed on `error`/`timeout`. "Nothing received" was hollow: the probe sent no data. | **Fixed.** A new `delivery_probe` sends the probe's nonce and reads eth0's TX counter around the attempt. It passes only if packets left the guest, the live listener never saw the nonce, and the connection was not open; otherwise INCONCLUSIVE or FAIL. |
| 4 | LOW | A V19 timeout had no evidence that the packet left the guest. | **Fixed** with #3 (eth0 TX delta). |
| 5 | LOW | An `unreachable` LAN denial needs no counters. | Kept as is. "Cannot reach" is the claim; V1c alone needs pf's decision, and V1c is gated on the counters. |
| 6 | LOW | Root's git read the owner's git configuration. | **Fixed.** `env -i HOME=/var/empty GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null`, run from `/`. |
| 7 | LOW | Root copied the owner's record after checking it (a symlink swap was possible). | **Fixed.** The record is read once, as the owner, into the root-only run directory; that copy is checked and backed up. |
| 8 | INFO | The running installer is the tree copy read at exec time. | Inherent to the trust root (the owner's account). Documented. |
| 9 | LOW | A helper killed with SIGKILL left its announcement behind. | **Fixed.** The attestation also requires that the helper's lock names a running `control-helper`. Test: `check-capsule-boundary` D9. |
| 10 | INFO | Rule 1 reaches any listener on the range, including a later owner process. | Named in the decision packet (residual 1). |
| 11–14 | INFO | `flags A/A` soundness; the wrapping; no bash errors; the fixture is consistent. | Confirmed. B16 could be strengthened with a planted stale announcement (cosmetic, open). |

**Still open by decision:**
- R5-1 (the Supervisor in the container), reported;
- S5 (the attestation does not refuse an lo0 `rdr`; installing one needs root);
- H5 (counter attribution by an idle window, not pflog);
- H9's V14 (ICMP is an accepted residual).
