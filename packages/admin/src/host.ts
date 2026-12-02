// Client-safe host payload types, parsers and formatters. Keep host I/O in handlers.

import type { AppsRecord } from './apps'
import type { CertsRecord } from './certs'
import type { ImagesRecord } from './images'
import type { Live } from './metrics'
import type { PortsRecord } from './ports'
import { domainName } from './domains'
import type { Projection } from './projection'

/**
 * Everything the screen renders. It lives here, not in handler.ts, so page.tsx
 * never imports the module that touches the filesystem — not even for a type.
 */
export type Data = {
	/** The boot record, process and metrics below travel only to the global
	 * `apps:operate` grant; a scoped viewer's payload has none of them. */
	host?: HostRecord
	apps: AppsRecord
	/** The host's public name, which App URLs derive from. */
	site?: string
	self?: { name: string; uptime: number; rss: number }
	memory?: Memory
	/** Free and total bytes of the filesystem holding the data leaf, which the disk alert watches. */
	disk?: { free: number; total: number }
	load?: [string, string, string]
	uptime?: number
	cpus?: number
	live?: Live
	/** The lifecycle receipts the host retains, newest first. */
	ops?: import('./hostops').Receipt[]
	/** True when the deploy mounted the request FIFO and its receipts: the capability itself. */
	operable?: boolean
	/** The App images the host holds: every deployed version, the recent deploys. */
	images?: ImagesRecord
	/** The port registry: which loopback port each App's name keeps for life. */
	ports?: PortsRecord
	/** The certs projection: whether each name's URL actually serves yet. */
	certs?: CertsRecord
	/** The alert watchdog: last evaluation and active incidents. The channel
	 * label and last-send outcome are the operator's — a scoped viewer gets
	 * only the incidents about their own Apps, and no channel at all. */
	alerts?: Watchdog
	/** Only for the Owner: production Apps whose secrets the host stores and
	 * that no container runs yet, or null when the host cannot say which. */
	undeployed?: string[] | null
}

/** The wire shape of the alerts card: the evaluator's full view for the
 * operator, incidents alone for a scoped viewer. */
type Watchdog = Pick<import('./alerts').AlertsView, 'ran' | 'incidents'> &
	Partial<Pick<import('./alerts').AlertsView, 'channel' | 'sent'>>

/** The eight fields of an `ajo.hostimage.state/v2` projection. */
export type HostState = {
	result: string
	host_key_type: string
	host_key_fingerprint: string
	hostname: string
	authorized_key_count: string
	growth_occurred: string
	filesystem_size_bytes: string
	reason: string
}

/** A record that deviates anywhere is `invalid`, and the screen then treats every field as absent. */
export type HostRecord = Projection<HostState>

/** The schema line the host writes. A different value is a different contract. */
const SCHEMA = 'ajo.hostimage.state/v2'

// The field set is the contract; the order is the writer's business.
export const FIELDS: (keyof HostState)[] = [
	'result',
	'host_key_type',
	'host_key_fingerprint',
	'hostname',
	'authorized_key_count',
	'growth_occurred',
	'filesystem_size_bytes',
	'reason',
]

const RESULTS = ['ready', 'degraded']
const GROWTH = ['yes', 'no', 'unavailable']

const integer = /^(0|[1-9][0-9]*)$/
const positive = /^[1-9][0-9]*$/

const split = (line: string) => {
	const at = line.indexOf('\t')
	return at < 0 ? undefined : [line.slice(0, at), line.slice(at + 1)]
}

/**
 * Parses the projection by field name, failing closed. Any deviation in the
 * schema line, the field set (a missing, repeated or extra field) or the
 * documented value shapes yields `invalid`, including a `machine_id` or
 * `instance_id` line, which the file never contains and which this screen
 * must never be able to render.
 */
export const parseHostState = (text: string): HostRecord => {
	const lines = text.split('\n')
	if (lines[lines.length - 1] === '') lines.pop()

	const first = split(lines[0] ?? '')
	const schema = first && first[0] === 'schema' ? first[1] : (lines[0] ?? '')

	const reject = (): HostRecord => ({ kind: 'invalid', schema })

	if (!first || first[0] !== 'schema' || first[1] !== SCHEMA) return reject()
	if (lines.length !== FIELDS.length + 1) return reject()

	const record: Record<string, string> = Object.create(null)

	for (const line of lines.slice(1)) {
		const pair = split(line)
		if (!pair || !FIELDS.includes(pair[0] as keyof HostState) || Object.hasOwn(record, pair[0])) return reject()
		record[pair[0]] = pair[1]
	}

	if (!RESULTS.includes(record.result)) return reject()
	if (!GROWTH.includes(record.growth_occurred)) return reject()
	if (!integer.test(record.authorized_key_count)) return reject()

	const size = record.filesystem_size_bytes
	if (size !== 'unavailable' && !positive.test(size)) return reject()

	// First boot publishes ready only after it measured its storage, so a ready
	// record without that measurement is not one the host wrote.
	if (record.result === 'ready' && (record.growth_occurred === 'unavailable' || size === 'unavailable')) return reject()

	return { kind: 'ok', record: { ...record } as HostState }
}

