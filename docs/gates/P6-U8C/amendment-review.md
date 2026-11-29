# Update 8C amendment: independent review (F-U8C-1, F-U8C-2, §4)

There were two read-only reviews, by separate agents given the code and the requirements, not the implementer's
conclusions:
- the review of the first candidate;
- a re-review of the fixes.

Neither changed a file. Both ran `scripts/lib/check-qualification-lib` and their own adversarial probes from a
scratch directory.

## 1. Review

**Confirmed:**
- No file of the privileged package (`docs/gates/P6-U8B/package-manifest.md`) is modified.
- All 47 attended rows of the inventory, and post-reboot V10's 11, match what `check-d11-host` emits on a complete
  run with the lifecycle's arguments, in both directions.
- Every harness failure path writes a negative line rather than dropping one.
- `q_final` derives the attended disposition again.

**No HIGH finding.**

| # | Severity | Finding | Disposition |
|---|---|---|---|
| 1 | MEDIUM | Export selection lines were tab-separated. A file named `x<TAB>y` beside a symbolic link `x` made the selection read as `x`, and `cp -p` followed the link into the archive (an out-of-tree AWS credentials file in the probe). | **Fixed.** Names with control characters are excluded. Each file is checked again at the copy and copied with `cp -P -p`, and a copied link aborts the export. Test E3: the tab-named decoy and the AWS file are both kept out. |
| 2 | LOW | Once the owner removed the operational state, `find` failed and the export could never succeed. | **Fixed.** A missing state is ignored. Test E9. |
| 3 | LOW | Subcriteria were counted, not identified: 10 copies of one V18 line passed. Maxima were open, and the phase and class columns were not validated. | **Fixed.** An identical duplicate line is refused. Maximum = minimum on every deterministic row (V6b allows one more line, for `--lan6-address`). Always-recorded MEASURED rows are required. Phase and class are validated. Tests D8 and D10. |
| 4 | LOW | Owner host data was exported: the host's netstat table and `sudo -l`. | **Fixed.** Both are excluded by name (`*netstat*`, `sudo-l`). The pf snapshots stay, because they are the security state under qualification. Test E2. |
| 5 | LOW | There was no lock between export, resume and start. | **Fixed.** `resume` and `export` take `start`'s `.lock`. |
| 6 | LOW | Nothing tested `u8c-admission`'s disposable-capsule refusal. | **Fixed.** Tests A1–A3: a persistent capsule, a persistent verification capsule, and no record. |
| 7 | INFO | `q_final` used the record's copy of the attended verdict. | **Fixed.** The sealed `d11/verdict.txt` line must equal it. Test F3. |
| 7 | INFO | Several checks only grep for a line in `d6-sec-qualify`; `start` and `resume` have no behavioural coverage. | **Recorded.** Exercising them needs the real host (sudo, pf, capsules). Their decisions live in the library, which is tested behaviourally. |
| 7 | INFO | Hashes of excluded files remain in the exported `SHA256SUMS`. | **Recorded.** A hash of a random key reveals nothing. |
| 8 | INFO | Portability. | No problem found (bash 3.2, BSD and GNU tools). |

## 2. Re-review

**No HIGH or MEDIUM finding remains.** All seven fixes were verified correct.

**The exact counts, counted independently by hand from every success path of the harness:**
- every row matches, including the MEASURED rows now required exactly once;
- no success path writes the same line twice on this host's network;
- the lock cannot be left behind or deadlock `resume`'s own export.

| # | Severity | Finding | Disposition |
|---|---|---|---|
| 1 | LOW | V6 probes the LAN gateway beside the fixed 10.0.0.1, 172.16.0.1, 100.64.0.1 and 169.254.169.254. Where the gateway is one of those, two identical lines would make a genuine pass fail as duplicated. | **Fixed in `check-d11-host`** (not a package file). The gateway's line is named as the gateway's, so its text is distinct; the count stays 5. |
| 2 | LOW | `abandon` did not take the lock. | **Fixed.** |
| 3 | INFO | `start`'s lock refusal named only `start`. | **Fixed** (the wording). |
| 4 | INFO | A parent directory swapped for a link between selection and copy. | **Fixed.** The file's physical directory must be the one under the qualification directory that its path names. |
| 5 | INFO | Subcriteria are still told apart by text, not by tag. Once the operational state is removed, its key values can no longer be literal patterns. | **Recorded.** The harness writes and seals the results. After removal only the pattern scan applies, and the keys were never in the evidence. |

## 3. Open

Nothing of HIGH or MEDIUM severity. The recorded INFO items are above.
