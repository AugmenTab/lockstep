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
./lockstep start      # start Lockstep (if needed) and open it in the browser, already signed in
./lockstep open       # open another signed-in browser session
./lockstep diagnose   # say what Lockstep needs and what is wrong
./lockstep stop       # stop Lockstep; data is kept
./lockstep build      # rebuild the service from this checkout
./lockstep folders    # apply the project folders Lockstep asked for, once
./lockstep vm-image nodejs npm   # give the VMs more Ubuntu packages, beside Docker (stop first)
./lockstep vm-network # what the VMs may reach, and what they were refused
```

The VMs that do a project's work run the pinned Ubuntu 24.04 cloud image
(ARM64) with Docker's tools added (rootless Podman with its `docker` command
and `docker compose`: each role's containers run as that role's own account,
which cannot become root). Lockstep's default approach, and what the Engineers
are told, is to containerize the application: its toolchain is pinned in its
Dockerfile, and its builds and tests run in containers. It is a default, not a
rule: a project whose toolchain or target needs another way uses it. A
container's processes are a role's like any other: when a role's turn ends,
every process of its account ends, its containers' included (they run as the
account's subordinate ids), before the next turn or check starts.

A check that shows a behavior change runs containers only through a protected
runner: a script of the Contract's (the Implementer cannot change it) that
builds the tests' image from a protected file, or runs one pinned by digest,
and runs the named protected tests in it; images a protected file uses are
pinned by digest, so the test-first run and the verification use the same
toolchain. The Contract's rules about this read the commands' text, as a lint;
the Reviewer and the test-first and verification runs judge what actually runs.
A project's first container unit can be its toolchain: the Implementer fetches
the images and dependencies and records them pinned (the Planner cannot fetch,
so it never guesses a digest), and later units' Planners read the pins. Each
check gets a clean home and scratch space. Projects can reuse a separately
prepared, read-only [dependency store](docs/dependency-reuse.md) across
checks, Work Units and restarts. Changes a check makes to its copy disappear
before the next check. Engineers retain their own development caches.

The VMs reach the internet only through their egress boundary (a container,
`lockstep-reset-vm-egress`, on 127.0.0.1 only): HTTPS and plain HTTP to the
hosts in `.local/reset/vm-network.allow` (package registries and source hosts:
Docker Hub and other container registries, npm, PyPI, crates.io, Go, Maven,
Google's Maven and storage (Dart, Flutter, Android), RubyGems, GitHub, the
Ubuntu, Debian and Alpine archives). Every other address is refused, with a 403
that names the host. A name is resolved once and connected to only at a public
unicast address (by explicit ranges: an allowed name that resolves to this
computer, its network or any other private, local, reserved or documentation
address, or to an IPv6 transition form such as NAT64, 6to4 or Teredo, is
refused), so nothing on this computer or its network is reachable. Edit the file to allow more (one host per
line, `*.example.com` for its subdomains), or empty it for an offline policy
(every request refused); it applies when the next VM starts (an existing file
is not changed when Lockstep's defaults are). `./lockstep vm-network` lists
what was refused. The default list includes Hackage and its content host.

For projects with many registries, redirects or third-party distribution
hosts, a line containing `@public-https` in that file enables CONNECT to
public DNS names on port 443 for **all development and verification VMs**.
This permits connections to arbitrary public services, including uploads.
The proxy cannot inspect encrypted traffic or distinguish package downloads
from other requests. Use this mode only for trusted workloads. Remove the
line to return to the explicit host list. Plain HTTP stays limited to
listed hosts. Provider containers keep their separate, restricted policies.

A VM's way out is one SSH connection from this computer
(a remote forward, kept up while the VM runs): each of its connections is a
channel of it, so none starts a process here, and that connection's
descriptors bound a VM to about 40 at once. The boundary takes at most 128 in
all, a request head within 15 seconds, and ends a connection idle for 10
minutes or open for 2 hours (a deadline a stalled write does not extend);
beyond that a connection is refused at once, never queued on this computer. This controls
where the VMs connect, not what passes: a public service that is allowed (a
source host, say) can carry whatever its own protocol carries.

The first `start` prepares the VMs' image (several minutes, once). Before it
asks the model anything, a run checks that the project's VM has every program
its build and test commands start directly, and otherwise waits, naming what
is missing. `vm-image` makes the image again with the packages named added;
`vm-image --pinned` goes back to Docker's tools alone.

`start` prepares everything it needs on first use (the build image, the
service, its PostgreSQL via `scripts/db`), starts the service container, opens
`http://127.0.0.1:4380` (`LOCKSTEP_PORT` changes the port) with a one-time
link, and returns. Running `start` again while Lockstep runs only opens a new
signed-in window; it does not restart anything. Reaching the address is not
enough to use Lockstep: every session starts from such a link. Sessions can be
revoked from Settings.

