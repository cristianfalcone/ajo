# Ajo

<p align="center">
  <img src="ajo.png" alt="Ajo" width="160">
</p>

The full Ajo stack in one repository: UI library, full-stack framework,
component system, sealed QuickJS-NG engine, Alpine Linux host image and the
[ajo.dev](https://ajo.dev) website. See [ARCHITECTURE.md](ARCHITECTURE.md) for
how the layers fit together, their contracts, measured footprint, and limits.

## Repository layout

| Area | Path | Purpose |
| --- | --- | --- |
| Packages | `packages/` | All 11 publishable npm packages and 4 internal apps/packages (`demo`, `admin`, `admin-host`, `backup`) |
| Engine | [`engine/`](engine/README.md) | C source, builder scripts, conformance tests and docs for `ajo-engine` and `ajo-engine-compiler` |
| Server | [`server/`](server/README.md) | Alpine Linux `HostImage` builder, guest scripts, canary harness and operations docs |
| Site | [`site/`](site/README.md) | Public website and documentation at [ajo.dev](https://ajo.dev) |
| VM harness | [`tools/vm/`](tools/vm/README.md) | Rootless QEMU/KVM harness and golden-path verification runner |
| Demo assistant | [`tools/assistant/`](tools/assistant/README.md) | Development-only local agent for the demo's Assistant screen, outside the pnpm workspace |

## Packages

| Package | Path | Description |
| --- | --- | --- |
| `ajo` | [`packages/ajo`](packages/ajo/README.md) | Generator-based JSX UI library (DOM, SSR, context) |
| `ajo-kit` | [`packages/ajo-kit`](packages/ajo-kit/README.md) | Full-stack framework: file routes, loaders, actions, SSE live updates, SQLite, sealed builds |
| `ajo-kit-auth` | [`packages/ajo-kit-auth`](packages/ajo-kit-auth/README.md) | Sessions, passkeys, scoped tokens, abilities, invitations and CSRF for `ajo-kit` |
| `ajo-kit-mail` | [`packages/ajo-kit-mail`](packages/ajo-kit-mail/README.md) | Validated mail contract with SMTP, HTTP and capture transports |
| `ajo-cloves` | [`packages/ajo-cloves`](packages/ajo-cloves/README.md) | Reusable stateful behaviors and lifecycle utilities for Ajo components |
| `ajo-ui` | [`packages/ajo-ui`](packages/ajo-ui/README.md) | Unstyled accessible component families |
| `ajo-ui-playa` | [`packages/ajo-ui-playa`](packages/ajo-ui-playa/README.md) | Playa theme, tokens, fonts and UnoCSS preset over `ajo-ui` |
| `create-ajo` | [`packages/create-ajo`](packages/create-ajo/README.md) | `pnpm create ajo <dir>`: starter application generator |
| `ajo-kit-server` | [`packages/ajo-kit-server`](packages/ajo-kit-server/README.md) | `kit deploy` and `kit host` CLI plugin for Ajo Server |
| `ajo-engine` | [`packages/ajo-engine`](packages/ajo-engine/README.md) | Production QuickJS-NG runtime (static musl Linux x64 binary, outside pnpm workspace) |
| `ajo-engine-compiler` | [`packages/ajo-engine-compiler`](packages/ajo-engine-compiler/README.md) | Bytecode compiler and artifact sealer (static musl Linux x64 binary, outside pnpm workspace) |

## Quick start (for app authors)

```sh
pnpm create ajo notes
cd notes
pnpm kit dev
```

## Working in this monorepo

Use Node 22.18+ and pnpm 11.15.0:

```sh
pnpm install --frozen-lockfile
pnpm typecheck
pnpm test
pnpm check:server
pnpm check            # typecheck + test + check:server
pnpm release:verify   # check + Verdaccio package consumer suite
```

Development servers and builds:

```sh
pnpm dev:demo         # packages/demo
pnpm dev:admin        # packages/admin
pnpm dev:site         # site (ajo.dev)
pnpm build:admin      # build and seal packages/admin
pnpm build:site       # build and seal site
```

Native engine checks (requires the Alpine builder state outside the repo):

```sh
sh engine/scripts/builder.sh run "${XDG_CACHE_HOME:-$HOME/.cache}/ajo-builder" sh scripts/check.sh
```

## History

This repository consolidates the filtered Git history of five formerly separate
repositories (`ajo`, `ajo-kit`, `ajo-js`, `ajo-server` and `ajo.dev`). All tags
are preserved. To follow the pre-monorepo history of the `ajo` package across
its move into `packages/ajo/`, use:

```sh
git log --follow packages/ajo/index.js
```

## License

[ISC](LICENSE). Third-party notices are indexed in [THIRD_PARTY.md](THIRD_PARTY.md).
