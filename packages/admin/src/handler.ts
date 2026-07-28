// Every filesystem and process read on this screen. The kit guard plugin blocks
// this module from the client graph, so reading /proc and the state mount here
// is safe by construction.
//
// This handler tracks the `host` topic, and the host's own writes drive the
// emits: the state directories are watched server-side, so the moment first
// boot or the apps projection publishes a file — an atomic rename on the other
// side of the bind mount, same kernel, same inotify — the kit re-runs this
// loader and pushes over the EventSource every page load already opens. It
// pushes only when the payload hash changed. Live, with zero client code.

import { readFileSync, watch } from 'node:fs'
import { hostname } from 'node:os'
import { dirname } from 'node:path'
import type { Head, Request } from 'ajo-kit'
import { emit } from 'ajo-kit/server'
import { parseAppsState, type AppsRecord } from './apps'
import {
	parseCpuCount,
	parseHostState,
	parseLoadavg,
	parseMeminfo,
	parseUptime,
	type Data,
	type HostRecord,
} from './host'

const STATE = process.env.AJO_STATE_FILE ?? '/ajo/state/host.tsv'
const APPS = process.env.AJO_APPS_FILE ?? '/ajo/state/apps/apps.tsv'

// Watch the DIRECTORIES, not the files: both projections publish by atomic
// rename, which replaces the inode a file watch would be pinned to. A directory
// watch survives every rewrite. The 100 ms debounce folds one publish's burst
// of events into one emit.
//
// Reliability is layered, not assumed: a watcher can fail to start (the mount
// absent in dev) or die silently (inotify exhaustion), so a slow fallback
// interval re-emits regardless — and the kit's hash gate makes every no-change
// emit free. The host keeps its own net too: the projection cron rewrites
// apps.tsv every minute even when no event fired.
const DEBOUNCE_MS = 100
const FALLBACK_MS = 30_000
const shared = globalThis as { __ajoAdminLive?: boolean }
if (!shared.__ajoAdminLive) {
	shared.__ajoAdminLive = true
	let settle: ReturnType<typeof setTimeout> | undefined
	const poke = () => {
		if (settle) return
		settle = setTimeout(() => {
			settle = undefined
			emit('host')
		}, DEBOUNCE_MS)
		settle.unref?.()
	}
	for (const dir of new Set([dirname(STATE), dirname(APPS)])) {
		try {
			const watcher = watch(dir, poke)
			watcher.on('error', () => { /* the fallback interval covers it */ })
			watcher.unref?.()
		} catch {
			// Directory absent (dev without the state mount): fallback only.
		}
	}
	const fallback = setInterval(() => emit('host'), FALLBACK_MS)
	fallback.unref?.()
}

// Each source is wrapped on its own. A source that fails yields undefined, which
// the screen renders as an em dash; it never throws the request, and it never
// degrades into a zero.
const read = (path: string) => {
	try { return readFileSync(path, 'utf8') }
	catch { return undefined }
}

const of = <T>(path: string, parse: (text: string) => T | undefined) => {
	const text = read(path)
	return text === undefined ? undefined : parse(text)
}

/** The projection, or the reason there is none. Unreadable counts as missing. */
const state = (): HostRecord => {
	const text = read(STATE)
	return text === undefined ? { kind: 'missing' } : parseHostState(text)
}

/** Same contract for the apps projection: absent until its first write. */
const apps = (): AppsRecord => {
	const text = read(APPS)
	return text === undefined ? { kind: 'missing' } : parseAppsState(text)
}

export async function page(req: Request): Promise<Data> {
	req.track?.('host')
	return {
		host: state(),
		apps: apps(),
		self: {
			name: hostname(),
			uptime: process.uptime(),
			rss: process.memoryUsage.rss(),
		},
		memory: of('/proc/meminfo', parseMeminfo),
		load: of('/proc/loadavg', parseLoadavg),
		uptime: of('/proc/uptime', parseUptime),
		cpus: of('/proc/cpuinfo', parseCpuCount),
	}
}

export async function head(): Promise<Head> {
	const host = state()
	return { title: host.kind === 'ok' ? `Apps · ${host.record.hostname}` : 'Apps' }
}
