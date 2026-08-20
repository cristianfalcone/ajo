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
import type { BackupRecord } from './backup'
import type { CertsRecord } from './certs'
import type { ContainRecord } from './contain'
import type { Memory } from './host'
import type { PreviewsRecord } from './previews'
import type { SecurityRecord } from './security'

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
	/** renew-cert's per-name outcomes, republished after every run. */
	certs?: CertsRecord
	/** The daily secdb comparison: known vulnerabilities with fixes. */
	security?: SecurityRecord
	/** The containment sweep's per-run outcome, republished every minute. */
	contain?: ContainRecord
	/** The App-data backup sweep's outcome, republished after every run. */
	appBackups?: BackupRecord
	/** What the preview sweep left alive, each with its appointment. */
	previews?: PreviewsRecord
	/** When the last verified export was taken, and how old the data is —
	 * both epoch seconds, both optional: absence is honestly not knowing. */
	backup?: { taken?: number; dataBorn?: number }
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

/**
 * Revives a persisted evaluator state, fail-closed to `initial` on any
 * deviation. The state persists across deploys because incidents are
 * transitions with memory: a container replaced by a deploy must resume the
 * incidents it already announced, or every standing condition would mail its
 * opening again on every restart.
 */
export function revive(text: string | undefined): AlertState {
	if (text === undefined) return initial

	try {
		const parsed = JSON.parse(text) as AlertState

		if (typeof parsed !== 'object' || parsed === null) return initial
		if (!Array.isArray(parsed.incidents)) return initial
		if (typeof parsed.states !== 'object' || parsed.states === null || Array.isArray(parsed.states)) return initial
		if (typeof parsed.starving !== 'number' || !Number.isFinite(parsed.starving)) return initial

		const incidents = parsed.incidents.every(incident =>
			incident !== null && typeof incident === 'object' &&
			typeof incident.key === 'string' && incident.key !== '' &&
			typeof incident.title === 'string' &&
			typeof incident.detail === 'string' &&
			typeof incident.since === 'number' && Number.isFinite(incident.since))
		const states = Object.values(parsed.states).every(value => typeof value === 'string')

		if (!incidents || !states) return initial

		return {
			incidents: parsed.incidents.map(({ key, title, detail, since }) => ({ key, title, detail, since })),
			states: { ...parsed.states },
			starving: parsed.starving,
		}
	} catch {
		return initial
	}
}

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

// The daily projections (certs, security) rewrite once a day; a day plus
// slack of silence means the cron itself died — a run that never happened
// must not read as a clean bill.
const DAILY_STALE_SECONDS = 26 * 3600

