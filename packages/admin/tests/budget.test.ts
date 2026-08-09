// The bundle budget. These ceilings exist because adding one stateful playa
// family pulls @floating-ui into the SSR graph and multiplies the server bundle
// 8.49x (17,585 -> 149,206 B measured). That is a category change, not a
// regression, and it is invisible without a number to fail against.
//
// Ceilings sit deliberately above today's figures so ordinary edits pass. Do not
// tighten them to the byte.

import { execFile } from 'node:child_process'
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { promisify } from 'node:util'
import { beforeAll, expect, test } from 'vitest'

const app = fileURLToPath(new URL('../', import.meta.url))
const read = (file: string) => readFileSync(`${app}${file}`, 'utf8')
const execute = promisify(execFile)

const ALLOWED = new Set(['alert', 'button', 'card', 'chip', 'separator', 'skeleton', 'table', 'typography'])

const walk = (dir: string): string[] => readdirSync(dir, { withFileTypes: true }).flatMap(entry =>
	entry.isDirectory() ? walk(`${dir}/${entry.name}`) : [`${dir}/${entry.name}`])

const sources = () => walk(`${app}src`).map(path => readFileSync(path, 'utf8')).join('\n')

const assets = (kind: string) => {
	const dir = `${app}dist/client/assets`
	return readdirSync(dir)
		.filter(name => name.endsWith(kind))
		.reduce((total, name) => total + statSync(`${dir}/${name}`).size, 0)
}

// The whole SSR tree, not just server.js. Vite splits the route into its own
// chunk, and that chunk -- not the entry -- is where the playa components and
// therefore any positioner would land.
const server = () => {
	const files = ['dist/server/server.js', ...readdirSync(`${app}dist/server/assets`)
		.filter(name => name.endsWith('.js'))
		.map(name => `dist/server/assets/${name}`)]
	return { files, source: files.map(read).join('\n') }
}

// The two database packages are direct dependencies for measured reasons, not
// because src/ imports them. kysely: the bundled kit imports it, and a package
// the App does not declare is one vite cannot leave external — from the App
// root it would be unresolvable at runtime — so it inlined the entire library
// into the SSR bundle (458,534 B measured, against 174,310 declared).
// better-sqlite3: runtime/backup.mjs imports it bare, and the declaration is
// what lets that entry (and its suite) resolve the driver in the workspace —
// the binary already rides in transitively, so declaring it costs zero bytes.
test('the App depends on the public packages, internal host seam, and database layer', () => {
	const metadata = JSON.parse(read('package.json')) as { dependencies: Record<string, string> }

	expect(Object.keys(metadata.dependencies).sort()).toEqual(['ajo', 'ajo-admin-host', 'ajo-kit', 'ajo-kit-auth', 'ajo-kit-mail', 'ajo-ui-playa', 'better-sqlite3', 'kysely'])
	expect(metadata.dependencies).not.toHaveProperty('ajo-ui')
	expect(metadata.dependencies).not.toHaveProperty('ajo-cloves')
})

// Turns red when an eighth family enters the graph. The seven allowed here are
// all stateless; the ones left out are the ones that carry a positioner.
test('only the stateless playa families are imported', () => {
	const imports = [...sources().matchAll(/from 'ajo-ui-playa\/([a-z-]+)'/g)].map(match => match[1])

	expect(imports.length).toBeGreaterThan(0)
	for (const family of imports) expect(ALLOWED, family).toContain(family)
})

