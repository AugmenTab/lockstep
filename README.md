# Lockstep

Private. A local application for directing software Engineers through a
canonical Work Queue, built on a Launchpad-derived Haskell foundation
(WAI/Warp, Orb, Beeline, Brigid, Orville).

This branch line is the Product Reset. R1 provides the foundation: one launch
command, durable people and workspace records, server sessions, projects with
their repositories, and the Work Queue board. Engineering itself is not part of
R1 and shows as unavailable.

`docs/` holds the record of the earlier v2 phases (architecture, gates and
evidence). It describes the previous service, not this one. The capsule and QEMU
work under `scripts/capsule*` is kept for evaluation in R2 and is not wired to
the current application.

## Requirements

Docker only. GHC 9.10.3, Stack, fourmolu, hlint, Git and a headless Chromium
live in the dev container (`Dockerfile`). No Node, npm or CDN is involved: the
browser assets are files in `static/`, served by the executable
(`THIRD_PARTY_LICENSES.md`).

## Run

```sh
./lockstep start      # start Lockstep and open it in the browser, already signed in
./lockstep open       # open another signed-in browser session
./lockstep diagnose   # say what Lockstep needs and what is wrong
./lockstep stop       # stop Lockstep; data is kept
./lockstep build      # rebuild the service from this checkout
```

`start` builds the service on first use, starts its PostgreSQL (`scripts/db`)
and the service container, and opens `http://127.0.0.1:4380` (`LOCKSTEP_PORT`
changes the port) with a one-time link. Reaching the address is not enough to
use Lockstep: every session starts from such a link. Sessions can be revoked
from Settings.

`start` keeps running in its terminal. When you create a project at a folder you
choose, or adopt an existing repository from any folder or drive, Lockstep asks
for that folder and the launcher gives the service access to it: read-write for
a folder Lockstep creates a repository in, read-only for an adopted repository.
The service is restarted with the new folder; its data and your sessions are
kept. Lockstep never sees your whole home folder, the host filesystem or the
Docker socket. New projects go in `~/Projects` unless you choose another folder,
and that default can be changed in Settings. A folder Docker cannot share is
refused, with Docker's reason, and can be tried again.

## Database

PostgreSQL 17.11 runs in its own container, managed by `scripts/db`:

```sh
scripts/db up           # container lockstep-reset-postgres, volume lockstep-reset-pgdata, 127.0.0.1:5434
scripts/db status
scripts/db backup       # .local/reset/backups/<file>.dump with a .sha256
scripts/db restore F    # verifies F.sha256 first; stop Lockstep before restoring
scripts/db down         # data stays in the volume
```

The service creates and updates its own tables when it starts, and only ever
adds to them. It refuses to start against a database that holds the previous
Lockstep's tables, and leaves that database as it is. The previous Lockstep's
database (container `lockstep-postgres`, volume `lockstep-pgdata`) is not used.

## Verify

```sh
scripts/check                 # format, lint, build (-Werror, Henforcer), unit and property tests
scripts/check --integration   # also real PostgreSQL, Git and HTTP, and the browser smoke test
scripts/format                # format Haskell sources (via the dev image)
scripts/licenses              # dependency license inventory and policy check
```

Every step runs in the dev container. The integration suite gets a disposable
PostgreSQL on a private network. The browser smoke test drives headless
Chromium through `test/browser/cdp.py` (drag-and-drop, a refused move, keyboard
controls, both themes, a phone-sized window) and saves screenshots to
`.local/reset/screenshots`.

The first run builds the dev image and fills the `lockstep-stack-root` Docker
volume with dependencies, which takes a while. Later runs reuse both.

## Licensing

Lockstep has no chosen license and is not distributed. Launchpad-derived
portions are BSD-3-Clause (`LICENSE-LAUNCHPAD`). Third-party components are
listed in `THIRD_PARTY_LICENSES.md`.
