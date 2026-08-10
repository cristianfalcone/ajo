# ajo-server

`ajo-server` builds a compact Alpine Linux host image for Ajo Apps.
DigitalOcean is the only active modernization slice; the repository is still
pre-release.

Dated claims below carry the label they were recorded under. `[LIVE]` means
observed on real infrastructure on that date; a local build, a QEMU boot, or a
mock never borrows the word.

> [!CAUTION]
> The current image is not production-ready. It has been built, booted, and
> exercised end to end a handful of times, by one operator, in single-session
> canaries that were deleted afterwards. There is no durable signing identity,
> no host replacement path, and no host has ever outlived its session — so
> certificate *renewal* has never run unattended, and nothing has been
> reproduced by a second person.

## Support status

| Area | Current state |
| --- | --- |
| DigitalOcean | Active sealed local build, plus single-session live canaries deleted in the same session. No supported release channel or deployment yet. |
| AWS, Azure, GCP | Removed on 2026-07-27. They were frozen, untested, and violated two of this project's own tier-A rules; `git log` has them. |
| Alpine | 3.24.1 inputs are locked, independently verifiable, and consumed by the DigitalOcean build without network access. |
| Booting | `tests/smoke.sh` boots a built release under QEMU eight times per run. QEMU evidence is not live-provider evidence. |
| First boot | Implemented. The `ajo-first-boot` OpenRC service establishes host identity, Owner access, storage growth, the ingress vhost, and the metadata seal, and fails closed. `cloud-init` is not installed. |
| Public TLS | The image configures `acme-client` against Let's Encrypt **production**, baked at build time (one authority, no flag; the pin is contract-tested). First real issuance `[LIVE]` 2026-08-06: a certificate for the host's own name, verified by a strict client from outside. A successful *renewal* — attended or not — has never been observed. |
| Cloud operations | `packages/ajo-kit-server/deploy.sh` (deploy v1) puts one App on one reachable host and can replace a running one with a recorded way back. A typed on-host agent executes `start/stop/restart/remove/activate` for the admin panel. There is still no provision or image-upload command; `canary/` is this project's own test harness, not part of operating a host. |

## Current image

The DigitalOcean profile builds an x86_64 BIOS-bootable qcow2: a single GPT
partition named `root` holding ext4 on a 2 GiB virtual disk, booted by extlinux,
published bzip2-compressed. The guest is a 112-package closure grown from twenty
reviewed roots: BusyBox, OpenRC, `linux-virt`, OpenSSH **server only**, doas,
Podman, iptables, nginx, `acme-client`, `wget`, `ifupdown-ng`, `sfdisk`,
`partx`, `e2fsprogs-extra`, `syslinux`, and the base layout packages.

The root account is locked. One operator account, `ajo-ops` at UID/GID 1000, has
no usable password, `doas` to root, and the subuid/subgid ranges rootless Podman
needs. No SSH host key, no `machine-id`, and no authorized key is baked in; the
build fails closed if it finds any of them, or an unlocked password, or the SSH
client.

nginx ships with a default-deny only: an unknown `Host` or a direct-IP request
gets `444` on port 80 and a refused handshake on 443. The vhost that accepts is
rendered at first boot, because its name can only come from the metadata
service.

The host publishes its state as **projections** — TSV files with versioned
schemas under `/var/lib/ajo-state`, bind-mounted read-only into every App:
the first-boot record, what podman runs (with per-App RSS and CPU time
measured from `/proc`), what images arrived, and what each App's data tree
weighs. Writes travel the other way through one typed channel: an `ash`
agent supervised from boot reads one-line requests from a FIFO that only a
deploy can hand to a container, executes a closed verb set
(`start|stop|restart|remove|activate`) with strict patterns in front of
every argument, and publishes results as another projection. App containers
are started by exactly one launcher baked into the image, so the agent and
the deploy tool cannot drift into two security postures.

The image does not configure Cloudflare or the Ajo control plane, and it
carries no application.

