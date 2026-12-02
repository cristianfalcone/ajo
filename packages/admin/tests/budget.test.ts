// The bundle budget. These ceilings exist because a playa family that carries
// a positioner pulls @floating-ui into the SSR graph and multiplies the server
// bundle 8.49x (17,585 -> 149,206 B measured). That is a category change, not
// a regression, and it is invisible without a number to fail against.
//
// Ceilings sit deliberately above today's figures so ordinary edits pass. Do not
// tighten them to the byte.

import { execFile } from 'node:child_process'
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'
import { beforeAll, expect, test } from 'vitest'

const app = fileURLToPath(new URL('../', import.meta.url))
const read = (file: string) => readFileSync(`${app}${file}`, 'utf8')
const execute = promisify(execFile)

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

test('the admin source graph reaches host APIs only through its seam', () => {
	expect(sources()).not.toMatch(/\b(?:import|export)[^'"\n]*['"]node:/)
	expect(sources()).not.toMatch(/['"]runtime:/)
	expect(sources()).not.toMatch(/\bprocess\./)
	expect(sources()).not.toMatch(/\bBuffer\./)
	expect(read('../admin-host/src/ajo.js')).not.toMatch(/['"]node:/)
})

beforeAll(async () => {
	// The kit binary directly, not `npm run build`: the package manager that
	// happens to be running the suite is then irrelevant, so this measures the
	// same artifact under `vitest`, `npm test` and CI alike.
	//
	// NODE_ENV must be forced: vitest runs with NODE_ENV=test, and a build
	// inheriting that emits `ajo/jsx-dev-runtime` into the SSR chunks. The
	// measurement would then be of an artifact that never ships.
	const sourceKit = `${app}node_modules/ajo-kit/bin/kit.ts`
	const [command, kit] = existsSync(sourceKit)
		? [`${app}node_modules/.bin/tsx`, sourceKit]
		: [process.execPath, `${app}node_modules/ajo-kit/dist/bin/kit.js`]
	await execute(command, [kit, 'build'], {
		cwd: app,
		env: { ...process.env, CI: '1', NO_COLOR: '1', NODE_ENV: 'production' },
		maxBuffer: 8 * 1024 * 1024,
	})
}, 180_000)

// The categorical guard. It cannot be fudged and it is the one that matters:
// the byte ceilings below are only its backstop. A positioner leaves its
// module regions and its entry point in the graph; the word alone does not
// mean one (Sidebar names a `floating` variant and carries none).
test('nothing that carries a positioner reaches the SSR graph', () => {
	const { source } = server()

	expect(source).not.toMatch(/@floating-ui\/|computePosition/)
})


// Budget the staged runtime graph without migrations. The ceilings are the
// measured build rounded up to the next 1,000 B (server 510,998 B, client JS
// 162,653 B, CSS 110,311 B against workspace Playa 0.3.0 and every screen: App,
// settings, login, claim, people, tokens, profile and server settings); raise
// them only after measuring the output.
// kysely stays a declared dependency although src/ never imports it: the
// bundled kit imports it, and vite inlines a package the App does not declare
// into the server graph (458,534 B measured, against 174,310 declared).
test('the build stays on the near side of the cliff', () => {
	const { source } = server()

	expect(Buffer.byteLength(source)).toBeLessThanOrEqual(525_000)
	expect(assets('.js')).toBeLessThanOrEqual(165_000)
	expect(assets('.css')).toBeLessThanOrEqual(111_000)
})

// A ceiling alone let zero bytes of CSS pass: the kit's css injection broke
// for published-package consumers and production served an unstyled page.
// The built page must reference a stylesheet that exists and is not empty.
test('the page references a non-empty stylesheet', () => {
	const href = read('.ajo/client/index.html').match(/<link rel="stylesheet"[^>]*href="\/(assets\/[^"]+\.css)"/)?.[1]

	expect(href).toBeTruthy()
	expect(statSync(`${app}.ajo/client/${href}`).size).toBeGreaterThan(0)
})