test('the admin source graph reaches host APIs only through its seam', () => {
	expect(sources()).not.toMatch(/\b(?:import|export)[^'"\n]*['"]node:/)
	expect(sources()).not.toMatch(/['"]runtime:/)
	expect(sources()).not.toMatch(/\bprocess\./)
	expect(sources()).not.toMatch(/\bBuffer\./)
})

// argon2 stays out on purpose: this App authenticates with passkeys and never
// hashes a password, and the auth package loads the addon on first use — the
// one consumer shape its lazy loader exists for.
test('the runtime closure never carries the build toolchain', () => {
	const runtime = JSON.parse(read('runtime/package.json')) as { dependencies: Record<string, string> }

	for (const absent of ['vite', 'ajo-kit', 'ajo-kit-auth', 'ajo-ui-playa', 'unocss', 'typescript', 'argon2']) {
		expect(runtime.dependencies, absent).not.toHaveProperty(absent)
	}
})

// better-sqlite3 only ever appears in the bundle as a require() the specifier
// derivation below cannot see, so its presence in the closure is asserted
// here — pinned exact against the workspace lockfile, because the bare
// runtime manifest has no lockfile of its own and a drifting pin would ship
// an unmeasured driver. kysely rides the same contract, on both manifests.
test('the database pins match the workspace lockfile exactly', () => {
	const lock = read('../../pnpm-lock.yaml')
	const runtime = JSON.parse(read('runtime/package.json')) as { dependencies: Record<string, string> }
	const metadata = JSON.parse(read('package.json')) as { dependencies: Record<string, string> }

	for (const name of ['better-sqlite3', 'kysely']) {
		const resolved = lock.match(new RegExp(`^  ${name}@([0-9][^:]*):$`, 'm'))?.[1]
		expect(resolved, `${name} is not in the workspace lockfile`).toBeTruthy()
		expect(runtime.dependencies[name], `runtime ${name} pin`).toBe(resolved)
	}

	expect(metadata.dependencies.kysely).toBe(runtime.dependencies.kysely)
})

// The base must be pinned by digest: a moving tag means the image measured is
// not the image deployed.
test('the container base is pinned by digest', () => {
	expect(read('Containerfile')).toMatch(/^ARG BASE=node@sha256:[0-9a-f]{64}$/m)
})

beforeAll(async () => {
	// The kit binary directly, not `npm run build`: the package manager that
	// happens to be running the suite is then irrelevant, so this measures the
	// same artifact under `vitest`, `npm test` and CI alike.
	//
	// NODE_ENV must be forced: vitest runs with NODE_ENV=test, and a build
	// inheriting that emits `ajo/jsx-dev-runtime` into the SSR chunks. The
	// measurement would then be of an artifact that never ships.
	await execute(process.execPath, [`${app}node_modules/ajo-kit/dist/bin/kit.js`, 'build'], {
		cwd: app,
		env: { ...process.env, CI: '1', NO_COLOR: '1', NODE_ENV: 'production' },
		maxBuffer: 8 * 1024 * 1024,
	})
}, 180_000)

// The categorical guard. It cannot be fudged and it is the one that matters:
// the byte ceilings below are only its backstop.
test('nothing that carries a positioner reaches the SSR graph', () => {
	const { source } = server()

	expect(source).not.toContain('floating')
	expect(source).not.toContain('cloves')
})

// The old `not.toContain('better-sqlite3')` guard held two assertions at once.
// The weight half died when the App gained a database; this is the boot-order
// half, translated: bringing the server up must not open it. A grep can no
// longer say that — the string legitimately appears in the bundle now — so the
// assertion does what the container's entry does before it listens: import the
// bundle AND run create(), which is the moment every route module's scope
// executes, with the database pointed somewhere unopenable (a directory that
// does not exist, which better-sqlite3 refuses to create) — and demands it
// survive. Only an auth query may open the base, on its first use.
test('bringing the server up never opens the database', async () => {
	const entry = pathToFileURL(`${app}dist/server/server.js`).href
	const boot = `const { create } = await import(${JSON.stringify(entry)}); await create(() => '')`

	await execute(process.execPath, ['--input-type=module', '-e', boot], {
		cwd: app,
		env: { ...process.env, CI: '1', NODE_ENV: 'production', DATABASE_PATH: `${app}.tmp/absent/absent/db.sqlite` },
		maxBuffer: 1024 * 1024,
	})
}, 30_000)

// Re-measured 2026-07-30, with the shell and the People screen aboard: SSR
// tree 194,684 B (174,310 when auth landed, 86,733 before it), client JS
// 53,240 B, CSS 57,512 B. Re-measured 2026-08-03 with the App detail route
// and the data-usage tab aboard: SSR 237,236 B, client JS 67,712 B. Re-
// measured 2026-08-07 with the port registry and the derived URLs aboard:
// SSR 255,691 B, client JS 75,947 B, CSS 61,682 B. Re-measured 2026-08-08
// with the alert watchdog (ajo-kit-mail inlined, like ajo-kit-auth) and
// the certs and security projections aboard: SSR 293,290 B, client JS
// 77,308 B — the mail package and three new rule sets are ordinary growth,
// and the ceiling moves by re-measuring, never
// by rounding up until green. The
// ceilings are those baselines plus margin — not round numbers picked by
// eye, which is how the old 120,000 ended up 29,000 short of the floating-ui
// cliff. The cliff is a +131,621 B step (17,585 -> 149,206 measured), so the
// margin must stay well under it: at +36,000 over the SSR baseline, a
// positioner entering the graph still overshoots the ceiling by ~95,000 even
// if the categorical guard above were somehow dodged. CSS gets headroom over
// its measure for the same reason the others do; its floor below is the
// guard that actually bit once.
test('the build stays on the near side of the cliff', () => {
	const { source } = server()

	expect(Buffer.byteLength(source)).toBeLessThanOrEqual(293_290 + 36_000)
	expect(assets('.js')).toBeLessThanOrEqual(77_308 + 8_000)
	expect(assets('.css')).toBeLessThanOrEqual(61_682 + 8_000)
})

// A ceiling alone let zero bytes of CSS pass: the kit's css injection broke
// for published-package consumers (client.tsx vs the compiled client.js) and
// `0 <= 60_000` stayed green while production served an unstyled page — found
// live on the first Droplet, 2026-07-28. The floor and the link are the two
// halves a ceiling cannot see: a stylesheet must exist, and the built page
// must actually reference it.
test('the page ships its stylesheet, and references it', () => {
	expect(assets('.css')).toBeGreaterThanOrEqual(20_000)
	expect(read('dist/client/index.html')).toMatch(/<link rel="stylesheet"[^>]*\.css/)
})

/** `ajo/html` -> `ajo`, `@polka/parse` -> `@polka/parse`. */
const owner = (specifier: string) => {
	const parts = specifier.split('/')
	return specifier.startsWith('@') ? parts.slice(0, 2).join('/') : parts[0]
}

// This is the assertion that would have shipped a container crashing on its
// first line. Built against the published ajo-kit rather than a workspace
// checkout, the SSR bundle leaves navaid, devalue, clsx and the two @polka
// helpers external -- and none of them were declared. It is derived rather than
// hardcoded so the two files can never drift again.
test('every package the built server imports is declared in the runtime closure', () => {
	const { source } = server()
	const declared = new Set(Object.keys(
		(JSON.parse(read('runtime/package.json')) as { dependencies: Record<string, string> }).dependencies,
	))

	const specifiers = [...source.matchAll(/(?:^|[\s;}])(?:import|export)[^'"]*?from\s*["']([^"']+)["']/gm)].map(m => m[1])
	const dynamic = [...source.matchAll(/\bimport\(\s*["']([^"']+)["']\s*\)/g)].map(m => m[1])
	const external = [...specifiers, ...dynamic].filter(id => !id.startsWith('.') && !id.startsWith('node:'))

	expect(external.length).toBeGreaterThan(0)
	for (const id of external) expect(declared, `${id} is imported but not declared`).toContain(owner(id))
})

// The hand-written entries live outside the bundle, so nothing else checks
// them — and both import lazily as well as statically, so the dynamic form is
// scanned too. This is what keeps `node server.mjs` and `node backup.mjs`
// from crashing on their first line in a container whose node_modules is
// exactly the runtime manifest.
test('the production entries import only declared packages too', () => {
	const declared = new Set(Object.keys(
		(JSON.parse(read('runtime/package.json')) as { dependencies: Record<string, string> }).dependencies,
	))

	for (const file of ['runtime/server.mjs', 'runtime/backup.mjs']) {
		const entry = read(file)
		// Anchored on the import keyword: a SQL `from "table"` inside a template
		// literal is not an import, and matched a bare `from` scan once.
		const statics = [...entry.matchAll(/(?:^|[\s;}])import[^'"]*?from\s*["']([^"']+)["']/gm)].map(m => m[1])
		const dynamics = [...entry.matchAll(/\bimport\(\s*["']([^"']+)["']\s*\)/g)].map(m => m[1])
		const external = [...statics, ...dynamics].filter(id => !id.startsWith('.') && !id.startsWith('node:'))

		expect(external.length, `${file} imports nothing external`).toBeGreaterThan(0)
		for (const id of external) expect(declared, `${file}: ${id} is imported but not declared`).toContain(owner(id))
	}
})