```mermaid
flowchart LR
    conf["src/inputs.conf"] --> lockcmd["src/inputs.sh lock"]
    lockcmd --> lock["src/inputs.lock"]
    lockcmd --> cache[("verified input cache")]
    cli["src/build.sh digitalocean"] --> image["src/providers/digitalocean.sh"]
    lock --> image
    cache --> image
    image --> release["release directory"]
    release --> smoke["tests/smoke.sh in QEMU"]
```

## Pinned Alpine inputs

`src/inputs.conf` is the reviewed source for the shared Alpine 3.24.1 base and its
trust roots; `src/providers/digitalocean.conf` declares the twenty direct packages
of the DigitalOcean profile. `src/inputs.lock` is the pin list: the exact base
artifact, signed indexes, the complete package closure with per-file SHA-256s,
and the apk-tools v3 toolchain.

The cache is a plain mirror of the lock — files under their published names,
one directory per family (`release/`, `keys/`, `repositories/`, `packages/`).
Nothing is trusted for being in the cache: every file is verified against the
lock's checksum before every use.

From the dedicated disposable Alpine builder, create or refresh the lock (and
fill the cache) with network access:

```sh
doas mkdir -p /var/cache/ajo-inputs
doas ./src/inputs.sh lock digitalocean --cache /var/cache/ajo-inputs
```

The cache path must be absolute, canonical, different from `/`, owned by the
invoking root user, and not writable by group or world. The command accepts
only HTTPS provenance, verifies the reviewed release and APK trust roots,
signatures and checksums, and publishes the lock last. Changing the lock is a
reviewed supply-chain update.

Verify the committed lock entirely from that cache:

```sh
doas unshare -n ./src/inputs.sh verify --cache /var/cache/ajo-inputs
```

The network namespace is an external proof that no mirror is consulted.
`verify` also asks apk-tools to disable network access, reconstructs a clean
root, executes package scripts and triggers, and checks Alpine identity,
toolchain, and the exact installed inventory.

The image build uses the third subcommand,
`inputs.sh materialize digitalocean --cache DIR --root DIR`, which
reconstructs the pinned root directly into the mounted image. `lock` is the
only subcommand that touches the network.

## Build

Use a dedicated disposable Alpine host with root access and every dependency
already installed: `qemu-img` and `qemu-nbd` with the `nbd` module loaded and
`max_part` configured, `sfdisk`, `partx`, `e2fsprogs` and `e2fsprogs-extra`,
GNU tar, `git`, `gpg`, and BusyBox at `/bin/busybox`. The build enumerates the
whole set in preflight and aborts naming what is missing. The cache must already
be populated by `inputs.sh lock`.

```sh
doas ./src/build.sh digitalocean
```

The build needs no network. `src/providers/digitalocean.sh` re-executes itself inside a
private mount and network namespace and refuses to continue if a route survives,
so the image is assembled from the verified input cache and nothing else. It
does not upload an image or contact DigitalOcean or Cloudflare.

`build.sh` also refuses to build from a dirty tree: source provenance comes from
Git, so each build iteration costs a commit.

The command publishes a release **directory** in the current directory, named
`ajo-digitalocean-` plus the first sixteen hex characters of a build identity
derived from the source commit, the module hashes, the lock, and the builder
environment. It contains:

```text
image.qcow2.bz2
manifest.tsv
inputs.lock
checksums.sha256
checksums.sha512
```

`manifest.tsv` reports `host_contract_ready true`, along with the source
provenance, deterministic UUIDs, root filesystem usage, package count, and a
GNU-tar tree digest of the finished root.

`build.sh` never installs or removes a package on your machine: its dependency
handling is preflight only, and it aborts naming what is missing. Provision the
toolchain yourself.

`digitalocean` is the only target. `aws`, `azure`, `gcp` and `all` are rejected,
and a test holds them rejected so they cannot return by accident.

## Running it in your own cloud

