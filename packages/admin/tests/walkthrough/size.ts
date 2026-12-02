// The admin's shipped client per route: what a first load of each route
// fetches from the production build, JavaScript and CSS, raw, gzip and
// Brotli. A route loads the entry, its layouts and its page, and every chunk
// those import statically.
//
// Usage: node tests/walkthrough/size.ts (builds .ajo first, as the budget test does)

import { execFileSync } from 'node:child_process'
import { existsSync, readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { brotliCompressSync, constants, gzipSync } from 'node:zlib'

const app = fileURLToPath(new URL('../../', import.meta.url))
const sourceKit = join(app, 'node_modules/ajo-kit/bin/kit.ts')
const [runner, kit] = existsSync(sourceKit)
	? [join(app, 'node_modules/.bin/tsx'), sourceKit]
	: [process.execPath, join(app, 'node_modules/ajo-kit/dist/bin/kit.js')]
execFileSync(runner, [kit, 'build'], {
	cwd: app,
	env: { ...process.env, CI: '1', NO_COLOR: '1', NODE_ENV: 'production' },
	stdio: ['ignore', 'ignore', 'pipe'],
})

const client = join(app, '.ajo/client')
const html = readFileSync(join(client, 'index.html'), 'utf8')
const entry = html.match(/<script type="module" crossorigin src="\/(assets\/[^"]+\.js)"/)?.[1]
const css = [...html.matchAll(/<link rel="stylesheet" crossorigin href="\/(assets\/[^"]+\.css)"/g)].map(match => match[1])
if (!entry || !css.length) throw new Error('The built page names no entry script or stylesheet')
// Every route loads the linked stylesheets; one the page does not link would be a per-route chunk this script does not follow.
const unlinked = readdirSync(join(client, 'assets')).filter(name => name.endsWith('.css') && !css.includes(`assets/${name}`))
if (unlinked.length) throw new Error(`Stylesheets the page does not link: ${unlinked.join(', ')}`)

const read = (file: string) => readFileSync(join(client, file))
// The route table in the entry: each route module and the chunk it loads.
const modules = new Map([...read(entry).toString().matchAll(/"(\/src\/[^"]+\.tsx)":\(\)=>\w+\(\(\)=>import\(`\.\/([^`]+\.js)`\)/g)]
	.map(([, source, chunk]) => [source, `assets/${chunk}`]))
if (!modules.size) throw new Error('No route table in the entry chunk')

/** A chunk and everything it imports statically, relative to assets/. */
const closure = (file: string, seen = new Set<string>()): Set<string> => {
	if (seen.has(file)) return seen
	seen.add(file)
	for (const [, imported] of read(file).toString().matchAll(/(?:from|import)\s*"\.\/([^"]+\.js)"/g)) closure(`assets/${imported}`, seen)
	return seen
}

// Each file is compressed on its own, as it is served. Two things change
// between builds of the same code without changing its length: a chunk names
// the content hashes of the chunks it imports, and UnoCSS writes the theme
// variables in `:root,:host` in the order it met them. A fixed placeholder
// for each hash and the variables sorted keep raw bytes and make gzip and
// Brotli reproducible.
const measure = (file: string) => {
	const text = read(file).toString()
		.replace(/-[\w-]{8}\.(js|css)\b/g, '-00000000.$1')
		.replace(/:root,:host\{([^}]*)\}/g, (_, body: string) => `:root,:host{${body.split(';').sort().join(';')}}`)
	const bytes = Buffer.from(text)
	return {
		raw: bytes.length,
		gzip: gzipSync(bytes, { level: 9 }).length,
		brotli: brotliCompressSync(bytes, { params: { [constants.BROTLI_PARAM_QUALITY]: 11 } }).length,
	}
}

const sum = (list: string[]) => list.map(measure).reduce((total, size) => ({
	raw: total.raw + size.raw, gzip: total.gzip + size.gzip, brotli: total.brotli + size.brotli,
}), { raw: 0, gzip: 0, brotli: 0 })

const rows = [...modules.keys()].filter(source => source.endsWith('/page.tsx')).map(page => {
	const dir = page.slice(0, -'page.tsx'.length)
	const layouts = [...modules.keys()].filter(source => source.endsWith('/layout.tsx') && dir.startsWith(source.slice(0, -'layout.tsx'.length)))
	const files = new Set<string>()
	for (const source of [...layouts, page]) closure(modules.get(source)!, files)
	closure(entry, files)
	const route = dir.slice('/src'.length).replace(/\([^)]+\)\//g, '').replace(/\/$/, '') || '/'
	return { route, files: files.size, js: sum([...files]), css: sum(css) }
}).sort((a, b) => a.route.localeCompare(b.route))

const format = (size: { raw: number; gzip: number; brotli: number }) => `${size.raw} / ${size.gzip} / ${size.brotli}`
console.log('| Route | JS files | JS raw / gzip / Brotli (B) | CSS raw / gzip / Brotli (B) |')
console.log('| --- | --: | --- | --- |')
for (const row of rows) console.log(`| ${row.route} | ${row.files} | ${format(row.js)} | ${format(row.css)} |`)
