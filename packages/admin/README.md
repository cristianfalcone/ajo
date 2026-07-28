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

One screen, one route. Everything on it was computed on the host, and every
absence is an em dash or the literal word the host wrote — never a zero.

- **Running** — one row: the process serving the page. Its uptime and RSS.
- **Host** — memory available, load, uptime, root filesystem size.
- **Boot record** — the nine fields of the first-boot projection, verbatim.
  `machine_id` and `instance_id` render as `withheld`.
- **Not running** — nine capabilities that do not exist yet, each with its
  condition. This is where a Deploy button would go.

There is no deploy control, no chart, no auto-refresh, no health verdict. There
is no control plane, no time series, and the page is not hydrated, so any of
those would be a promise with an affordance attached. As each capability lands,
its row in **Not running** turns into a link and the section shrinks.

## Where its data comes from

Four sources, none of them privileged:

| Source | Carries |
| --- | --- |
| `/ajo/state/host.tsv` | the boot-record projection, read-only bind mount |
| `/proc/{meminfo,uptime,loadavg,cpuinfo}` | host memory, load, uptime, vCPU count |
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

One mount, no socket, no `/proc` mount, no `/sys`. (`kit deploy` runs exactly
this shape for you, and refuses to replace a running App.)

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

Five suites. `host.test.ts` and `apps.test.ts` hold the two projection parsers
to their contracts and fail closed on any drift in schema, field order or
value shape. `screen.test.ts` renders the page in every data state and asserts
what it refuses to say. `live.test.ts` proves the event channel: an atomic
rename into a watched state directory becomes an emit. `budget.test.ts` builds
the App and fails if a playa family carrying a positioner enters the SSR
graph — that is an 8.49x cliff — or if the built server imports a package
`runtime/package.json` does not declare, which would boot in dev and crash in
the container.
