# ajo.dev

The public site introduces the stack with interactive 3D studies. [Ajo](https://ajo.dev/technology/ajo), [Kit](https://ajo.dev/technology/kit), [Engine](https://ajo.dev/technology/engine) and [Server](https://ajo.dev/technology/server) each open their own guide. The site uses Ajo TSX, Ajo Kit, `ajo-ui` (dialogs, search and tabs), `ajo-cloves` and its own CSS. Production runs on Ajo Engine inside an Ajo Server App. Node runs development, builds and tests.

## Develop

Use Node 22.18+ and pnpm 11.15.0:

```sh
pnpm install --frozen-lockfile
pnpm dev
```

The default development URL is `http://localhost:5173`. Use `pnpm kit dev -p 5187` for another port. After changing Vite configuration or modules imported by route handlers, restart `kit dev` to refresh its server module snapshot. Route files themselves reload during development.

`index.html` links the stylesheets before the page loads so the server response is styled with JavaScript disabled. [Vite](https://vite.dev/guide/features.html#html) (8.3.1) processes those links for development and production. The development socket uses port 24694 so the site can run alongside another Kit app. The root layout exports `pending`, so client navigation keeps the previous page until the next route's data arrives and then reconciles the DOM in place.

## Verify

```sh
pnpm typecheck
pnpm test
pnpm build
```

`pnpm test` renders every route on the server and checks the documentation registry against its page files, the sitemap and `llms.txt`, unique heading ids, every internal link and `#fragment`, lossless syntax highlighting, search ranking and canonical metadata. A small loader hook (`tests/register.mjs`) lets Node import Vite's `?raw` modules.

`pnpm test:browser` checks a running server at `http://127.0.0.1:5173` with Playwright. It covers each route, bookmarks, both Markdown exports, the search index, interactive examples, 404s, DOM persistence across client navigation, keyboard search, the live landing component, keyboard and pointer interaction with the drawings, poster fallbacks, reduced motion, the persisted theme, the phone menu, overflow and the skip link. Set `AJO_SITE_URL` for another origin and `AJO_SITE_EVIDENCE` for a result directory. Point `AJO_BROWSER_CDP` at a Chrome DevTools endpoint, or `AJO_BROWSER_STATE` at a private JSON file with a Playwright `wsEndpoint`, to use an existing browser; neither is part of the project.

## Build, seal and deploy

The engine pair, `ajo-engine` and `ajo-engine-compiler`, is pinned exactly as optional dependencies. Both packages declare Linux x64, so pnpm installs them there and skips them elsewhere. `pnpm build` stages `.ajo/` (the closed server graph, the client assets and `compiler.json`) and, when the compiler is installed, seals it into `dist/ajo`; on other systems it stops after staging. It never runs a production Node server. [Seal and run](https://ajo.dev/technology/engine/run) covers the pair, sealing and a direct engine run.

`pnpm kit deploy`, from a named Git branch of the monorepo on Linux x64, builds and seals the site, writes its image and sends it to the host in `package.json#kit.host`, `panel.ajo.dev`, with the credential recorded for that host under `~/.config/ajo/hosts/panel.ajo.dev/` ([Deploy an App](https://ajo.dev/technology/server/deploy)). Deploying from `main` updates production; deploying from any other monorepo branch creates a preview. Values specific to this site:

- The App name is `package.json#name`, `ajo-site`, so from `main` the host serves it at `https://ajo-site.panel.ajo.dev`. `ajo.dev` is its verified [custom domain](https://ajo.dev/technology/server/host#domains) and its canonical origin, `APP_URL=https://ajo.dev`, which the host operator configures; without an `APP_URL`, the host uses the generated address. For a local run, use the exact origin you open, such as `http://localhost:8080`.
- No data root or secret of its own: the site has no database, migrations, auth or outgoing mail.
- The site installs `ajo-kit-server`, so a direct engine run needs the `/ajo/origin` directory, for example inside a disposable container ([Origins and CSRF](https://ajo.dev/technology/server/host#origins)).

## Content and artwork

`src/platform.ts` owns the four technologies and their packages. The first page in each guide lives at `src/technology/<layer>/page.tsx`. The remaining topics use subdirectories. Kit owns the quick start, authentication and mail. Server owns the first deploy. Ajo owns Cloves, UI and Playa.

`src/docs/nav.ts` sets the reading order within each technology and supplies the sidebar, pagination and metadata. Add new pages there and in `public/sitemap.xml`. The middleware in `src/docs/wares.ts` maps old bookmarks to their destinations with [HTTP 308](https://www.rfc-editor.org/rfc/rfc9110.html#section-15.4.9).

`GET /api/docs` indexes the guides and their headings. `/llms.txt` lists the same pages in the [llmstxt.org](https://llmstxt.org/) format. `/llms-full.txt` includes the text and code. The plugin in `vite.config.ts` serves both in development and emits them with the client build. In development the pages and the Ajo renderer must share the same [Vite SSR](https://vite.dev/guide/ssr.html) module graph (Vite 8.3.1).

### Interactive examples

The examples run in the page. The surrounding text and code remain readable with JavaScript disabled. Each exercise changes one input and shows its effect, following [Explorable Explanations](https://explorabl.es/). The guide structure draws on [Diátaxis](https://diataxis.fr/start-here/) and the mobile navigation follows the [WAI-ARIA disclosure pattern](https://www.w3.org/WAI/ARIA/apg/patterns/disclosure/).

- [Ajo](../packages/ajo/LLMs.md) uses real components to show [generator resumption](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Generator/next) and [identity when lists reorder](https://svelte.dev/tutorial/svelte/keyed-each-blocks).
- [Kit](../packages/ajo-kit/README.md) illustrates [file routing](https://svelte.dev/tutorial/kit/pages) with four sample files. The live updates example simulates exact topic matching without opening any event streams.
- [Engine](../engine/docs/artifact.md) illustrates the schema 4 file check. [Web Crypto](https://developer.mozilla.org/en-US/docs/Web/API/SubtleCrypto/digest) hashes three sample bytes locally. The grid marks the differing bits.
- [Server](../packages/ajo-kit-server/README.md#replacement-and-recovery) simulates a failed HTTP check, image recovery and a SQLite migration that stays applied. It never contacts a host.

These are original examples. Web references without a release number were consulted on 2026-12-12. Guides that summarize a package link to its full public reference on GitHub or npm.

### Artwork

The painted illustrations and the mascot live in `public/art` as WebP with alpha, resized to twice their largest display size. The prompts that produced them live in `art/originals`, outside the build; the original generated PNGs are kept outside the repository.

The four technology paintings are alive. `art/layers.py <scene>` cuts a painting into layers (the kite, the tail, the gull, the flywheel spokes…) and small field images that say how each pixel may move: grass height, water, lamps, the position along a string or a pennant. It fills in the paint behind moving parts, completes hidden spokes, and builds the gull's sprite strip from its painted self plus flight frames. `art/scenes.py` declares, in the original PNG's pixels, where every part is. Those scripts need Python with numpy, Pillow and scipy; they are development tools, not site dependencies. At rest, the layers recompose the poster (`public/art/<name>.webp`); the unit test checks each `layout.json` against the sizes the pages use.

### The interactive studies

Drag horizontally across a drawing to reveal its geometry, or tap the point where the two views should meet. With the drawing focused, use the arrow keys for fine adjustments, Page Up and Page Down for larger steps, and Home and End for the two extremes. The last part of the reveal orbits the camera. With the model open, moving the pointer changes the viewpoint. The smaller studies on the landing page respond to hover and keyboard focus.

`src/living/cloves.ts` loads each scene near the viewport and drives the painting and diagram from one clock. The sequence stops off screen. `src/living/stage.ts` draws the painted layers in WebGL2 with `src/living/shader.ts`. In the absence of WebGL the original poster stays in place. Reduced motion keeps both views still and the split remains adjustable. Without JavaScript the page serves the themed poster.

`src/living/diagram.ts` projects points in three dimensions onto a transparent 2D canvas. Coordinates on the zero-depth plane match the source painting at a frontal view. The wireframes are hand-built interpretations of the subjects. Their measurements come from the scene functions. The sail follows wind and bank, the pier tracks the gull along its cubic flight path, the wheels share their painted rotation rates, and the lighthouse samples the moving beam and the water grid. Trails sample earlier positions in scene time.

The projection follows the perspective divide in [WebGL2 Fundamentals](https://webgl2fundamentals.org/webgl/lessons/webgl-3d-perspective.html). The moving control points follow the interactive construction approach in [Curves and Surfaces](https://ciechanow.ski/curves-and-surfaces/) (2021). The height field in `surface.ts` sums traveling waves as described in [GPU Gems, volume 1, chapter 1](https://developer.nvidia.com/gpugems/gpugems/part-i-natural-effects/chapter-1-effective-water-simulation-physical-models). The drawing uses [Pointer Events](https://developer.mozilla.org/en-US/docs/Web/API/Pointer_events) and the [WAI-ARIA slider keyboard pattern](https://www.w3.org/WAI/ARIA/apg/patterns/slider/). A tap provides a [single-pointer alternative to dragging](https://www.w3.org/WAI/WCAG22/Understanding/dragging-movements.html) (WCAG 2.2). All scenes honor [reduced motion](https://developer.mozilla.org/en-US/docs/Web/CSS/Reference/At-rules/@media/prefers-reduced-motion).

### The closing landscape

The home page closes with a composition of separate paintings (`hero-*` in `art/scenes.py`): sea, headland and lighthouse, pier, bottle, kite, foreground grass and a gull strip, with the moon and the sun hanging behind the sea in CSS. `src/components/seaside.tsx` renders them as posters laid out by CSS, and two canvases (behind and in front of the dune) animate the same pixels, reading each poster's box from the page. That scene never loops: its rates share no common period, each visit draws new phases, and the gull (`src/living/gull.ts`) plans an endless itinerary from a random seed, perching on the pier or leaving the picture. The mark (`src/components/logo.tsx`) and the favicon are vector drawings of the same face.

Every painting of the sea is night in the dark theme and day in the light one. The day versions (kept outside the repository as `*-day.png`; prompt in `art/originals/prompt-day.md`) are edits of the night paintings that change only the light, so `art/layers.py <scene> day` cuts them with the same masks into `public/art/<name>-day`. Pages render both posters and CSS shows the one for the theme; both load lazily, so the hidden one is not fetched. A living painting follows the theme: its shader reads both versions and mixes them, lamps and beams go out as the day comes, and on the home page the moon sets behind the sea while the sun rises (or the other way round). The unit test checks that both versions have the same layers. To render the social card at `public/og.jpg`, run `node art/originals/og-render.mjs` against the development server. It uses Playwright and accepts the same `AJO_SITE_URL` as the browser checks.

DM Sans and JetBrains Mono are self-hosted through exact `@fontsource-variable` packages under the SIL Open Font License 1.1; their licenses are served in `/licenses/`. The website contacts no remote font, analytics or search service.

## License

The website source uses the [ISC license](../LICENSE). The self-hosted fonts retain their own OFL notices in `public/licenses/`.
