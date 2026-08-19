// Pure parsers and formatters for the Apps screen.
//
// No `node:` import may ever appear in this file: page.tsx imports its types and
// the kit guard plugin does not shield it, so a filesystem import here would be
// pulled into the client graph. Every filesystem and process read lives in
// handler.ts, which the plugin does block.

import type { AppsRecord } from './apps'
import type { CertsRecord } from './certs'
import type { Live } from './metrics'
import type { PortsRecord } from './ports'

/**
 * Everything the screen renders. It lives here, not in handler.ts, so page.tsx
 * never imports the module that touches the filesystem — not even for a type.
 */
export type Data = {
	host: HostRecord
	apps: AppsRecord
	self: { name: string; uptime: number; rss: number }
	memory?: Memory
	load?: [string, string, string]
	uptime?: number
	cpus?: number
	live?: Live
	/** The last typed-operation result the host published, if any. */
	ops?: import('./ops').OpsRecord
	/** True when the deploy mounted the request FIFO: the capability itself. */
	operable?: boolean
	/** The port registry: which loopback port each App's name keeps for life. */
	ports?: PortsRecord
	/** The certs projection: whether each name's URL actually serves yet. */
	certs?: CertsRecord
	/** The alert watchdog: last evaluation and active incidents. The channel
	 * label and last-send outcome are the operator's — a scoped viewer gets
	 * only the incidents about their own Apps, and no channel at all. */
	alerts?: Watchdog
}

/** The wire shape of the alerts card: the evaluator's full view for the
 * operator, incidents alone for a scoped viewer. */
export type Watchdog = Pick<import('./alerts').AlertsView, 'ran' | 'incidents'> &
	Partial<Pick<import('./alerts').AlertsView, 'channel' | 'sent'>>

/** The nine fields of an `ajo.hostimage.state/v1` projection, in written order. */
export type HostState = {
	result: string
	host_key_type: string
	host_key_fingerprint: string
	dmi_vendor: string
	hostname: string
	authorized_key_count: string
	growth_occurred: string
	filesystem_size_bytes: string
	reason: string
}

/**
 * A projection is either absent, unrecognized, or parsed whole. There is no
 * partially populated state: a record that deviates anywhere is `invalid`, and
 * the screen then treats every field as absent.
 */
export type HostRecord =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; record: HostState }

/** The schema line the host writes. A different value is a different contract. */
export const SCHEMA = 'ajo.hostimage.state/v1'

// Field order is the contract, not a convenience. The projection is a fixed
// ten-line TSV and the parser rejects any reordering, because a reordered file
// means the writer changed and this reader has not been reviewed against it.
const FIELDS = [
	'result',
	'host_key_type',
	'host_key_fingerprint',
	'dmi_vendor',
	'hostname',
	'authorized_key_count',
	'growth_occurred',
	'filesystem_size_bytes',
	'reason',
] as const

const RESULTS = ['ready', 'degraded']
const GROWTH = ['yes', 'no', 'unavailable']

const integer = /^(0|[1-9][0-9]*)$/
const positive = /^[1-9][0-9]*$/

const split = (line: string) => {
	const at = line.indexOf('\t')
	return at < 0 ? undefined : [line.slice(0, at), line.slice(at + 1)]
}

/**
 * Parses the projection, failing closed. Any deviation in the schema line, the
 * line count, the field names, their order, or the documented value shapes
 * yields `invalid` — including a `machine_id` or `instance_id` line, which a v1
 * file does not contain and which this screen must never be able to render.
 */
export const parseHostState = (text: string): HostRecord => {
	const lines = text.split('\n')
	if (lines[lines.length - 1] === '') lines.pop()

	const first = split(lines[0] ?? '')
	const schema = first && first[0] === 'schema' ? first[1] : (lines[0] ?? '')

	const reject = (): HostRecord => ({ kind: 'invalid', schema })

	if (!first || first[0] !== 'schema' || first[1] !== SCHEMA) return reject()
	if (lines.length !== FIELDS.length + 1) return reject()

	const record = {} as Record<string, string>

	for (let i = 0; i < FIELDS.length; i++) {
		const pair = split(lines[i + 1])
		if (!pair || pair[0] !== FIELDS[i]) return reject()
		record[pair[0]] = pair[1]
	}

	if (!RESULTS.includes(record.result)) return reject()
	if (!GROWTH.includes(record.growth_occurred)) return reject()
	if (!integer.test(record.authorized_key_count)) return reject()

	const size = record.filesystem_size_bytes
	if (size !== 'unavailable' && !positive.test(size)) return reject()

	// The same postcondition `validate_receipt` enforces in its END block: a host
	// cannot claim it is ready while admitting it never observed its own storage.
	if (record.result === 'ready' && (record.growth_occurred === 'unavailable' || size === 'unavailable')) return reject()

	return { kind: 'ok', record: record as HostState }
}

/**
 * The boot record's hostname past the public-name rule, or undefined. One rule
 * for every use of the name: the ceremony's rpId, APP_URL, and now the URLs
 * the panel prints. A public name has a dot; a flat one (QEMU's fixture, a
 * bare test host) must never become a URL the panel vouches for — and empty
 * labels or edge dashes are not a name at all, the same refusals first boot
 * applies to the hostname it renders.
 */
export const publicName = (name: string | undefined) =>
	name !== undefined && name.includes('.') && !name.includes('..') &&
	/^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$/.test(name) &&
	!name.split('.').some(label => label.startsWith('-') || label.endsWith('-'))
		? name : undefined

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