The domain is not configuration — it is data the host learns at first boot.
No file in this repository names `ajo.dev`, and a build contract keeps it
that way: the shipped image must not name a hostname. The name you give your
Droplet travels, through the provider's metadata, into `/etc/hostname`, the
nginx vhost's `server_name`, the certificate's subject, and the admin
panel's passkey relying party. One source, zero fields to edit.

So the whole third-party path is:

1. **Build** the release on your disposable Alpine builder (above), or take
   a release directory you trust.
2. **Upload** `image.qcow2.bz2` as a DigitalOcean custom image, in the
   region you will use. The image's own name in their panel is cosmetic.
3. **Create a Droplet** from it, and — this is the one decision that
   matters — name the Droplet **exactly the fully-qualified name you own**,
   e.g. `panel.example.com`, with your SSH key attached. 512 MB is enough
   to start.
4. **Point your DNS** at the Droplet's address: one A record, wherever you
   host your zone. Nothing here talks to your DNS provider for you.
5. Wait for first boot to publish `ready`, then read the host-key
   fingerprint it projected (`/var/lib/ajo-state/host.tsv`, over SSH as
   `ajo-ops`) and add the host to your `known_hosts` yourself — deploy
   refuses to trust a host key on your behalf, once, deliberately.
6. **Deploy the admin panel** (optional, it is an App like any other):
   `kit deploy` — or `deploy.sh` directly — with the `--ops` capability so
   its buttons can act. First boot of the App prints a single-use
   invitation URL to its container log; claim it in your browser at
   `https://your-name/claim/…` and register a passkey. `acme-client`
   will already have requested the certificate for your name on the
   host's daily schedule, or run `doas /usr/local/libexec/ajo/renew-cert`
   once over SSH to get it now.

`canary/` and `ai/` are this project's own session harness and working
notes. They are not part of that path.

## Read-only host measurement

`measure.sh` emits one deterministic text snapshot:

```sh
./src/measure.sh host
./src/measure.sh --help
```

Schema `ajo.metrics.host.v2` includes capture epoch, kernel and Alpine release,
uptime, logical CPU count, `MemTotal`, `MemAvailable`, sampled and skipped
process counts, approximate summed `VmRSS`, root filesystem totals, installed
APK package count, and OpenRC runlevel-link count. It gathers and validates the
complete snapshot before writing stdout.

The collector intentionally excludes hostnames, addresses, process identities
and arguments, environments, memory maps, boot IDs, cgroup paths, and secrets.
`MemAvailable` is an estimate; summed `VmRSS` can count shared pages more than
once; OpenRC links do not prove that services are running; package count does
not measure dependency or byte cost; and `df` does not expose reserved blocks
directly.

Invalid usage exits `2`. An operational or validation failure exits `1`, emits
one generic prefixed error, and leaves stdout empty. JSON and format aliases are
not supported.

## Local gate

Run the repository gate without root:

```sh
./tests/test.sh check
```

`check.sh`:

- scans publishable paths and content for common private keys and credentials;
- parses every publishable shell script with BusyBox `ash`;
- runs ShellCheck using the `dash` shell contract;
- runs every black-box contract suite in `tests/` — the gate itself, the CLI
  adapter, sealed inputs, the image build, release signing, host and guest
  measurement, the boot harness, the canary tooling, and deploy v0;
- checks staged and unstaged diffs for whitespace errors.

It enumerates with `git ls-files --cached --others`, so untracked work is
covered without committing first.

It accepts no arguments, never installs dependencies, and boots nothing.

## Boot smoke test

`tests/smoke.sh` is the only thing in this repository that boots an image. It
takes a release directory produced by `build.sh` and runs it under QEMU with
512 MiB and one vCPU against a local PHP metadata fixture:

```sh
./tests/smoke.sh ./ajo-digitalocean-0123456789abcdef
```

It boots eight times per run — clone A, clone B, clone A again, and five fault
clones — and needs KVM, `qemu-system-x86_64`, `php`, and an SSH client. It is
deliberately outside `check.sh`: there is nothing for it to boot until a release
exists.

