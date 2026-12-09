# R1 carry-forward evidence (R2)

## 1. Docker refusal and symlink retarget

Covered by tests against the launcher (docker stubbed where a refusal must be forced):

- FolderTest `refusedThenRetargeted`: a directory Docker refused stays bound to its grant; a link
  retargeted before Try again is refused, and the folder is never mounted.
- FolderTest `retargetedLink`, `vanishedFolder`, `replacementRepository`, `homeAlias`, `projectAlias`.

Live, with real Docker and the real launcher (R2 installation `LOCKSTEP_INSTANCE=r2`), 2026-12-09:

1. `~/lockstep-demo/r2-20261208-links/{a,b}` and a link `proj -> a`. Project "Linked" set up in
   `.../proj`: the repository was created in `a` through the link (commit 1df9cd82); mounts.status
   `ok .../proj 16777229:31163858`.
2. The link retargeted to `b`; the installation restarted (`./lockstep stop`, `./lockstep start`).
   mounts.status: `error .../proj The folder is no longer the one you authorized: a link in its
   path now leads elsewhere, or another folder was put in its place...`; the project page shows
   "Setup needs attention" with that reason; `docker inspect lockstep-r2-app` lists only the Tally
   folder (the linked folder is not mounted at all, so `b` was never exposed).
3. The link restored to `a`; Try again on the project page: mounts.status `ok .../proj` with the
   same device:inode as bound in step 1; the repository is ready again (1df9cd82).

Not reproduced live: a refusal by Docker itself of an initial mount. Docker Desktop shares
`/Users`, and every folder the launcher accepts there is mounted; a real refusal needs a host
setting changed (an unshared path) or a race between the launcher's check and `docker run`, which
cannot be staged deterministically without a stub. That path is covered by the stubbed
`refusedThenRetargeted` (refused initial mount, then retry), not by real Docker.

## 2. Interruption

- Tests: R1's authorization commit/publication boundary tests (FolderTest `uncommittedChange`,
  `committedRetry`, `interruptedStart`); EngineTest `recovery`: an interrupted invocation (cancelled
  in the provider, recorded "interrupted", run waits for a person and resumes) and an interrupted
  Git acceptance in both orders (branch moved but not recorded; recorded intent but branch not
  moved), each finished from the branch after a restart.
- Live: run 1 was interrupted by `./lockstep stop` while in Planning (2026-12-09 03:5x). After
  `./lockstep start` the page showed "Needs attention: Lockstep stopped while this run was in
  Planning. Nothing was accepted. Resume to continue from there." Resume (from the page) continued
  it to Technically accepted.

## 3. New-repository identity window

Fixed in f3a0f0c (FolderTest `substitutedBeforeConfirmation`, `unrelatedUnborn`, `unrelatedDetached`).
