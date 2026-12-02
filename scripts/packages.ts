// The public workspace packages: every workspace manifest under packages/* that
// is not private, excluding native engine packages built outside the pnpm workspace.
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const OUTSIDE_WORKSPACE = new Set(['ajo-engine', 'ajo-engine-compiler'])

export const root = resolve(fileURLToPath(new URL('..', import.meta.url)))

export const packages = readdirSync(join(root, 'packages')).flatMap(entry => {
	if (OUTSIDE_WORKSPACE.has(entry)) return []
	const directory = join(root, 'packages', entry)
	const manifestPath = join(directory, 'package.json')
	if (!existsSync(manifestPath)) return []
	const manifest = JSON.parse(readFileSync(manifestPath, 'utf8')) as {
		name: string
		private?: boolean
		version: string
	}
	return manifest.private ? [] : [{ directory, name: manifest.name, version: manifest.version }]
})
