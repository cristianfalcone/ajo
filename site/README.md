# ajo.dev

Independent public Ajo website: a storybook landing, four technology chapters and the documentation for Ajo, Ajo Kit, the package ecosystem, Ajo Engine and Ajo Server. Built with the published Ajo UI library, Ajo Kit, `ajo-ui` (dialog, command search, tabs) and `ajo-cloves`, with the site's own CSS. Production runs on Ajo Engine inside an Ajo Server App. Node is a development/build/test host.

## Develop

Use Node 22.18+ and pnpm 11.15.0:

```sh
pnpm install --frozen-lockfile
pnpm dev
```

The default development URL is `http://localhost:5173`. Use `pnpm kit dev -p 5187` for another port. After changing Vite configuration or modules imported by route handlers, restart `kit dev` to refresh its server module snapshot. Route files themselves reload during development.

`vite.config.ts` lists the stylesheets for `kit({ css })`, so the first paint is styled in development and in the build. The root layout exports `pending`, so client navigation keeps the previous page until the next route's data arrives and then reconciles the DOM in place.

## Verify

```sh
pnpm typecheck
pnpm test
pnpm build
```

`pnpm test` renders every route on the server and checks the documentation registry against its page files, the sitemap and `llms.txt`, unique heading ids, every internal link and `#fragment`, lossless syntax highlighting, search ranking and canonical metadata. A small loader hook (`tests/register.mjs`) lets Node import Vite's `?raw` modules.

`pnpm test:browser` checks a running server at `http://127.0.0.1:5173` with Playwright: every route, `/llms.txt`, 404s, DOM persistence across client navigation, keyboard search, the live landing component, the persisted theme, the phone menu, overflow and the skip link. Set `AJO_SITE_URL` for another origin and `AJO_SITE_EVIDENCE` for a result directory. Point `AJO_BROWSER_CDP` at a Chrome DevTools endpoint, or `AJO_BROWSER_STATE` at a private JSON file with a Playwright `wsEndpoint`, to use an existing browser; neither is part of the project.

## Build, seal and deploy

