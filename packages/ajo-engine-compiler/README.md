# ajo-engine-compiler

Native compiler for sealed Ajo applications. It turns the descriptor that
ajo-kit builds into a sealed bytecode artifact for its runtime pair,
`ajo-engine`. This package contains a direct Linux x64 executable, with no
installation scripts, downloaders or runtime npm dependencies.

Install the matching pair in an Ajo application:

```sh
npm install --save-dev --save-exact ajo-engine@0.2.0 ajo-engine-compiler@0.2.0
```

The [ajo-engine README](https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-engine/README.md)
owns sealing and running, the verified platform matrix and the provenance of
both packages. The [artifact contract](https://github.com/cristianfalcone/ajo/blob/main/engine/docs/artifact.md)
describes what the compiler writes. The source code is ISC; linked third-party
code retains the licenses and notices listed in `THIRD_PARTY.md` and `licenses/`.
