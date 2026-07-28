// The production entry, deliberately not ajo-kit/node's start(): that module
// imports vite at module scope and would drag the whole build toolchain into the
// container. These are the six things it actually does at runtime.

import { readFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import polka from 'polka'
import sirv from 'sirv'

const root = process.cwd()
const markers = /<!--\s*ssr:([A-Za-z0-9_]+)\s*-->/g
const compile = (html) => {
	const parts = html.split(markers)
	return (slots) => parts.map((part, i) => i % 2 ? slots[part] ?? '' : part).join('')
}

const { create } = await import(pathToFileURL(join(root, 'dist/server/server.js')).href)
const inner = await create(compile(await readFile(join(root, 'dist/client/index.html'), 'utf-8')))

const app = polka()
app.use(sirv(join(root, 'dist/client'), { extensions: [] }))
app.use((req, res) => inner.handler(req, res))

const port = Number(process.env.PORT ?? 8080)
createServer(app.handler).listen(port, '0.0.0.0', () => {
	process.stdout.write(`ajo_admin_listen\t${port}\n`)
	process.stdout.write(`ajo_admin_boot_rss_kib\t${Math.round(process.memoryUsage.rss() / 1024)}\n`)
})