/**
 * The boot record's hostname past the public-name rule, or undefined. One rule
 * for every use of the name: the ceremony's rpId, APP_URL, and now the URLs
 * the panel prints. A public name has a dot; a flat one (QEMU's fixture, a
 * bare test host) must never become a URL the panel vouches for — and empty
 * labels or edge dashes are not a name at all, the same refusals first boot
 * applies to the hostname it renders.
 */
export const publicName = (name: string | undefined) => domainName(name) ? name : undefined

/** `MemTotal` and `MemAvailable`, both in kB as the kernel reports them. */
export type Memory = { total: number; available: number }

const meminfo = (text: string, key: string) => {
	for (const line of text.split('\n')) {
		if (!line.startsWith(key + ':')) continue
		const value = Number(line.slice(key.length + 1).trim().split(/\s+/)[0])
		return Number.isFinite(value) && value >= 0 ? value : undefined
	}
	return undefined
}

/** Reads `MemTotal` and `MemAvailable` from `/proc/meminfo` text. */
export const parseMeminfo = (text: string): Memory | undefined => {
	const total = meminfo(text, 'MemTotal')
	const available = meminfo(text, 'MemAvailable')
	return total === undefined || available === undefined ? undefined : { total, available }
}

/**
 * The three `/proc/loadavg` averages, kept verbatim as the kernel printed them.
 * They are displayed, never arithmetic, so reparsing them into numbers would
 * only risk changing what the host said.
 */
export const parseLoadavg = (text: string): [string, string, string] | undefined => {
	const parts = text.trim().split(/\s+/)
	if (parts.length < 3) return undefined
	for (let i = 0; i < 3; i++) if (!/^\d+\.\d+$/.test(parts[i])) return undefined
	return [parts[0], parts[1], parts[2]]
}

/** Field 1 of `/proc/uptime`, in seconds. */
export const parseUptime = (text: string): number | undefined => {
	// Not `Number(field)`: Number('') is 0, so an empty or truncated file would
	// render as a host that booted this instant instead of as an em dash.
	const field = text.trim().split(/\s+/)[0]
	if (!/^\d+(\.\d+)?$/.test(field)) return undefined
	return Number(field)
}

/** The number of `processor` lines in `/proc/cpuinfo`. */
export const parseCpuCount = (text: string): number | undefined => {
	let count = 0
	for (const line of text.split('\n')) if (/^processor\s*:/.test(line)) count++
	return count > 0 ? count : undefined
}

const round = (value: number) => (Math.round(value * 10) / 10).toFixed(1)

/** kB, as `/proc/meminfo` reports it, rendered as whole MiB. */
export const mib = (kb: number) => Math.round(kb / 1024)

/** Bytes rendered to one decimal in the largest unit that keeps it above 1. */
export const bytesApprox = (bytes: number) => {
	if (bytes >= 1024 ** 3) return `${round(bytes / 1024 ** 3)} GiB`
	if (bytes >= 1024 ** 2) return `${round(bytes / 1024 ** 2)} MiB`
	if (bytes >= 1024) return `${round(bytes / 1024)} KiB`
	return `${bytes} B`
}

const pad = (value: number) => String(value).padStart(2, '0')

/** Seconds as an operator reads them: `45s`, `12m`, `4h 12m`, `3d 04:11`. */
export const duration = (seconds: number) => {
	const total = Math.floor(seconds)
	const d = Math.floor(total / 86400)
	const h = Math.floor((total % 86400) / 3600)
	const m = Math.floor((total % 3600) / 60)
	if (d > 0) return `${d}d ${pad(h)}:${pad(m)}`
	if (h > 0) return `${h}h ${m}m`
	if (m > 0) return `${m}m`
	return `${total}s`
}

/** podman's creation time, `2026-09-22 10:00:00 +0000 UTC`, to the minute. */
export const created = (value: string) => value.replace(/^(\d{4}-\d\d-\d\d \d\d:\d\d):\d\d(?:\.\d+)? \+0000 UTC$/, '$1 UTC')

/** The version tag of an image reference, `localhost/notes:v1790000003`. */
export const tagOf = (image: string) => image.slice(image.lastIndexOf(':') + 1) || image
