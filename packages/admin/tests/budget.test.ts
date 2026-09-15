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

const ALLOWED = new Set(['alert', 'button', 'card', 'chip', 'separator', 'skeleton', 'table', 'typography'])

const walk = (dir: string): string[] => readdirSync(dir, { withFileTypes: true }).flatMap(entry =>
	entry.isDirectory() ? walk(`${dir}/${entry.name}`) : [`${dir}/${entry.name}`])

const sources = () => walk(`${app}src`).map(path => readFileSync(path, 'utf8')).join('\n')

const assets = (kind: string) => {
	const dir = `${app}.ajo/client/assets`
	return readdirSync(dir)
		.filter(name => name.endsWith(kind))
		.reduce((total, name) => total + statSync(`${dir}/${name}`).size, 0)
}

// The whole SSR serving tree: the engine entry plus every route/shared chunk.
// Migrations are excluded on purpose — they carry the kysely-bundled migration
// modules, load exactly once at boot, and are not the graph a positioner
// could enter through.
const server = () => {
	const files = ['.ajo/server/entry.js', ...readdirSync(`${app}.ajo/server/chunks`)
		.filter(name => name.endsWith('.js'))
		.map(name => `.ajo/server/chunks/${name}`)]
	return { files, source: files.map(read).join('\n') }
}

// The two database packages are direct dependencies for measured reasons, not
// because src/ imports them. kysely: the bundled kit imports it, and a package
// the App does not declare is one vite cannot leave external — from the App
// root it would be unresolvable at runtime — so it inlined the entire library
// into the SSR bundle (458,534 B measured, against 174,310 declared).
// better-sqlite3 is the database driver of the Node dev/test host. It already
// rides transitively through ajo-kit, so declaring that dev-time seam costs no
// additional installed bytes.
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

// The Node dev/test driver and the server graph's Kysely dependency stay exact
// against the workspace lockfile. Neither declaration is a production runtime
// closure: the ajo artifact is the only production path.
test('the dev-time database pins match the workspace lockfile exactly', () => {
	const lock = read('../../pnpm-lock.yaml')
	const metadata = JSON.parse(read('package.json')) as { dependencies: Record<string, string> }

	for (const name of ['better-sqlite3', 'kysely']) {
		const resolved = lock.match(new RegExp(`^  ${name}@([0-9][^:]*):$`, 'm'))?.[1]
		expect(resolved, `${name} is not in the workspace lockfile`).toBeTruthy()
		expect(metadata.dependencies[name], `${name} pin`).toBe(resolved)
	}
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


// Budget the staged runtime graph without migrations. Adjust ceilings only
// after measuring the output; retain enough sensitivity to catch unwanted dependencies.
test('the build stays on the near side of the cliff', () => {
	const { source } = server()

	// The serving graph has a 0.5 MB decimal budget; migrations are separate.
	expect(Buffer.byteLength(source)).toBeLessThanOrEqual(500_000)
	// App Secrets measures 108,038 B with no new dependency or UI family; keep a narrow regression margin.
	expect(assets('.js')).toBeLessThanOrEqual(108_250)
	expect(assets('.css')).toBeLessThanOrEqual(62_025 + 8_000)
})

// A ceiling alone let zero bytes of CSS pass: the kit's css injection broke
// for published-package consumers (client.tsx vs the compiled client.js) and
// `0 <= 60_000` stayed green while production served an unstyled page — found
// live on the first Droplet, 2026-07-28. The floor and the link are the two
// halves a ceiling cannot see: a stylesheet must exist, and the built page
// must actually reference it.
test('the page ships its stylesheet, and references it', () => {
	expect(assets('.css')).toBeGreaterThanOrEqual(20_000)
	expect(read('.ajo/client/index.html')).toMatch(/<link rel="stylesheet"[^>]*\.css/)
})