The engine pair, `ajo-engine` and `ajo-engine-compiler`, is pinned exactly as optional dependencies. Both packages declare Linux x64, so pnpm installs them there and skips them elsewhere. `pnpm build` stages `.ajo/` (the closed server graph, the client assets and `compiler.json`) and, when the compiler is installed, seals it into `dist/ajo`; on other systems it stops after staging. It never runs a production Node server. [Seal and run](https://ajo.dev/docs/engine/run) covers the pair, sealing and a direct engine run.

`pnpm kit deploy`, from a named Git branch of the monorepo on Linux x64, builds and seals the site, writes its image and sends it to the host in `package.json#kit.host`, `panel.ajo.dev`, with the credential recorded for that host under `~/.config/ajo/hosts/panel.ajo.dev/` ([Deploy an App](https://ajo.dev/docs/server/deploy)). Deploying from `main` updates production; deploying from any other monorepo branch creates a preview. Values specific to this site:

- The App name is `package.json#name`, `ajo-site`, so from `main` the host serves it at `https://ajo-site.panel.ajo.dev`. `ajo.dev` is its verified [custom domain](https://ajo.dev/docs/server/host#domains) and its canonical origin, `APP_URL=https://ajo.dev`, which the host operator configures; without an `APP_URL`, the host uses the generated address. For a local run, use the exact origin you open, such as `http://localhost:8080`.
- No data root or secret of its own: the site has no database, migrations, auth or outgoing mail.
- The site installs `ajo-kit-server`, so a direct engine run needs the `/ajo/origin` directory, for example inside a disposable container ([Origins and CSRF](https://ajo.dev/docs/server/host#origins)).

## Content and artwork

`src/platform.ts` owns the four technologies and the package list. `src/docs/nav.ts` is the single registry of documentation pages: the sidebar, titles, metadata, pagination, search and `/llms.txt` derive from it, and each entry's content lives in `src/docs/<path>/page.tsx`. `GET /api/docs` builds the search index by rendering those same pages with `ajo/html`. `/llms.txt` lists every page in the [llmstxt.org](https://llmstxt.org/) shape (a summary, then one link list per section); `src/docs/llms.ts` writes it, and a small plugin in `vite.config.ts` serves it in development and emits it with the client build. New pages need a matching `public/sitemap.xml` entry; the test checks it.

Reference documentation:

- Ajo `README.md` and `LLMs.md`: generator lifecycle, JSX, rendering and cloves.
- Ajo Kit public package READMEs: routing, loaders, actions, data, live updates, auth, mail, cloves, UI and Playa.
- Ajo Engine: the `ajo-engine` and `ajo-engine-compiler` package READMEs and the docs under `../engine/docs/`. The artifact, runtime and security pages summarize them for site readers.
- Ajo Server: the `ajo-kit-server` package README and the docs under `../server/docs/`. The Ajo Server and host pages summarize them for site readers.

A documentation page after the quick start ends with a Full reference line that links the public README owning its complete reference, either on GitHub or on npm. Pages that summarize an area without repeating a single package README have none.

The painted illustrations and the mascot live in `public/art` as WebP with alpha, resized to twice their largest display size. The prompts that produced them live in `art/originals`, outside the build; the original generated PNGs are kept outside the repository.

The four technology paintings are alive. `art/layers.py <scene>` cuts a painting into layers (the kite, the tail, the gull, the flywheel spokes…) and small field images that say how each pixel may move: grass height, water, lamps, the position along a string or a pennant. It fills in the paint behind moving parts, completes hidden spokes, and builds the gull's sprite strip from its painted self plus flight frames. `art/scenes.py` declares, in the original PNG's pixels, where every part is. Those scripts need Python with numpy, Pillow and scipy; they are development tools, not site dependencies. At rest, the layers recompose the poster (`public/art/<name>.webp`); the unit test checks each `layout.json` against the sizes the pages use.

In the browser, `src/living/stage.ts` draws a scene with one small WebGL2 program (`src/living/shader.ts`): every effect is an inverse warp of the painted pixels, so brush strokes are never redrawn. `src/living/scenes/*.ts` describe each scene declaratively; each motion completes whole cycles in the loop, so the end joins the beginning. The clove `painting` loads a scene when it nears the screen and draws it at rest over the poster; `clock` eases motion and time together, so a scene gathers pace when it wakes and coasts to a stop. On the landing the paintings move on hover; in each chapter hero they loop. With reduced motion they stay still posters.

The home page's hero is a composition of separate paintings (`hero-*` in `art/scenes.py`): sea, headland and lighthouse, pier, bottle, kite, foreground grass and a gull strip, with the moon and the sun hanging behind the sea in CSS. `src/components/seaside.tsx` renders them as posters laid out by CSS, and two canvases (behind and in front of the dune) animate the same pixels, reading each poster's box from the page. That scene never loops: its rates share no common period, each visit draws new phases, and the gull (`src/living/gull.ts`) plans an endless itinerary from a random seed, perching on the pier or leaving the picture. The mark (`src/components/logo.tsx`) and the favicon are vector drawings of the same face.

Every painting of the sea is night in the dark theme and day in the light one. The day versions (kept outside the repository as `*-day.png`; prompt in `art/originals/prompt-day.md`) are edits of the night paintings that change only the light, so `art/layers.py <scene> day` cuts them with the same masks into `public/art/<name>-day`. Pages render both posters and CSS shows the one for the theme; both load lazily, so the hidden one is not fetched. A living painting follows the theme: its shader reads both versions and mixes them, lamps and beams go out as the day comes, and on the home page the moon sets behind the sea while the sun rises (or the other way round). The unit test checks that both versions have the same layers. `public/og.jpg` is the social card.

Fraunces, DM Sans and JetBrains Mono are self-hosted through exact `@fontsource-variable` packages under the SIL Open Font License 1.1; their licenses are served in `/licenses/`. The website contacts no remote font, analytics or search service.

## License

The website source uses the [ISC license](../LICENSE). The self-hosted fonts retain their own OFL notices in `public/licenses/`.
