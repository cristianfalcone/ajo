// The alert rules, pure: readings in, incidents and transitions out. No
// `node:` import may ever appear here — the Host screen imports these types,
// so this module rides into the client graph. Every read (projections,
// statfs, /proc) lives in handler.ts; every send lives in mailer.ts.
//
// The design is transitions, not conditions: a mail leaves when something
// BECOMES wrong, one more when it stops being wrong, and silence in between.
// There is deliberately no heartbeat — the Owner declined a daily "all good"
// — so the panel carries the channel's health instead, where the freshness
// chip already taught the eye to look.

import type { AppsRecord } from './apps'
import type { Memory } from './host'

/** One thing currently wrong, keyed so it can open once and close once. */
export type Incident = {
	key: string
	title: string
	detail: string
	/** Epoch ms when it opened; survives re-evaluations while active. */
	since: number
}

/** The last typed-operation result, reduced to what suppression needs. */
export type OpsSignal = {
	generated: number
	verb: string
	app: string
	status: string
}

/** Everything one evaluation looks at. The handler assembles it; tests build it inline. */
export type Reading = {
	now: number
	apps: AppsRecord
	ops?: OpsSignal
	/** Free/total bytes of the filesystem holding the data leaf. */
	disk?: { free: number; total: number }
	/** kB, as /proc/meminfo reports them. */
	memory?: Memory
}

/** What the evaluator carries between readings. */
export type AlertState = {
	incidents: Incident[]
	/** App name -> state at the previous reading: transitions need memory. */
	states: Record<string, string>
	/** Consecutive readings with memory below the floor. One bad sample is
	 * not an incident; a machine that cannot climb back out for several is. */
	starving: number
}

export const initial: AlertState = { incidents: [], states: {}, starving: 0 }

export type Evaluation = {
	state: AlertState
	opened: Incident[]
	closed: Incident[]
}

/** What the panel shows about the channel: label, last run, last outcome —
 * never the configuration, never an address beyond the subject line sent. */
export type AlertsView = {
	channel: string
	/** Epoch ms of the last evaluation; 0 before the first. */
	ran: number
	incidents: Incident[]
	/** The last send attempt, success or classified failure. This is where a
	 * broken channel becomes visible without a heartbeat mail. */
	sent?: { at: number; ok: boolean; code?: string; subject: string }
}

// Disk floors with hysteresis: open below 8% or 512 MiB, close above 12% and
// 768 MiB — a filesystem hovering at the line must not flap a mail per crossing.
const DISK_OPEN_RATIO = 0.08
const DISK_OPEN_BYTES = 512 * 1024 * 1024
const DISK_CLOSE_RATIO = 0.12
const DISK_CLOSE_BYTES = 768 * 1024 * 1024

// Memory: below 6% available for three consecutive readings opens; above 10%
// closes. Sustained, because one sample during a build spike is noise.
const MEMORY_OPEN_RATIO = 0.06
const MEMORY_CLOSE_RATIO = 0.1
const MEMORY_STRIKES = 3

// A stop or remove the operator asked for, answered ok within this window,
// is not an outage — the one mail it would send would be about their own click.
const DELIBERATE_SECONDS = 300

// The apps projection rewrites once a minute; five minutes of silence means
// the writer, not the network, stopped.
const STALE_SECONDS = 300

const megabytes = (bytes: number) => Math.round(bytes / (1024 * 1024))

const deliberate = (reading: Reading, app: string) => {
	const ops = reading.ops
	return ops !== undefined &&
		ops.app === app &&
		ops.status === 'ok' &&
		(ops.verb === 'stop' || ops.verb === 'remove') &&
		reading.now / 1000 - ops.generated < DELIBERATE_SECONDS
}

