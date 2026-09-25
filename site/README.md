# ajo.dev

Independent public Ajo website: a storybook landing, four technology chapters and the documentation for Ajo, Ajo Kit, the package ecosystem, Ajo Engine and Ajo Server. Built with the published Ajo UI library, Ajo Kit, `ajo-ui` (dialog, command search, tabs) and `ajo-cloves`, with the site's own CSS. Production runs on Ajo Engine inside an Ajo Server App. Node is a development/build/test host.

## Develop

Use Node 22.18+ and pnpm 11.15.0:

```sh
pnpm install --frozen-lockfile
pnpm dev
```

The default development URL is `http://localhost:5173`. Use `pnpm exec kit dev -p 5187` for another port. After changing Vite configuration or modules imported by route handlers, restart `kit dev` to refresh its server module snapshot. Route files themselves reload during development.

The root layout imports the stylesheets and exports `pending`, so client navigation keeps the previous page until the next route's data arrives and then reconciles the DOM in place. Vite's dependency optimizer excludes `ajo-kit/client` because the published client entry has virtual route imports. No sibling repository or source alias is used.

## Verify

```sh
pnpm typecheck
pnpm test
pnpm build
```

`pnpm test` renders every route on the server and checks the documentation registry against its page files and the sitemap, unique heading ids, every internal link and `#fragment`, lossless syntax highlighting, search ranking and canonical metadata. A small loader hook (`tests/register.mjs`) lets Node import Vite's `?raw` modules.

`pnpm test:browser` checks a running server at `http://127.0.0.1:5173` with Playwright: every route, 404s, DOM persistence across client navigation, keyboard search, the live landing component, the persisted theme, the phone menu, overflow and the skip link. Set `AJO_SITE_URL` for another origin and `AJO_SITE_EVIDENCE` for a result directory. Point `AJO_BROWSER_CDP` at a Chrome DevTools endpoint, or `AJO_BROWSER_STATE` at a private JSON file with a Playwright `wsEndpoint`, to use an existing browser; neither is part of the project.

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

Because the site installs `ajo-kit-server`, its descriptor also declares the `/ajo/origin` filesystem root and the optional `AJO_ORIGINS_FILE` variable. An Ajo Server host mounts that directory read-only for every App. A direct run needs the same directory to exist, for example inside a disposable container; the engine refuses to start with an unavailable declared root. Set `APP_URL` to the exact origin you open in the browser, because the runtime checks the request host against it.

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

`src/platform.ts` owns the four technologies and the package list. `src/docs/nav.ts` is the single registry of documentation pages: the sidebar, titles, metadata, pagination and search derive from it, and each entry's content lives in `src/docs/<path>/page.tsx`. `GET /api/docs` builds the search index by rendering those same pages with `ajo/html`. New pages need a matching `public/sitemap.xml` entry; the test checks it.

Reference documentation:

- Ajo `README.md` and `LLMs.md`: generator lifecycle, JSX, rendering and cloves.
- Ajo Kit public package READMEs and `ai/architecture.md`: routing, loaders, actions, data, live updates, auth, mail, cloves, UI and Playa.
- Ajo Engine `README.md`, `docs/` and native package READMEs: sealed artifact, runtime surface, security and verified platforms.
- Ajo Server `README.md`, `docs/` and `packages/ajo-kit-server/README.md`: host, deployment and recovery limits.

Every documentation page links to the repository document it is based on.

The painted illustrations and the mascot live in `public/art` as WebP with alpha, resized to twice their largest display size. The original generated PNGs and the prompts that produced them are kept in `art/originals`, outside the build.

The four technology paintings are alive. `art/layers.py <scene>` cuts a painting into layers (the kite, the tail, the gull, the flywheel spokes…) and small field images that say how each pixel may move: grass height, water, lamps, the position along a string or a pennant. It fills in the paint behind moving parts, completes hidden spokes, and builds the gull's sprite strip from its painted self plus flight frames. `art/scenes.py` declares, in the original PNG's pixels, where every part is. Those scripts need Python with numpy, Pillow and scipy; they are development tools, not site dependencies. At rest, the layers recompose the poster (`public/art/<name>.webp`); the unit test checks each `layout.json` against the sizes the pages use.

In the browser, `src/living/stage.ts` draws a scene with one small WebGL2 program (`src/living/shader.ts`): every effect is an inverse warp of the painted pixels, so brush strokes are never redrawn. `src/living/scenes/*.ts` describe each scene declaratively; each motion completes whole cycles in the loop, so the end joins the beginning. The clove `painting` loads a scene when it nears the screen and draws it at rest over the poster; `clock` eases motion and time together, so a scene gathers pace when it wakes and coasts to a stop. On the landing the paintings move on hover; in each chapter hero they loop. With reduced motion they stay still posters.

The home page's hero is a composition of separate paintings (`hero-*` in `art/scenes.py`): sea, headland and lighthouse, pier, bottle, kite, foreground grass and a gull strip, with the moon and the sun hanging behind the sea in CSS. `src/components/seaside.tsx` renders them as posters laid out by CSS, and two canvases (behind and in front of the dune) animate the same pixels, reading each poster's box from the page. That scene never loops: its rates share no common period, each visit draws new phases, and the gull (`src/living/gull.ts`) plans an endless itinerary from a random seed, perching on the pier or leaving the picture. The mark (`src/components/logo.tsx`) and the favicon are vector drawings of the same face.

Every painting of the sea is night in the dark theme and day in the light one. The day versions (`*-day.png` in `art/originals`, prompt in `art/originals/prompt-day.md`) are edits of the night paintings that change only the light, so `art/layers.py <scene> day` cuts them with the same masks into `public/art/<name>-day`. Pages render both posters and CSS shows the one for the theme; both load lazily, so the hidden one is not fetched. A living painting follows the theme: its shader reads both versions and mixes them, lamps and beams go out as the day comes, and on the home page the moon sets behind the sea while the sun rises (or the other way round). The unit test checks that both versions have the same layers. `public/og.jpg` is the social card.

Fraunces, DM Sans and JetBrains Mono are self-hosted through exact `@fontsource-variable` packages under the SIL Open Font License 1.1; their licenses are served in `/licenses/`. The website contacts no remote font, analytics or search service.

## License

The website source uses the [ISC license](LICENSE). The self-hosted fonts retain their own OFL notices in `public/licenses/`.
