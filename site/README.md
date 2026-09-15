# ajo.dev

Independent public Ajo website: a dark editorial landing, four technology pages and practical guides. Built with the published Ajo UI library, Ajo Kit, Playa and UnoCSS. Production runs on Ajo Engine inside an Ajo Server App. Node is a development/build/test host.

## Develop

Use Node 22.18+ and pnpm 11.15.0:

```sh
pnpm install --frozen-lockfile
pnpm dev
```

The default development URL is `http://localhost:5173`. Use `pnpm exec kit dev -p 5187` for another port. After changing Vite configuration or modules imported by route handlers, restart `kit dev` to refresh its server module snapshot. Route files themselves reload during development.

The root layout imports the application CSS and `virtual:uno.css`. It is the single owner of styles in both development and production. Vite's dependency optimizer excludes `ajo-kit/client` because the published client entry has virtual route imports. No sibling repository or source alias is used.

## Verify

```sh
pnpm typecheck
pnpm test
pnpm build
```

`pnpm test:browser` checks a running server at `http://127.0.0.1:5173` with Playwright. It requires a compatible browser installed by the operator. Set `AJO_SITE_URL` for another origin and `AJO_SITE_EVIDENCE` for a result directory. For an existing Playwright browser server, `AJO_BROWSER_STATE` points to a private JSON file with `wsEndpoint`; that state is not part of the project.

The suite checks all 17 routes, SSR, titles and canonical links, client navigation, history, search, copy, anchors, 404s, reduced motion, keyboard entry and responsive overflow. Unit tests check guide destinations, search behavior, SSR content and escaped code. Browser screenshots are local evidence, not website assets.

## Build and run the native artifact

`pnpm build` prepares `.ajo/compiler.json`, the closed server graph and client assets. It does not run a production Node server.

On a verified Linux x64 host, install the matching public native pair in a separate toolchain directory:

```sh
mkdir -p /path/to/ajo-toolchain
cd /path/to/ajo-toolchain
npm install --save-dev --save-exact ajo-engine@0.1.0 ajo-engine-compiler@0.1.0
```

The native pair is deliberately not a mandatory dependency of this website's UI development environment. Check the package platform matrix before choosing a native build host. Back in the website directory:

```sh
pnpm exec kit build --compiler /path/to/ajo-toolchain/node_modules/.bin/ajo-engine-compiler
NODE_ENV=production HOST=127.0.0.1 PORT=8080 APP_URL=http://localhost:8080 \
  /path/to/ajo-toolchain/node_modules/.bin/ajo-engine dist/ajo
```

`pnpm artifact` is the same build when `ajo-engine-compiler` is already on PATH. The runtime and compiler must come from the same verified release. This public site has no database, migrations, auth or outgoing mail; no writable App data directory or secret is needed by its code.

## Package and deploy

Prepare the matching native engine and the complete sealed artifact:

```sh
mkdir -p runtime/notices/licenses
cp /path/to/ajo-toolchain/node_modules/ajo-engine/bin/ajo-engine runtime/ajo-engine
cp /path/to/ajo-toolchain/node_modules/ajo-engine/LICENSE /path/to/ajo-toolchain/node_modules/ajo-engine/THIRD_PARTY.md runtime/notices/
cp -R /path/to/ajo-toolchain/node_modules/ajo-engine/licenses/. runtime/notices/licenses/
chmod 755 runtime/ajo-engine
pnpm exec kit deploy --help
```

The Containerfile gives the compiled App to UID/GID 1000 and runs as that user, listens on port 8080 and uses `NODE_ENV=production`. Configure `APP_URL=https://ajo.dev` on the host before deployment. The `.containerignore` allowlist includes only the Containerfile, engine, runtime notices and sealed App; credentials stay outside the build context. The runtime’s ISC and third-party notices remain in `/usr/share/licenses/ajo-engine` and must accompany redistributed images. The host operator manages the domain, TLS and deployment credential.

After reviewing the artifact, from a named Git branch:

```sh
pnpm exec kit deploy https://panel.example.com --token /private/deployment-token --name ajo-site
```

The command needs Podman and an App-scoped `apps:deploy` token. It does not compile the App first. Observe the terminal receipt; a failed readiness rollback is still a deployment failure. See the [CLI reference](https://github.com/cristianfalcone/ajo-server/blob/main/packages/ajo-kit-server/README.md).

## Content and artwork

`src/content.ts` owns the guides, source references and technology descriptions. Their search index derives from the same guide text. New guides need a matching `public/sitemap.xml` entry; the test checks the sitemap against the route inventory. Runtime capability limits and recovery status are explained in the relevant operation guides.

Reference documentation:

- Ajo `README.md` and `LLMs.md`: generator lifecycle, JSX, rendering and cloves.
- Ajo Kit public package READMEs: routing, actions, data, auth, mail, cloves, UI and Playa.
- Ajo Engine `README.md`, `docs/artifact.md` and native package READMEs: sealed graph, matching pins and verified native platforms.
- Ajo Server `README.md` and `packages/ajo-kit-server/README.md`: container/deploy commands, host expectations and recovery limits.

Public guides link directly to their full repository references.

The generated storybook illustrations live in `public/images/`: `layers.webp` represents the UI, framework, engine and server; `road.webp` accompanies the documentation. WebP delivery preserves the original dimensions and alpha.

Cormorant Garamond and DM Sans are self-hosted through exact `@fontsource` packages under SIL Open Font License 1.1. No remote font, analytics or search service is contacted by the website. Their font licenses are served in `/licenses/`.

## License

The website source uses the [ISC license](LICENSE). The self-hosted fonts retain their own OFL notices in `public/licenses/`.