export const evaluate = (reading: Reading, previous: AlertState): Evaluation => {
	const wanted = new Map<string, Incident>()
	const open = (key: string, title: string, detail: string) => {
		const held = previous.incidents.find(incident => incident.key === key)
		wanted.set(key, held ?? { key, title, detail, since: reading.now })
	}

	// The apps projection, and the Apps in it. When the projection cannot be
	// read the App incidents are carried unchanged: no data is not the same
	// claim as "everything stopped", and the projection incident says why.
	let states = previous.states
	let starving = previous.starving

	if (reading.apps.kind === 'ok' && reading.apps.record.result === 'ready') {
		const record = reading.apps.record
		if (reading.now / 1000 - record.generated > STALE_SECONDS) {
			open('projection:apps',
				'the host stopped reporting its Apps',
				'The apps projection has not been rewritten for over five minutes. The host rewrites it once a minute; its writer, or the host itself, has stopped.')
		}

		const current: Record<string, string> = {}
		for (const app of record.apps) current[app.name] = app.state

		for (const [name, was] of Object.entries(previous.states)) {
			if (was !== 'running') continue
			const now = current[name]
			if (now === 'running') continue
			if (deliberate(reading, name)) continue
			open(`app:${name}`,
				`App ${name} is down`,
				now === undefined
					? `The host inventory no longer reports a container named ${name}. It was running at the previous reading, and no recent operator stop or remove explains it.`
					: `The host reports ${name} as "${now}". It was running at the previous reading, and no recent operator stop or remove explains it.`)
		}
		// An App already down keeps its incident until it runs again — or until
		// the operator stops or removes it on purpose, which ends the story too.
		for (const incident of previous.incidents) {
			if (!incident.key.startsWith('app:')) continue
			const name = incident.key.slice(4)
			if (current[name] !== 'running' && !deliberate(reading, name)) {
				wanted.set(incident.key, incident)
			}
		}
		states = current
	} else if (reading.apps.kind === 'ok') {
		open('projection:apps',
			'the host apps projection is degraded',
			`The host published a degraded apps projection: ${reading.apps.record.reason || '(no reason)'}. Its inventory cannot be trusted until it recovers.`)
		for (const incident of previous.incidents) {
			if (incident.key.startsWith('app:')) wanted.set(incident.key, incident)
		}
	} else {
		open('projection:apps',
			'the host apps projection is unreadable',
			reading.apps.kind === 'missing'
				? 'Nothing readable at the apps projection path. On a running host this file exists; its absence means the state mount or the host itself is gone.'
				: 'The apps projection no longer parses. The writer changed, or the file is corrupt.')
		for (const incident of previous.incidents) {
			if (incident.key.startsWith('app:')) wanted.set(incident.key, incident)
		}
	}

	// Disk, with hysteresis around the floor.
	const disk = reading.disk
	if (disk && disk.total > 0) {
		const held = previous.incidents.some(incident => incident.key === 'disk')
		const low = disk.free / disk.total < DISK_OPEN_RATIO || disk.free < DISK_OPEN_BYTES
		const recovered = disk.free / disk.total > DISK_CLOSE_RATIO && disk.free > DISK_CLOSE_BYTES
		if (low || (held && !recovered)) {
			open('disk',
				'the disk is nearly full',
				`${megabytes(disk.free)} MiB free of ${megabytes(disk.total)} MiB. SQLite must never see this filesystem fill; act before it does.`)
		}
	}

	// Memory, sustained.
	const memory = reading.memory
	if (memory && memory.total > 0) {
		const ratio = memory.available / memory.total
		starving = ratio < MEMORY_OPEN_RATIO ? starving + 1 : 0
		const held = previous.incidents.some(incident => incident.key === 'memory')
		if (starving >= MEMORY_STRIKES || (held && ratio < MEMORY_CLOSE_RATIO)) {
			open('memory',
				'the host is out of memory',
				`${Math.round(memory.available / 1024)} MiB available of ${Math.round(memory.total / 1024)} MiB, for several consecutive readings.`)
		}
	}

	const incidents = [...wanted.values()]
	const opened = incidents.filter(incident =>
		!previous.incidents.some(held => held.key === incident.key))
	const closed = previous.incidents.filter(incident => !wanted.has(incident.key))

	return { state: { incidents, states, starving }, opened, closed }
}

/** The mail for an incident opening. The subject carries the host's name so
 * one inbox can watch several hosts without opening a single message. */
export const opening = (incident: Incident, host: string) => ({
	subject: `[ajo] ${host}: ${incident.title}`,
	text: `${incident.detail}\n\nThe panel has the live view: https://${host}/\n`,
})

/** The mail for an incident closing: the one follow-up that ends the story. */
export const closing = (incident: Incident, host: string, now: number) => ({
	subject: `[ajo] ${host}: resolved: ${incident.title}`,
	text: `No longer observed, after ${Math.max(1, Math.round((now - incident.since) / 60000))} min.\n\nThe panel has the live view: https://${host}/\n`,
})
