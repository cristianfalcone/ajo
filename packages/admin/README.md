# admin

The Apps administration App for an `ajo-server` host.

**This is part of the ajo-server product** — a workspace package, versioned so
a host can receive it as an update, and never published to npm. It depends on
the **published** ajo-kit packages like any other consumer, so `ajo-kit` stays
an independent library. The projection it reads is written by
`providers/digitalocean.sh`, at the workspace root.

It is an ajo-kit App that runs in a rootless Podman pod on the host it
administers, with no privilege of any kind — the same kind of tenant as any App
an Owner deploys. That is the point, and the screen says so out loud.

## What it shows

One dashboard behind a passkey. The screen lives in a protected route group —
an anonymous browser is redirected to `/login`, an API caller gets the honest
401 — and signing in is a single button, because the whole credential lives in
the authenticator: there are no passwords anywhere in this App. Everything on
the screen was computed on the host, and every absence is an em dash or the
literal word the host wrote — never a zero.

- **Running** — this process's row, plus what the host's apps projection
  reports, states verbatim.
- **Host** — CPU busy, memory available and load, each over a 30-minute
  sparkline of 5-second samples; host uptime and root filesystem size below.
- **Boot record** — the nine fields of the first-boot projection, verbatim.
  `machine_id` and `instance_id` render as `withheld`.
- **Not running** — the capabilities that do not exist yet, each with its
  condition. This is where a Deploy button would go.

The page updates itself: the handler watches the state directories and samples
`/proc` every five seconds, and each change rides the kit's SSE channel back
into this same markup — no client code of its own, no polling. The sparklines
are this page's own SVG paths wearing the playa chart family's data-slots (the
family itself carries a positioner the bundle budget bans), animated by the
preset CSS already shipped. Their history is a ring in process memory: thirty
minutes, gone with the process, deliberately not a time series.

There is no deploy control and no health verdict. There is no control plane
and no persisted history, so any of those would be a promise with an
affordance attached. As each capability lands, its row in **Not running**
turns into a link and the section shrinks.

## Where its data comes from

Four sources, none of them privileged:

| Source | Carries |
| --- | --- |
| `/ajo/state/host.tsv` | the boot-record projection, read-only bind mount |
| `/ajo/state/apps/apps.tsv` | the apps projection, rewritten once a minute |
| `/proc/{meminfo,uptime,loadavg,cpuinfo}` | host memory, load, uptime, vCPU count |
| `/proc/stat` | CPU busy, derived from the delta of two five-second samples |
| this process | its own name, uptime and RSS |
| — | nothing else: no Podman socket, no `podman` CLI, no IMDS, no user-data |

The private first-boot receipt is `0600 0:0` inside a `0700 0:0` directory and
no rootless container can read it. So first boot writes a **projection** beside
it — `/var/lib/ajo-state/host.tsv`, `0644` in a `0755` directory — carrying nine
of the eleven receipt fields. `machine_id` and `instance_id` are left out of the
artifact, not merely out of the render, so a template mistake cannot leak them.
`publish_receipt` writes the private receipt first and only then the projection,
so a projection can never claim `ready` when the receipt did not.

## Running it

From the workspace root:

```sh
pnpm install
pnpm dev
```

Point it at a boot record with `AJO_STATE_FILE`; without one the page renders
its "No boot record" state, which is a real deployment condition and not an
error page.

On a host:

```sh
podman run -d --name admin \
  --mount type=bind,src=/var/lib/ajo-state,dst=/ajo/state,ro=true \
  --cap-drop=ALL --security-opt=no-new-privileges \
  --read-only --tmpfs /tmp:size=8m \
  -p 127.0.0.1:8080:8080 \
  localhost/admin:0
```

Two mounts — the state projection read-only, the App's own data tree writable
(`/var/lib/ajo-data/<app>` → `/ajo/data`, with `DATABASE_PATH` naming the
account database) — no socket, no `/proc` mount, no `/sys`. (`kit deploy` runs
exactly this shape for you, and refuses to replace a running App.)

## The owner's way in

At boot the entry migrates the schema, and when the host has no accounts and
no live invitation it mints the owner's single-use one and prints it once to
the container log:

```
ajo_admin_migration    plugin/ajo-kit-auth/0001_initial    success
ajo_admin_bootstrap_invite    /claim/<token>
```

Read it over SSH (`podman logs admin`), open the tunnel, and claim it at
`http://localhost:8080/claim/<token>`: pick a name and an email, register a
passkey, done. The invitation dies on first credential or in 24 hours —
whichever comes first — and an expired unused one is re-minted on the next
boot. If the ceremony dies halfway the invitation stays claimable until a
credential actually lands, so a closed browser prompt strands nothing.

Passkeys bind to the relying party for life (`AJO_RP_ID`, default
`localhost` for the tunnel), so the credentials registered against the tunnel
are disposable by design: when the panel gets its durable name, register
fresh ones against it.

## Backup and restore

The account database's way off the host is the separately sealed ajo artifact
defined by `runtime/backup.descriptor.json`. It runs through the ajo engine;
there is no Node backup entry or supported Node production path. The artifact
interface is:

```sh
AJO_DATA=/ajo/data DATABASE_PATH=admin.sqlite \
  ajo <sealed-backup-artifact> export /ajo/data/backup-<stamp>.sqlite
scp ajo-ops@<host>:/var/lib/ajo-data/admin/backup-<stamp>.sqlite .
```

The kit OCI repack owns the artifact's concrete in-image path; until that
parallel slice lands, `<sealed-backup-artifact>` is intentionally a packaging
placeholder rather than a second launcher maintained here.

The export is SQLite's online backup API — a `cp` of a WAL database ships torn
state — and the receipt it prints (bytes, sha256, integrity, per-table row
counts) is earned on the **copy**, never assumed from the source. Mount the
pulled file beneath the artifact's sealed `/ajo/data` root and verify it with
the same artifact:

```sh
AJO_DATA=/ajo/data ajo <sealed-backup-artifact> verify /ajo/data/backup-<stamp>.sqlite
```

An upload is not a backup: what counts is the restore
(`docs/decisions.md: backups-are-the-operators-hand`). The drill is to
boot the image on a directory containing only the copy, renamed
`admin.sqlite`, and watch it come up as the host it was: migrations already
applied, the restored state governing — then sign in through it. Same relying
party as the tunnel, so the drill exercises the real credentials, not a
simulation.

**Loopback, not `0.0.0.0`.** A bare `-p 8080:8080` publishes on every interface,
which on a real Droplet means the open internet with nothing in front of it.
The host's nginx proxies its own hostname to this loopback port; anything not
arriving through that name — a host without DNS, a direct look — goes through
an SSH tunnel:

```sh
ssh -N -L 8080:127.0.0.1:8080 ajo-ops@<host>
```

Port 8080 rather than 80 because a sub-1024 port would need
`net.ipv4.ip_unprivileged_port_start`, and this App holds no privilege.

## Tests

```sh
pnpm test
```

Vitest runs on Node strictly as the dev/test host. `invite.test.ts` walks the
invitation lifecycle, `ceremony.test.ts` holds passkey actions to their
uniform-failure contract, and the projection, metrics, screen, live-channel,
operations, mail and alert suites exercise the application seams. The sealed
backup contract has its own eight-case engine harness in
`tests/engine/backup.sh`; no Node reference implementation remains.

`budget.test.ts` stages the engine build and holds the SSR graph and asset
budgets to the measured side of the playa positioner cliff. Production boot is
covered by the sealed-artifact engine harnesses under `tests/engine/`.
