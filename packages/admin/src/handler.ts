// Every filesystem and process read on this screen. The kit guard plugin blocks
// this module from the client graph, so reading /proc and the state mount here
// is safe by construction.
//
// This handler deliberately never calls `req.track()`. Every ajo-kit GET route
// also answers `Accept: text/event-stream`, but an untracked handler leaves that
// connection inert — and a live indicator over a dead socket is decoration. The
// only refresh control on this page is a full-page GET.

import { readFileSync } from 'node:fs'
import { hostname } from 'node:os'
import type { Head, Request } from 'ajo-kit'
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

export async function page(_req: Request): Promise<Data> {
	return {
		host: state(),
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
