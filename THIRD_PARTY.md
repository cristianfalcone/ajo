# Third-party notices

Ajo-authored source code is licensed under the [ISC license](LICENSE). This file
indexes third-party code, notices and inspirations used in the repository.

## Engine (`engine/` and `packages/ajo-engine*`)

The runtime and compiler link third-party C libraries (QuickJS-NG, SQLite,
mbedTLS, TweetNaCl, Argon2 and musl toolchain components). Full license texts
and attribution live in [engine/THIRD_PARTY.md](engine/THIRD_PARTY.md) and
[engine/licenses/](engine/licenses/).

## UI component patterns (`packages/ajo-ui` and `packages/ajo-ui-playa`)

Several component structures and styling conventions in `ajo-ui` and
`ajo-ui-playa` take inspiration from [shadcn/ui](https://ui.shadcn.com/)
(MIT License, Copyright (c) 2023 shadcn).

## Benchmark dataset (`packages/ajo/bench/data.js`)

The row-label word lists in `packages/ajo/bench/data.js` follow the standard
[js-framework-benchmark](https://github.com/krausest/js-framework-benchmark)
dataset (Apache License 2.0).

## Website fonts (`site/`)

`site/` self-hosts Fraunces, DM Sans and JetBrains Mono through
`@fontsource-variable` packages under the SIL Open Font License 1.1; their
notices are served from `site/public/licenses/`.
