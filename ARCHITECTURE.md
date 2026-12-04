# Ajo Architecture

Ajo is a vertical web stack built as one small, auditable system from the Linux
host image to the browser DOM. The goal is to let a developer — or an AI coding
agent — build, ship, and operate many small full-stack web apps on a single
inexpensive KVM virtual machine without a managed platform in the middle.

This document is the architectural map of the monorepo: how the layers fit
together, which contracts hold across boundaries, what has been measured, and
where the deliberate limits are. Each area keeps its own API and operational
reference in its own documentation; this guide links to those owners rather
than duplicating them.

## Design principles

- **Small, cohesive layers.** Each layer has one job and an explicit boundary.
  Higher layers reuse lower layers through their public exports; lower layers
  never know about higher ones.
- **One way to do each thing.** One state model (`ajo` generators), one app
  layout (`ajo-kit` file routes), one production runtime (`ajo-engine`), one
  deployment path (`kit deploy`), and one host image (`server/`).
- **Cost as a design input.** Memory and disk overhead per app decide how many
  apps fit on a 1 GB machine. Every dependency, background process, and runtime
  surface has to earn its place.
- **Security at real boundaries, zero ceremony inside.** Validation lives where
  untrusted input, credentials, tenant boundaries, or recovery state enter.
  Internal callers trust validated invariants instead of repeating checks.
- **Measured claims and honest limits.** Footprint figures cite measured runs,
  and capabilities that are partial or intentionally out of scope are stated
  plainly.

## System overview

```mermaid
flowchart TB
  author(["Developer or AI agent"])

  subgraph app["Application layer (packages/)"]
    direction TB
    ajo["ajo: generator UI, DOM updates, SSR"]
    cloves["ajo-cloves: reusable UI behaviors"]
    ui["ajo-ui: unstyled accessible components"]
    playa["ajo-ui-playa: theme and design tokens (optional)"]
    kit["ajo-kit: file routes, loaders, actions, SSE, SQLite"]
    authmail["ajo-kit-auth & ajo-kit-mail: auth, sessions, passkeys, mail"]
    ajo --> cloves --> ui --> playa
    ajo --> kit
    kit --> authmail
  end

  artifact[["Sealed artifact: QuickJS-NG bytecode, manifest, and hashed assets"]]

  subgraph host["Host layer: Ajo Server HostImage (Alpine Linux, OpenRC)"]
    direction TB
    nginx["nginx: TLS (ACME), per-app vhosts, loopback proxy"]
    podman["Rootless Podman: one container per app, cgroups, disk quotas"]
    engine["ajo-engine: static QuickJS-NG process per app"]
    admin["Built-in admin app: apps, domains, secrets, tokens, logs"]
    bkp["Backup layer: host archives and separate bkp coordinator"]
    nginx --> podman --> engine
  end

  vm[("KVM virtual machine (local QEMU or DigitalOcean)")]

  author -- "pnpm create ajo / pnpm kit dev" --> app
  app -- "pnpm kit build (ajo-engine-compiler)" --> artifact
  artifact -- "pnpm kit deploy (SSH or HTTPS token)" --> host
  host --> vm
```

One host runs many isolated apps behind a single `nginx` ingress:

```mermaid
flowchart LR
  internet(["Users"])

  subgraph vps["Single 1 GB KVM host"]
    nginx["nginx :443"]
    nginx --> admin["host (port 8080): admin app (/ajo-admin cgroup)"]
    nginx --> app1["notes.host: production app (/ajo cgroup)"]
    nginx --> app2["shop.host: production app (/ajo cgroup)"]
    nginx --> staging["staging.shop.host: staging environment"]
    nginx --> preview["a1b2c3.shop.host: branch preview"]
  end

  internet --> nginx
  vps -- "Encrypted snapshots and deltas" --> remote[("Off-host backup target")]
```

## Layers and ownership

