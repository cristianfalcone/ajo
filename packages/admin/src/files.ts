// Server-only host paths, reads and directory watches. Production paths are
// fixed under /ajo; AJO_ROOT relocates the whole tree for development and tests.

import { readText, watchDirectory } from 'ajo-admin-host'
import { env } from 'ajo-kit/platform'
import { emit } from 'ajo-kit/server'
import { join } from './path'

const root = env('AJO_ROOT') ?? '/ajo'
const state = (path: string) => join(root, 'state', path)

export const HOST = state('host.tsv')
export const APPS = state('apps/apps.tsv')
export const OPS = state('ops/last.tsv')
export const USAGE = state('data/data.tsv')
export const IMAGES = state('images/images.tsv')
export const PORTS = state('ports/ports.tsv')
export const CERTS = state('certs/certs.tsv')
export const CONTAIN = state('contain/last.tsv')
export const BACKUPS = state('backup/last.tsv')
export const SECURITY = state('security/security.tsv')
export const PREVIEWS = state('previews/previews.tsv')
export const DOMAINS = state('domains/domains.tsv')
export const LOGS = join(root, 'logs')
/** The request FIFO and the private result directories the host answers in. */
export const FIFO = join(root, 'ops', 'requests')
export const DOMAIN_RESULTS = join(root, 'ops', 'domains')
export const DEPLOY_RESULTS = join(root, 'ops', 'deploy')
export const CONFIG = join(root, 'ops', 'config')
/** The App's persistent data leaf, the directory the engine resolves as AJO_DATA. */
export const DATA = env('AJO_DATA') ?? join(root, 'data')

/** A file's text, or undefined when it cannot be read within `max` bytes. */
export const read = (path: string, max?: number) => {
	try { return readText(path, max === undefined ? undefined : { maxBytes: max }) }
	catch { return undefined }
}

/** A projection, or `missing` when its file cannot be read. */
export const load = <T>(path: string, parse: (text: string) => T, max?: number): T | { kind: 'missing' } => {
	const text = read(path, max)
	return text === undefined ? { kind: 'missing' } : parse(text)
}

// One emit per process: a dev reload re-evaluates the server graph with a new
// connection set, so watchers and timers from earlier evaluations call the
// current `emit` through here, and a repeated watch refreshes its topics.
type Live = { emit: typeof emit; topics: Map<string, () => Iterable<string>> }
const live = (globalThis as { __ajoAdminWatch?: Live }).__ajoAdminWatch ??= { emit, topics: new Map() }
live.emit = emit

/** Emits a topic on the current live channel. */
export const signal = (topic: string) => live.emit(topic)

/**
 * Watches a directory once per process and emits its topics after `delay` ms
 * of quiet. Directories, not files: hosts publish by atomic rename, which
 * replaces the inode a file watch would be pinned to. An absent directory is
 * ignored; the next call tries again.
 */
export const watch = (dir: string, topics: string | (() => Iterable<string>), delay: number) => {
	const known = live.topics.has(dir)
	live.topics.set(dir, typeof topics === 'string' ? () => [topics] : topics)
	if (known) return
	let settle: ReturnType<typeof setTimeout> | undefined
	try {
		watchDirectory(dir, () => {
			if (settle) return
			settle = setTimeout(() => {
				settle = undefined
				for (const topic of live.topics.get(dir)?.() ?? []) live.emit(topic)
			}, delay)
			settle.unref?.()
		})
	} catch {
		live.topics.delete(dir)
	}
}