When you create a project at a folder you choose, or adopt an existing
repository from any folder or drive, Lockstep asks for that folder. A small
background process that `start` leaves running (one per installation; `stop`
ends it, as does the service stopping) gives the service access to it:
read-write for a folder Lockstep creates a repository in, read-only for an
adopted repository. The service is restarted with the new folder; its data
and your sessions are kept. Folders are checked as they physically are, with
links followed and letter case ignored: Lockstep never sees your whole home
folder, a folder containing it, the system's folders, this checkout, the host
filesystem or the Docker socket, and two projects never share a folder or
nest. Every folder in a request is checked before any is created or shared.
New projects go in `~/Projects` unless you choose another folder, and that
default can be changed in Settings. A folder Docker cannot share is refused,
with Docker's reason, and can be tried again; a project set up in the wrong
folder can be moved to the right one in its configuration, and the old folder
is left as it was and no longer shared.

A folder stays bound to the directory it was authorized as (from the moment
the launcher finds it, even if Docker then refuses to share it): if a link in
its path later leads elsewhere, or another folder is put in its place, it is
refused until you save the project's configuration again; a folder that is
gone (a drive not connected) is reported and never created again in its
place. Likewise a project's repository is recognized by its Git directory on
the host: after each restart, a ready project whose folder now holds another
Git directory (even a clone with the same commits) is refused until you save
its configuration again, while an intact one stays ready.

A remote repository (public or private) is cloned by that same background
process, on this computer, with your own Git sign-in (your credential helper,
for example `gh auth login` or the keychain): Lockstep itself never sees or
keeps a credential. Each attempt (a Try again, or the service asking again
after a restart, is a new one) has its own exchange: the service asks in
`clones/ID.request` in its state directory, naming the folder's authorization,
withdraws the repository's earlier attempts first, and the launcher answers in
`clones/ID.status`. It clones only into a folder it shares with the service
read-write under that authorization, still the directory it was bound to
(checked before Git is run and again when the clone ends), into that
attempt's own `.lockstep-clone-ID`, over HTTPS, as a bare repository with no
hooks or submodules, within ten minutes (`logs/clones.log`). A withdrawn
attempt gets no answer and its clone is removed. Each attempt holds a lock
(`clones/ID.lock`) that its process and everything it starts (git and git's
helpers) inherit, so it is free only once all of them have ended. Only then
does the watcher settle the attempt. If it ended without answering (the
computer was shut down mid-clone), it is answered as interrupted. An answer it
gave stands until the service uses it. What it left is removed once the
service no longer asks for it, and only from inside the very directory it was
made in. If that directory is no longer at its path, nothing is touched, and
`logs/clones.log` says so. A stopped attempt never blocks the next one.

The service and the launcher agree on folders through two files in
`.local/reset/state` (`LOCKSTEP_DATA` moves `.local/reset`): the service
publishes `mounts.desired` (a numbered request id, then each folder with its
authorization), only from authorizations already committed to its database,
replacing it in one step; the launcher decides a copy of it
and answers in `mounts.status` for that request id. An answer to any other
request is ignored. Only one launcher command changes the installation at a
time (a kernel file lock): `start`, `open`, `folders`, `stop` and the
watcher's checks wait for each other.

## Database

PostgreSQL 17.11 runs in its own container, managed by `scripts/db`:

```sh
scripts/db up           # container lockstep-reset-postgres, volume lockstep-reset-pgdata, 127.0.0.1:5434
scripts/db status
scripts/db backup       # .local/reset/backups/<file>.dump with a .sha256
scripts/db restore F    # verifies F.sha256 first; stop Lockstep before restoring
scripts/db down         # data stays in the volume
```

The service creates and updates its own tables when it starts (Orville's
automatic migration). It refuses to start, changing nothing, when the
migration would drop a table, column, index or constraint or change a column's
type, and when the database holds the previous Lockstep's tables. The previous Lockstep's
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