| Layer | Location | Owns | Does not own |
| --- | --- | --- | --- |
| UI core | [`packages/ajo`](packages/ajo/README.md) | Generator-based components, in-place DOM updates, SSR (`ajo/html`), context | Routing, data fetching, styling |
| UI behaviors | [`packages/ajo-cloves`](packages/ajo-cloves/README.md) | Composable stateful behaviors (focus, dismissal, controlled state, sensors) | Markup or visual styling |
| UI primitives | [`packages/ajo-ui`](packages/ajo-ui/README.md) | Unstyled, accessible component families built on `ajo-cloves` | Visual theme |
| Theme | [`packages/ajo-ui-playa`](packages/ajo-ui-playa/README.md) | Design tokens, fonts, UnoCSS preset, and styled components over `ajo-ui` | Core component behavior |
| App framework | [`packages/ajo-kit`](packages/ajo-kit/README.md) | File routes, server loaders, form actions, SSE live updates, SQLite/Kysely, Vite dev server, build staging | Hosting, OS operations |
| Auth & mail | [`packages/ajo-kit-auth`](packages/ajo-kit-auth/README.md), [`packages/ajo-kit-mail`](packages/ajo-kit-mail/README.md) | Sessions, CSRF, passkeys, scoped tokens, teams, invitations, validated outbound mail | Application-specific business policies |
| Starter | [`packages/create-ajo`](packages/create-ajo/README.md) | `pnpm create ajo <dir>` project scaffolding with auth, mail contract, and SQLite | Runtime or host management |
| Runtime & compiler | [`engine/`](engine/README.md), [`packages/ajo-engine`](packages/ajo-engine/README.md), [`packages/ajo-engine-compiler`](packages/ajo-engine-compiler/README.md) | Compiling and sealing Kit builds into verified QuickJS-NG bytecode; executing sealed apps with declared capabilities | Node.js API compatibility beyond Kit's runtime contract |
| Host & deployment | [`server/`](server/README.md), [`packages/ajo-kit-server`](packages/ajo-kit-server/README.md), [`packages/admin`](packages/admin/README.md), [`packages/admin-host`](packages/admin-host/README.md), [`packages/backup`](packages/backup/README.md) | Signed Alpine HostImage builds, `kit host` / `kit deploy` CLI, rootless container isolation, ingress/TLS, built-in admin app, backup coordinator | Application code or build toolchains |
| Documentation site | [`site/`](site/README.md) | Public documentation and guides at [ajo.dev](https://ajo.dev), plus `/llms.txt` and `/llms-full.txt` | Authoritative API contracts (links to package owners) |
| VM harness | [`tools/vm/`](tools/vm/README.md) | Rootless QEMU/KVM harness and end-to-end golden-path verification | Production hosting |

Two repository-wide rules keep these boundaries intact:

1. **Node.js is for development, build, test, and CLI tooling only.** Production
   applications execute on `ajo-engine`.
2. **Each package ships its own public contract.** Package `README.md` files own
   human API references; package `LLMs.md` files ship concise, deterministic
   instructions for AI coding agents alongside the published code.

## Cross-layer contracts

### 1. Application to engine: sealed artifacts and `runtime:*`

`pnpm kit build` stages server modules, client assets, and a compiler
descriptor. On Linux x64, `ajo-engine-compiler` validates the module graph,
compiles JavaScript into QuickJS-NG bytecode, and writes a sealed artifact
directory (`dist/ajo`) whose manifest pins:

- The exact engine version and schema.
- SHA-256 hashes of bytecode chunks and client assets.
- The closed list of declared `runtime:*` capabilities, filesystem roots, and
  required environment variable names.

At startup, `ajo-engine` verifies the pin, manifest, and hashes before
evaluating the entry module (and re-hashes bytecode chunks when reading them for
execution). Any mismatch or missing required root/environment variable fails
closed at startup.

The production binary is a static musl Linux x64 executable with **no
JavaScript parser, `eval`, REPL, Node module loader, or native add-on loader**.
It exposes a single-threaded JavaScript event loop backed by native `epoll` and
a worker pool (for DNS and Argon2id), with exactly seven native modules defined
in [`engine/src/modules.h`](engine/src/modules.h):

| Module | Purpose |
| --- | --- |
| `runtime:http` | Bounded HTTP/1.1 server, host-owned response framing, SSE streams, static file serving |
| `runtime:net` | Bounded outbound HTTP(S) with post-resolution non-global IP refusal and TLS verification |
| `runtime:sqlite` | Confined SQLite connections, authorizer restrictions, online backups |
| `runtime:crypto` | Hashing, Ed25519 signatures, Argon2id password hashing, streaming `age` encryption |
| `runtime:app` | App roots, environment, process info, deadline-bounded shutdown hooks |
| `runtime:fs` | Confined filesystem operations (`openat2` / verified fallback), directory watches, page deltas |
| `runtime:ipc` | Atomic, nonblocking writes to exact declared FIFOs (never process execution) |

See [`engine/docs/architecture.md`](engine/docs/architecture.md),
[`engine/docs/artifact.md`](engine/docs/artifact.md), and
[`engine/docs/security.md`](engine/docs/security.md) for the complete engine
contract.

### 2. Developer or CI to host: `kit host` and `kit deploy`

- **Provisioning (`pnpm kit host create`):** Boots a signed, offline-built
  Alpine `HostImage` either locally in QEMU (`--provider local`, with a local
  ACME CA for `*.localhost` testing) or on DigitalOcean
  (`--provider digitalocean`). The `HostImage` ships with the matching `admin`
  archive pre-bundled and installs it automatically after first boot completes
  and seals provider metadata. Host SSH key fingerprints are served over
  verified HTTPS at `/.well-known/ajo/host-keys`.
- **Branch-based environments (`pnpm kit deploy`):** The Git branch selects the
  deployment target without separate environment configuration:
  - `main`, `master`, or `production` → `<app>.<host>` (production).
  - `staging` → `staging.<app>.<host>` (staging).
  - Any other branch → `<6-hex-hash>.<app>.<host>` (deterministic preview URL
    derived from the branch name).
- **Zero-Podman client packaging:** `kit deploy` builds the `dist/ajo` artifact
  and writes a minimal OCI archive directly in Node, copying only `dist/ajo` and
  the installed `ajo-engine` binary so unrelated project files or local
  credentials never enter the image.
- **Unified host import and rollback:** Whether delivered via operator SSH or an
  App-scoped HTTPS deployment token (chunked upload verified by SHA-256), every
  archive passes through the same host supervisor: normalization inside an
  isolated import cgroup and disk-quota workspace, enforcement of `linux/amd64`
  and `USER 1000:1000`, durable journaling, HTTP readiness probing, and
  automatic rollback to the previous immutable image if the candidate fails to
  answer.

See [`packages/ajo-kit-server/README.md`](packages/ajo-kit-server/README.md) and
[`server/docs/operations.md`](server/docs/operations.md) for CLI commands and
operator workflows.

### 3. Host to workloads: isolation, state, and operations

- **Ingress and TLS:** `nginx` terminates TLS on port 443, rejects unknown
  hostnames, and proxies to loopback ports (`8080` reserved for `admin`;
  `8081`–`9079` assigned dynamically to Apps). `renew-cert` manages per-name ACME
  certificates and HTTP-to-HTTPS redirects. Production Apps can attach up to
  eight verified custom domains via `_ajo.<domain>` TXT challenges, enforced by
  a read-only `/ajo/origin/origins.json` manifest mounted into each container.
- **Containment:** Every App runs in its own rootless Podman container with
  per-app resource limits and storage quotas. All tenant Apps share a `/ajo`
  cgroup memory ceiling (`MemTotal` minus a 384 MiB host reserve), while `admin`
  runs outside `/ajo` under `/ajo-admin` with lower OOM priority (`-900`) so
  tenant memory pressure or a failing launch is reclaimed before host services
  or running Apps.
- **State and privilege separation:** Host tools publish versioned read-only TSV
  projections under `/var/lib/ajo-state`. Neither ordinary Apps nor `admin`
  receive a Podman socket or arbitrary host shell access. The `admin` submits
  closed, schema-validated requests (lifecycle, upload deploy, write-only App
  secrets patches, custom domains) over a typed operations FIFO and reads
  correlated JSON receipts.
- **Backup separation:** Backups are split into two layers: host-level local
  archives (`backup-apps` / `app-restore`, extracting untrusted archives inside
  unprivileged user namespaces) and the separate `bkp` coordinator
  ([`packages/backup`](packages/backup/README.md)), which runs outside the HTTP
  admin to capture consistent SQLite snapshots/deltas, encrypt them with `age`,
  sign descriptors, and verify remote readback.

See [`server/docs/architecture.md`](server/docs/architecture.md) and
[`server/docs/security.md`](server/docs/security.md) for the full host trust
model.

## End-to-end workflows

The stack is built around three short workflows shared by humans and AI agents
(with `--json` output and stable error codes on CLI commands):

1. **Build locally (no cloud account required):**
   ```sh
   pnpm create ajo my-app
   cd my-app
   pnpm kit dev
   ```
2. **Provision and ship:**
   ```sh
   pnpm kit host create --provider local --name local.localhost
   pnpm kit deploy
   ```
   (Use `--provider digitalocean --name apps.example.com` for a live Droplet.)
3. **Operate:** Manage apps, versions, logs, write-only secrets, custom domains,
   team access, and scoped deployment tokens from the built-in passkey-secured
   admin UI, while the host handles TLS renewal, verified Alpine security
   updates, and image rollback.

## Measured footprint

| Metric | Measured value | Context |
| --- | --- | --- |
| Browser UI runtime (`ajo`) | `4.2 KB` minified (`1.7 KB` Brotli) | Zero runtime dependencies; consumer library bundle |
| Sealed App process (`ajo-engine`) | `~6`–`10 MiB` steady RSS | Same admin app measured `85.9 MiB` RSS on Node 22 |
| Per-container total on 1 GB host | `~28 MiB` per starter App | Includes `~25 MiB` for the per-container `pasta` network helper |
| Multi-app density on 1 vCPU / 1 GB | `20` starter Apps beside `admin` | Measured with a `384 MiB` host reserve; replacement deploys and backups ran without OOM-killing host services |

## Honest limits

- **Single-threaded, parserless QuickJS-NG without JIT.** Well suited to
  I/O-bound CRUD web applications; not designed for CPU-intensive workloads.
- **Kit runtime contract, not general Node.js compatibility.** Packages that
  depend on Node built-ins or native add-ons outside the seven `runtime:*`
  modules do not run on `ajo-engine`.
- **Trusted-owner single host, not hostile multi-tenancy.** Rootless containers,
  cgroups, and quotas bound failures among your own apps, but containers share
  the operator's rootless UID mapping and `admin` is platform-privileged.
  Artifact hashes check integrity against corruption or mismatch; they do not
  sandbox untrusted bytecode.
- **Linux x64 production sealing today.** `ajo-engine` and
  `ajo-engine-compiler` target Linux x64; `arm64` is not currently committed.
- **Data rollback is separate from image rollback.** Automatic deployment
  rollback restores the previous immutable App image, not SQLite data or schema
  migrations.
- **Engine residuals.** SQLite opens databases by validated pathname rather than
  a custom descriptor-based VFS; `fetch` and `Intl` are deliberately bounded
  subsets rather than full browser/ECMA-402 parity. See
  [`engine/docs/security.md`](engine/docs/security.md#deliberate-limits-and-residuals).
- **Incomplete host portability and recovery workflows.** DigitalOcean is the
  only cloud provider recipe today (alongside local QEMU). Automated
  host-to-host replacement, packaged OCI deployment for the `bkp` coordinator,
  and a full off-host disaster-recovery drill remain open work tracked in
  [`server/docs/roadmap.md`](server/docs/roadmap.md).

## Further reading

- [Monorepo README](README.md) — workspace commands, package table, and history
- [Engine architecture](engine/docs/architecture.md), [artifact format](engine/docs/artifact.md), and [engine security model](engine/docs/security.md)
- [Server architecture](server/docs/architecture.md), [server security model](server/docs/security.md), [operations](server/docs/operations.md), and [server roadmap](server/docs/roadmap.md)
- [VM harness](tools/vm/README.md) — rootless QEMU and golden-path testing
- [Documentation site](site/README.md) — [ajo.dev](https://ajo.dev)
