// The bundle budget. These ceilings exist because adding one stateful playa
// family pulls @floating-ui into the SSR graph and multiplies the server bundle
// 8.49x (17,585 -> 149,206 B measured). That is a category change, not a
// regression, and it is invisible without a number to fail against.
//
// Ceilings sit deliberately above today's figures so ordinary edits pass. Do not
// tighten them to the byte.

import { execFile } from 'node:child_process'
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'
import { beforeAll, expect, test } from 'vitest'

const app = fileURLToPath(new URL('../', import.meta.url))
const read = (file: string) => readFileSync(`${app}${file}`, 'utf8')
const execute = promisify(execFile)

const ALLOWED = new Set(['alert', 'button', 'card', 'chip', 'separator', 'table', 'typography'])

const sources = () => readdirSync(`${app}src`).map(name => read(`src/${name}`)).join('\n')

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

test('the App depends only on the three public packages', () => {
	const metadata = JSON.parse(read('package.json')) as { dependencies: Record<string, string> }

	expect(Object.keys(metadata.dependencies).sort()).toEqual(['ajo', 'ajo-kit', 'ajo-ui-playa'])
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

test('the runtime closure never carries the build toolchain', () => {
	const runtime = JSON.parse(read('runtime/package.json')) as { dependencies: Record<string, string> }

	for (const absent of ['better-sqlite3', 'vite', 'ajo-kit', 'ajo-ui-playa', 'unocss', 'typescript']) {
		expect(runtime.dependencies, absent).not.toHaveProperty(absent)
	}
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
	// The database path is a dynamic import inside ajo-kit; it must never be
	// resolved onto the default server graph.
	expect(source).not.toContain('better-sqlite3')
})

// Measured 2026-07-25 on the first green build: SSR tree 86,733 B across four
// chunks, client JS 33,456 B, CSS 48,274 B. The ceilings sit well above those so
// ordinary edits pass; a category change -- the 8.49x cliff -- does not fit under
// any of them.
test('the build stays on the near side of the cliff', () => {
	const { source } = server()

	expect(Buffer.byteLength(source)).toBeLessThanOrEqual(120_000)
	expect(assets('.js')).toBeLessThanOrEqual(44_000)
	expect(assets('.css')).toBeLessThanOrEqual(60_000)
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

// server.mjs is hand-written and outside the bundle, so nothing else checks it.
test('the production entry imports only declared packages too', () => {
	const declared = new Set(Object.keys(
		(JSON.parse(read('runtime/package.json')) as { dependencies: Record<string, string> }).dependencies,
	))
	const entry = read('runtime/server.mjs')
	const external = [...entry.matchAll(/from\s*["']([^"']+)["']/g)]
		.map(m => m[1])
		.filter(id => !id.startsWith('.') && !id.startsWith('node:'))

	expect(external.length).toBeGreaterThan(0)
	for (const id of external) expect(declared, `${id} is imported but not declared`).toContain(owner(id))
})