// Backups are the operator's hand: an upload counts for nothing; what counts
// is what the off-host destination can open and restore. A week without one
// is the point where forgetting becomes a risk worth a mail. The same floor
// governs never-having-one: young data has nothing worth losing yet.
const BACKUP_STALE_SECONDS = 7 * 24 * 3600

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
	// The key opens once (one mail) and closes once; while it stays open the
	// WORDS refresh — a disk figure or a findings count must not freeze at
	// what it was when the incident began — but `since` survives.
	const open = (key: string, title: string, detail: string) => {
		const held = previous.incidents.find(incident => incident.key === key)
		wanted.set(key, held
			? { key, title, detail, since: held.since }
			: { key, title, detail, since: reading.now })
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

	// Certificates: renewal failing, name by name. There is no expiry
	// countdown on purpose — the admin cannot read pem files and does not
	// need to: with a working renewal certificates never approach expiry,
	// so renewal FAILING is the earlier, actionable event. A missing
	// projection is silence, not an incident (a host may predate it, or
	// have no certificate work yet); an unreadable one is drift; a stale
	// one means the daily renewal cron itself died.
	const certs = reading.certs
	if (certs && certs.kind === 'invalid') {
		open('projection:certs',
			'the certs projection no longer parses',
			'The certs projection exists but does not parse. The writer changed, or the file is corrupt; renewal outcomes are invisible until it recovers.')
	} else if (certs && certs.kind === 'ok') {
		if (reading.now / 1000 - certs.record.generated > DAILY_STALE_SECONDS) {
			open('projection:certs',
				'certificate renewal stopped running',
				'The certs projection has not been republished for over a day. renew-cert runs daily; its cron, or the host itself, has stopped — left unattended this eventually becomes an expiry.')
		}
		for (const row of certs.record.certs) {
			if (row.status !== 'failed') continue
			open(`cert:${row.name}`,
				`certificate renewal is failing for ${row.name}`,
				`renew-cert reported "${row.detail}" for ${row.name}. Nothing is down yet — the served certificate keeps working until its expiry — but every day this stays red eats into that window.`)
		}
	}

	// Known vulnerabilities: the daily secdb comparison. ONE incident for
	// the whole set — the alternative mails every count drift — opened when
	// findings appear, closed when they reach zero, words refreshing in
	// between. A degraded check is its own incident: a checker that cannot
	// see must never read as a clean bill. Missing stays silence, exactly
	// like certs: a host may predate the projection.
	const security = reading.security
	if (security && security.kind === 'invalid') {
		open('projection:security',
			'the security projection no longer parses',
			'The security projection exists but does not parse. The writer changed, or the file is corrupt; the vulnerability picture is invisible until it recovers.')
	} else if (security && security.kind === 'ok') {
		if (reading.now / 1000 - security.record.generated > DAILY_STALE_SECONDS) {
			open('projection:security',
				'the security check stopped running',
				'The security projection has not been republished for over a day. The check runs daily; its cron, or the host itself, has stopped — a run that never happened is not a clean bill.')
		}
		if (security.record.result === 'degraded') {
			open('projection:security',
				'the security check cannot see',
				`The last run published degraded: ${security.record.reason || '(no reason)'}. An unreachable or unparseable source is not a clean bill.`)
		}
		const findings = security.record.findings
		if (findings.length > 0) {
			const shown = findings.slice(0, 5)
				.map(finding => `${finding.package} ${finding.installed} -> ${finding.fixed} (${finding.advisory})`)
				.join('; ')
			open('security',
				`${findings.length} known ${findings.length === 1 ? 'vulnerability' : 'vulnerabilities'} with fixes available`,
				`${shown}${findings.length > 5 ? ` — and ${findings.length - 5} more` : ''}. The database already names the fixed versions; a rebuilt image carries them durably.`)
		}
	}

	// The containment sweep: the one guardian of the per-App memory ceiling.
	// It publishes every minute; five minutes of silence means it stopped,
	// and a failed run means tenants are running UNCONTAINED — the live
	// 2026-08-10 reboot ran exactly that way for nine minutes and only a
	// manual probe noticed. Missing stays silence: a host may predate the
	// projection.
	const contain = reading.contain
	if (contain && contain.kind === 'invalid') {
		open('projection:contain',
			'the containment projection no longer parses',
			'The containment projection exists but does not parse. The writer changed, or the file is corrupt; whether tenants are contained is invisible until it recovers.')
	} else if (contain && contain.kind === 'ok') {
		if (reading.now / 1000 - contain.record.generated > STALE_SECONDS) {
			open('projection:contain',
				'the containment sweep stopped running',
				'The containment projection has not been republished for over five minutes. The sweep runs once a minute from root’s crontab; while it is silent, newly started tenants run without their memory ceiling.')
		} else if (contain.record.result === 'failed') {
			open('projection:contain',
				'the containment sweep is failing',
				`The last run published "${contain.record.reason}" with ${contain.record.contained} contained. Tenants it could not reach are running without their memory ceiling.`)
		}
	}

	// The App-data backup sweep (L3): daily, and every run publishes. A day
	// of silence means data is aging with no copy being made; a failed run
	// names the leaves it could not archive. Missing stays silence: a host
	// may predate the projection.
	const appBackups = reading.appBackups
	if (appBackups && appBackups.kind === 'invalid') {
		open('projection:backup',
			'the backup projection no longer parses',
			'The backup projection exists but does not parse. The writer changed, or the file is corrupt; whether App data has a current copy is invisible until it recovers.')
	} else if (appBackups && appBackups.kind === 'ok') {
		if (reading.now / 1000 - appBackups.record.generated > DAILY_STALE_SECONDS) {
			open('projection:backup',
				'the App backup sweep stopped running',
				'The backup projection has not been republished for over a day. The sweep runs daily from root’s crontab; while it is silent, every App is accumulating data that exists in exactly one place.')
		} else if (appBackups.record.result === 'failed' ||
			appBackups.record.backups.some(row => row.status === 'failed')) {
			const failing = appBackups.record.backups
				.filter(row => row.status === 'failed')
				.map(row => row.app)
			open('projection:backup',
				'the App backup sweep is failing',
				failing.length
					? `The last run could not archive: ${failing.join(', ')}. Whatever those Apps hold exists in exactly one place until a run succeeds.`
					: `The last run published "${appBackups.record.reason}" and archived nothing. Every App's data exists in exactly one place until a run succeeds.`)
		}
	}

	// Previews about to expire: the 24-hour warning the design promises.
	// The mail is the warning; the panel carries the same words. A deploy
	// resets the clock and closes the incident; the retirement itself
	// removes the row, which closes it too — either way the story ends.
	// Missing/invalid/stale mirror the other daily projections.
	const previews = reading.previews
	if (previews && previews.kind === 'invalid') {
		open('projection:previews',
			'the previews projection no longer parses',
			'The previews projection exists but does not parse. The writer changed, or the file is corrupt; expiring previews are invisible until it recovers.')
	} else if (previews && previews.kind === 'ok') {
		if (reading.now / 1000 - previews.record.generated > DAILY_STALE_SECONDS) {
			open('projection:previews',
				'the preview sweep stopped running',
				'The previews projection has not been republished for over a day. The sweep runs daily; its cron, or the host itself, has stopped — expired previews are accumulating unretired.')
		}
		for (const row of previews.record.previews) {
			const left = row.expires - reading.now / 1000
			if (left > 86400 || left <= 0) continue
			open(`preview:${row.name}`,
				`preview ${row.name} expires tomorrow`,
				`About ${Math.max(1, Math.round(left / 3600))} h left. A deploy resets its seven days; otherwise the retirement is total — container, name, certificate, data.`)
		}
	}

	// The backup's age. Two ways to owe one: the last export is a week old,
	// or the data is a week old and NO export was ever taken — the worse
	// case wears the louder words. Absence of both readings is silence:
	// a host that cannot know must not guess.
	const backup = reading.backup
	if (backup) {
		const days = (seconds: number) => Math.floor((reading.now / 1000 - seconds) / 86400)
		if (backup.taken !== undefined) {
			if (reading.now / 1000 - backup.taken > BACKUP_STALE_SECONDS) {
				open('backup',
					`the last backup is ${days(backup.taken)} days old`,
					'Everything the accounts database gained since then exists in exactly one place. Run the sealed backup export, then verify the copy off-host — an upload alone is not a backup.')
			}
		} else if (backup.dataBorn !== undefined &&
			reading.now / 1000 - backup.dataBorn > BACKUP_STALE_SECONDS) {
			open('backup',
				'this host has never been backed up',
				`The accounts database is ${days(backup.dataBorn)} days old and no verified export was ever taken. Everything on it exists in exactly one place.`)
		}
	}

	// Disk, with hysteresis around the floor. The absolute floors were sized
	// for a host disk; a project-quota leaf reports its quota as the whole
	// filesystem, so each floor is capped to a fraction of the measured total
	// or an empty 512 MiB leaf would read as "nearly full" forever.
	const disk = reading.disk
	if (disk && disk.total > 0) {
		const held = previous.incidents.some(incident => incident.key === 'disk')
		const openBytes = Math.min(DISK_OPEN_BYTES, disk.total / 4)
		const closeBytes = Math.min(DISK_CLOSE_BYTES, (disk.total * 3) / 8)
		const low = disk.free / disk.total < DISK_OPEN_RATIO || disk.free < openBytes
		const recovered = disk.free / disk.total > DISK_CLOSE_RATIO && disk.free > closeBytes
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

/**
 * The receipt the sealed backup artifact writes after a verified
 * export: when the last backup was taken, or undefined for anything that
 * does not parse — a receipt that cannot be read is honestly not knowing.
 */
export const parseBackupReceipt = (text: string): number | undefined => {
	const lines = text.split('\n')
	if (lines[0] !== 'ajo.backup.receipt/v1') return undefined
	const taken = lines.find(line => line.startsWith('taken\t'))?.slice(6)
	return taken !== undefined && /^[1-9][0-9]*$/.test(taken) ? Number(taken) : undefined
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