What the three healthy boots must satisfy:

- OpenRC starts, the root filesystem checks clean, `eth0` obtains a DHCP lease,
  and the serial login prompt appears;
- first boot reports `ready`, and clone A and clone B report **different**
  `machine-id` and host-key fingerprints while clone A preserves its own across
  a reboot;
- clone A, whose container was enlarged before boot, grows its root filesystem
  exactly once and reports the verified no-op on reboot; unexpanded clone B
  reports the no-op immediately;
- the metadata route is sealed for the operator uid on **each** of them, the
  reboot included, after access is reported and never before.

The five fault boots each degrade with the expected reason, publish no
`access-ready` and no `host-ready`, leave the metadata route unsealed so the
next boot can retry, and never let OpenRC start sshd. Across all eight boots the
observed metadata request set must be exactly the three allowlisted leaves —
`id`, `hostname`, `public-keys` — and never user-data.

One boot is also held open over loopback, because a serial log cannot judge
everything: the Owner key from the metadata fixture logs in, root does not, the
server offers `publickey` and nothing else, an unknown `Host` and a direct-IP
request get no response line while the named one answers, `crond` is running
with the daily renewal hook, and the renewal wrapper **fails closed** against an
unreachable authority without reloading nginx.

That last case is the failure half only. A successful renewal — `acme-client`
exiting 0, nginx reloaded, the next certificate served — has no local proof and
remains a deferred gate.

This is QEMU evidence. It is not evidence that DigitalOcean boots the same
artifact.

## Deploy and canary tooling

`packages/ajo-kit-server/deploy.sh` is deploy v1. It copies one OCI archive to
a reachable host over SSH, loads it with `podman load` so the host trusts no
remote repository, retags every arriving version `localhost/<app>:v<epoch>` so
versions accumulate with names, and starts it through the image's one
launcher — loopback only, hardened flags, a pinned per-App log. Success is
the App answering, not the container starting. It can replace a running App
because there is a way back: what the running App uses is recorded — the
image id, which a moving tag cannot take — before anything stops, and a new
version that never answers is removed and the recorded one started again
while the deploy still reports failure. Success prunes to the newest three
versions; a container wearing someone else's naming is refused. It will not
accept an untrusted host key on your behalf.

```sh
sh packages/ajo-kit-server/deploy.sh <oci-archive> <ssh-key> <user@host> <app-name> [--ops]
```

`--ops` is the one optional flag: it bind-mounts the host agent's request
FIFO and the read-only logs tree into the App. The mount **is** the
capability — an App deployed without it has no path to the agent at all.
Only the admin panel should receive it.

The script is owned by `ajo-kit-server`, a workspace package that registers a
`kit deploy` command through ajo-kit's plugin discovery: it builds an App's
`Containerfile` with podman, saves the OCI archive, and hands it to the script
above. The repository is a pnpm workspace; `packages/admin` is the
administration App an `ajo-server` host runs as its first tenant. Neither
package takes part in building the HostImage.

`canary/` is the erase-and-prove half of a live session. `cleanup.sh` deletes
only resources whose IDs were written to a state file; there is no path from a
name, a tag, or "everything matching" to a delete. `verify.sh` is a separate
read-only pass, because a delete that silently did nothing is indistinguishable
from one that worked. `dns.sh` adds a single A record inside the one zone it
resolves for itself, and refuses any name outside it.

Nothing here creates a Droplet or uploads an image. The canary suite runs
against a fake `doctl` and the deploy suite against a fake `ssh` and `scp`, so
the local gate never touches an account or a host.

## Known release blockers

- The live evidence is thin: a handful of single-session canaries, one operator,
  each host deleted in the same session it was created. Nothing has run
  unattended, survived a day, or been reproduced on a second machine or by a
  second person.
- Certificate issuance against Let's Encrypt production ran for the first
  time on 2026-08-06 `[LIVE]`, once, and the host was deleted the same day.
  A successful renewal — the thing a durable host actually depends on — has
  never been observed anywhere; only the no-op and the fail-closed paths
  have been exercised.
- Recovery was drilled once, `[LIVE]` on 2026-07-26, through the provider's
  Recovery ISO: the rescue environment mounted the disk on its own, without
  being told anything about it, and root read the `0700`/`0600` paths the first
  boot wrote and found the private receipt intact. That drill
  had a healthy host and a network. Recovery of a degraded host, recovery with
  no network over the serial console alone, and repairing rather than reading
  are all unproven. The Recovery ISO is not in the provider API, so no test in a
  clone can exercise it; `tests/build.test.sh` guards only the ordinary disk
  layout the path depends on.
- Signing runs only inside the test harness, with an ephemeral identity minted
  per run. No release has been signed with a durable identity, and `build.sh`
  does not invoke the signing chain.
- The frozen AWS, Azure and GCP profiles were removed on 2026-07-27 rather than
  repaired. They baked reusable SSH host keys into every image, permitted root
  login by key, and fetched and executed metadata user-data as root while
  swallowing its failure — the first and second of the rules this project holds
  itself to. Nothing tested them and only `build.sh` reached them. Recover them
  from `git log` if a second profile ever needs the reference; it will more
  likely be written against the sealed builder, which they predate.
- Backup exists at its minimum: the admin's account database exports through
  SQLite's online backup API with a receipt earned on the copy, drilled
  `[LIVE]` including a boot on the restored file. App data has no backup
  path. Per-App rollback exists (`activate` to a named version); **host**
  replacement does not, and no command in this repository provisions a host
  or uploads an image.

A green smoke test proves what QEMU can show. It is not a live-provider
acceptance test.

## Repository map

| Path | Responsibility |
| --- | --- |
| `src/build.sh` | Provenance, dispatch, and the sealed build's environment |
| `src/providers/digitalocean.sh` | Sealed, network-isolated DigitalOcean image build, the guest first boot it installs, and fail-closed root inspection |
| `src/release.sh` | Offline signing, hash-chained trust bundle, and anti-rollback high-water mark |
| `src/inputs.conf`, `src/inputs.lock`, `src/inputs.sh` | Reviewed Alpine base, exact pin list, checksum-verified cache, materialization, and offline verification |
| `src/providers/digitalocean.conf` | The DigitalOcean profile's direct package roots |
| `check.sh` | Read-only secret, shell, contract-test, and whitespace gate |
| `src/measure.sh` | Read-only builder/host metrics |
| `tests/test.sh` | Thin local command adapter |
| `tests/smoke.sh` | QEMU boot harness: eight boots per run against a metadata fixture |
| `tests/guest-metrics.sh` | Single in-guest idle metrics snapshot |
| `tests/check.sh`, `tests/*.test.sh` | Black-box contract suites run by `check.sh`, one per subject |
| `tests/metadata/` | Local provider metadata fixtures |
| `packages/ajo-kit-server/` | The `kit deploy` plugin for ajo-kit Apps, and deploy v0 (`deploy.sh`): one App on one reachable host, over SSH |
| `packages/admin/` | The administration App for an `ajo-server` host, built with ajo-kit; runs as the first tenant |
| `canary/` | Delete recorded canary resources by ID, prove the account clean, add one DNS record |

## Modernization boundary

The project keeps a small first-party first boot instead of adding
`cloud-init`, Python, YAML, or a general initialization framework. That decision
is closed, and it now has a working implementation behind it rather than an
intention.

That is still not a compatibility claim. Importing and booting a custom Alpine
image with a non-`cloud-init` first boot has now worked across several live
sessions; DigitalOcean *supporting* it is a separate question, and the answer
is still not in their documentation.

Release still requires a durable signing identity, an unattended certificate
renewal actually observed, App-data backup, host replacement, and a host that
has survived longer than the session that created it.
