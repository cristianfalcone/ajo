// The alert rules are transitions, not conditions: a mail leaves when
// something BECOMES wrong, one more when it stops being wrong, silence in
// between. Most assertions here guard the two failure modes of any alerting
// system — noise (mailing what the operator already did on purpose, mailing
// the same outage twice) and silence (an outage that never opens).

import { describe, expect, test } from 'vitest'
import { closing, evaluate, initial, opening, parseBackupReceipt, revive, type AlertState, type Reading } from '../src/alerts'
import { parseAppsState, type AppsRecord } from '../src/apps'
import { parseCertsState } from '../src/certs'
import { parseBackupState } from '../src/backup'
import { parseContainState } from '../src/contain'
import { parsePreviewsState } from '../src/previews'
import { parseSecurityState } from '../src/security'

// Epoch ms of every reading; the projection is written 30 s before it.
const NOW = 1786200000000
const GENERATED = NOW / 1000 - 30

const projection = (rows: string[], generated = GENERATED) => {
	const parsed = parseAppsState([
		'schema\tajo.apps.state/v2',
		`generated\t${generated}`,
		'result\tready',
		'reason\t',
		...rows,
		'',
	].join('\n'))
	expect(parsed.kind).toBe('ok')
	return parsed
}

const app = (name: string, state: string) =>
	`app\t${name}\tlocalhost/${name}:v1\t${state}\t2026-08-07 12:00:00 +0000 UTC\tUp\t1024\t10`

// A healthy, empty projection by default: a reading about disk or memory
// must not drag a projection incident into its assertions.
const reading = (over: Partial<Reading> = {}): Reading => ({
	now: NOW,
	apps: projection([]) as AppsRecord,
	...over,
})

/** Runs the evaluator over a sequence of readings, returning every step. */
const run = (readings: Reading[], from: AlertState = initial) => {
	const steps = []
	let state = from
	for (const current of readings) {
		const step = evaluate(current, state)
		steps.push(step)
		state = step.state
	}
	return steps
}

describe('App transitions', () => {
	test('an App first seen stopped opens nothing: only a transition alerts', () => {
		const [step] = run([reading({ apps: projection([app('demo', 'exited')]) })])

		expect(step.opened).toEqual([])
		expect(step.state.incidents).toEqual([])
	})

	test('running to exited opens once, holds, and closes on recovery', () => {
		const steps = run([
			reading({ apps: projection([app('demo', 'running')]) }),
			reading({ apps: projection([app('demo', 'exited')]) }),
			reading({ apps: projection([app('demo', 'exited')]) }),
			reading({ apps: projection([app('demo', 'running')]) }),
		])

		expect(steps[0].opened).toEqual([])
		expect(steps[1].opened.map(incident => incident.key)).toEqual(['app:demo'])
		expect(steps[1].opened[0].title).toBe('App demo is down')
		// The second look at the same outage opens nothing new.
		expect(steps[2].opened).toEqual([])
		expect(steps[2].state.incidents.map(incident => incident.key)).toEqual(['app:demo'])
		// Recovery closes exactly the incident that opened.
		expect(steps[3].closed.map(incident => incident.key)).toEqual(['app:demo'])
		expect(steps[3].state.incidents).toEqual([])
	})

	test('a stop the operator asked for is not an outage', () => {
		const steps = run([
			reading({ apps: projection([app('demo', 'running')]) }),
			reading({
				apps: projection([app('demo', 'exited')]),
				ops: { generated: NOW / 1000 - 10, verb: 'stop', app: 'demo', status: 'ok' },
			}),
		])

		expect(steps[1].opened).toEqual([])
	})

	test('an old stop result does not excuse a fresh outage', () => {
		const steps = run([
			reading({ apps: projection([app('demo', 'running')]) }),
			reading({
				apps: projection([app('demo', 'exited')]),
				ops: { generated: NOW / 1000 - 3600, verb: 'stop', app: 'demo', status: 'ok' },
			}),
		])

		expect(steps[1].opened.map(incident => incident.key)).toEqual(['app:demo'])
	})

	test('a running App that vanishes from the inventory opens', () => {
		const steps = run([
			reading({ apps: projection([app('demo', 'running')]) }),
			reading({ apps: projection([]) }),
		])

		expect(steps[1].opened.map(incident => incident.key)).toEqual(['app:demo'])
		expect(steps[1].opened[0].detail).toContain('no longer reports')
	})

	test('removing a crashed App on purpose ends its incident', () => {
		const steps = run([
			reading({ apps: projection([app('demo', 'running')]) }),
			reading({ apps: projection([app('demo', 'exited')]) }),
			reading({
				apps: projection([]),
				ops: { generated: NOW / 1000 - 5, verb: 'remove', app: 'demo', status: 'ok' },
			}),
		])

		expect(steps[2].closed.map(incident => incident.key)).toEqual(['app:demo'])
	})
})

describe('the projection itself', () => {
	test('an unreadable projection opens its own incident and holds App state', () => {
		const steps = run([
			reading({ apps: projection([app('demo', 'running')]) }),
			reading({ apps: { kind: 'missing' } }),
		])

		expect(steps[1].opened.map(incident => incident.key)).toEqual(['projection:apps'])
		// No data is not the claim "demo stopped": the App incident set is untouched.
		expect(steps[1].state.incidents.some(incident => incident.key === 'app:demo')).toBe(false)
		expect(steps[1].state.states).toEqual({ demo: 'running' })
	})

	test('a projection five minutes stale means the writer died', () => {
		const [step] = run([
			reading({ apps: projection([app('demo', 'running')], NOW / 1000 - 400) }),
		])

		expect(step.opened.map(incident => incident.key)).toEqual(['projection:apps'])
		expect(step.opened[0].title).toContain('stopped reporting')
	})

	test('a degraded projection carries its reason into the incident', () => {
		const degraded = parseAppsState([
			'schema\tajo.apps.state/v2',
			`generated\t${GENERATED}`,
			'result\tdegraded',
			'reason\tpodman_unavailable',
			'',
		].join('\n'))
		const [step] = run([reading({ apps: degraded })])

		expect(step.opened.map(incident => incident.key)).toEqual(['projection:apps'])
		expect(step.opened[0].detail).toContain('podman_unavailable')
	})

	test('the projection recovering closes the incident', () => {
		const steps = run([
			reading({ apps: { kind: 'missing' } }),
			reading({ apps: projection([]) }),
		])

		expect(steps[1].closed.map(incident => incident.key)).toEqual(['projection:apps'])
	})
})

describe('disk, with hysteresis', () => {
	const GiB = 1024 * 1024 * 1024

	test('low disk opens; hovering above the open floor does not close; real recovery does', () => {
		const total = 10 * GiB
		const steps = run([
			reading({ disk: { free: 0.5 * GiB, total } }),
			reading({ disk: { free: 0.9 * GiB, total } }),
			reading({ disk: { free: 2 * GiB, total } }),
		])

		expect(steps[0].opened.map(incident => incident.key)).toEqual(['disk'])
		// 0.9 GiB is 9% — above the open floor, below the close floor: held.
		expect(steps[1].closed).toEqual([])
		expect(steps[1].state.incidents.map(incident => incident.key)).toEqual(['disk'])
		expect(steps[2].closed.map(incident => incident.key)).toEqual(['disk'])
	})

	test('a healthy disk never opens', () => {
		const [step] = run([reading({ disk: { free: 5 * GiB, total: 10 * GiB } })])
		expect(step.opened).toEqual([])
	})

	// A project-quota leaf reports its quota as the whole filesystem. The
	// absolute floors are capped to a fraction of that total, so an empty
	// 512 MiB leaf is healthy, a genuinely low one still opens, and the
	// close floor stays reachable inside the quota.
	test('an empty quota-sized leaf is healthy, a low one opens, recovery closes', () => {
		const MiB = 1024 * 1024
		const total = 512 * MiB
		const steps = run([
			reading({ disk: { free: 511 * MiB, total } }),
			reading({ disk: { free: 100 * MiB, total } }),
			reading({ disk: { free: 150 * MiB, total } }),
			reading({ disk: { free: 400 * MiB, total } }),
		])

		expect(steps[0].opened).toEqual([])
		expect(steps[1].opened.map(incident => incident.key)).toEqual(['disk'])
		// 150 MiB is above the capped open floor (128 MiB) but below the
		// capped close floor (192 MiB): held, not closed.
		expect(steps[2].closed).toEqual([])
		expect(steps[2].state.incidents.map(incident => incident.key)).toEqual(['disk'])
		expect(steps[3].closed.map(incident => incident.key)).toEqual(['disk'])
	})
})

describe('memory, sustained', () => {
	const memory = (available: number) => ({ available, total: 500000 })

	test('one bad sample is noise; three consecutive are an incident', () => {
		const steps = run([
			reading({ memory: memory(20000) }),
			reading({ memory: memory(20000) }),
			reading({ memory: memory(20000) }),
		])

		expect(steps[0].opened).toEqual([])
		expect(steps[1].opened).toEqual([])
		expect(steps[2].opened.map(incident => incident.key)).toEqual(['memory'])
	})

	test('a good sample between bad ones resets the count', () => {
		const steps = run([
			reading({ memory: memory(20000) }),
			reading({ memory: memory(200000) }),
			reading({ memory: memory(20000) }),
			reading({ memory: memory(20000) }),
		])

		expect(steps.flatMap(step => step.opened)).toEqual([])
	})

	test('recovery above the close floor ends it', () => {
		const steps = run([
			reading({ memory: memory(20000) }),
			reading({ memory: memory(20000) }),
			reading({ memory: memory(20000) }),
			reading({ memory: memory(200000) }),
		])

		expect(steps[3].closed.map(incident => incident.key)).toEqual(['memory'])
	})
})

describe('the containment sweep', () => {
	const contain = (over: Partial<Record<string, string>> = {}) => {
		const parsed = parseContainState([
			'schema\tajo.contain.state/v1',
			`generated\t${over.generated ?? GENERATED}`,
			`result\t${over.result ?? 'ok'}`,
			`reason\t${over.reason ?? ''}`,
			`contained\t${over.contained ?? '3'}`,
			'',
		].join('\n'))
		expect(parsed.kind).toBe('ok')
		return parsed
	}

	test('a failing sweep opens; a clean run closes', () => {
		const steps = run([
			reading({ contain: contain({ result: 'failed', reason: 'operator_listing_failed', contained: '0' }) }),
			reading({ contain: contain({ result: 'failed', reason: 'operator_listing_failed', contained: '0' }) }),
			reading({ contain: contain() }),
		])

		expect(steps[0].opened.map(incident => incident.key)).toEqual(['projection:contain'])
		expect(steps[0].opened[0].detail).toContain('operator_listing_failed')
		expect(steps[1].opened).toEqual([])
		expect(steps[2].closed.map(incident => incident.key)).toEqual(['projection:contain'])
	})

	test('five minutes of silence means the guardian stopped', () => {
		const [step] = run([reading({ contain: contain({ generated: String(NOW / 1000 - 400) }) })])
		expect(step.opened.map(incident => incident.key)).toEqual(['projection:contain'])
		expect(step.opened[0].title).toContain('stopped running')
	})

	test('a clean fresh sweep opens nothing, and missing is silence', () => {
		expect(run([reading({ contain: contain() })])[0].opened).toEqual([])
		// A host may predate the projection: missing must not manufacture
		// an incident.
		expect(run([reading({ contain: { kind: 'missing' } })])[0].opened).toEqual([])
	})

	test('a projection that no longer parses is drift worth a mail', () => {
		const [step] = run([reading({ contain: { kind: 'invalid', schema: 'ajo.contain.state/v9' } })])
		expect(step.opened.map(incident => incident.key)).toEqual(['projection:contain'])
	})
})

describe('the App-data backup sweep', () => {
	const SHA = 'a'.repeat(64)
	const backups = (rows: string[], over: Partial<Record<string, string>> = {}) => {
		const parsed = parseBackupState([
			'schema\tajo.backup.state/v1',
			`generated\t${over.generated ?? GENERATED}`,
			`result\t${over.result ?? 'ok'}`,
			`reason\t${over.reason ?? ''}`,
			...rows,
			'',
		].join('\n'))
		expect(parsed.kind).toBe('ok')
		return parsed
	}

	test('a leaf the sweep could not archive opens; a clean run closes', () => {
		const steps = run([
			reading({ appBackups: backups(['backup\tdemo\t1786199000\t0\t-\tfailed']) }),
			reading({ appBackups: backups(['backup\tdemo\t1786199000\t0\t-\tfailed']) }),
			reading({ appBackups: backups([`backup\tdemo\t1786199000\t20480\t${SHA}\tok`]) }),
		])

		expect(steps[0].opened.map(incident => incident.key)).toEqual(['projection:backup'])
		expect(steps[0].opened[0].detail).toContain('demo')
		expect(steps[1].opened).toEqual([])
		expect(steps[2].closed.map(incident => incident.key)).toEqual(['projection:backup'])
	})

	test('a sweep that failed whole names its reason', () => {
		const [step] = run([reading({ appBackups: backups([], { result: 'failed', reason: 'container_listing_failed' }) })])
		expect(step.opened.map(incident => incident.key)).toEqual(['projection:backup'])
		expect(step.opened[0].detail).toContain('container_listing_failed')
	})

	test('a day of silence means data is aging with no copy', () => {
		const [step] = run([reading({ appBackups: backups([], { generated: String(NOW / 1000 - 27 * 3600) }) })])
		expect(step.opened.map(incident => incident.key)).toEqual(['projection:backup'])
		expect(step.opened[0].title).toContain('stopped running')
	})

	test('a clean fresh sweep opens nothing, and missing is silence', () => {
		expect(run([reading({ appBackups: backups([`backup\tdemo\t1786199000\t20480\t${SHA}\tok`]) })])[0].opened).toEqual([])
		// A host may predate the projection: missing must not manufacture
		// an incident.
		expect(run([reading({ appBackups: { kind: 'missing' } })])[0].opened).toEqual([])
	})

	test('a projection that no longer parses is drift worth a mail', () => {
		const [step] = run([reading({ appBackups: { kind: 'invalid', schema: 'ajo.backup.state/v9' } })])
		expect(step.opened.map(incident => incident.key)).toEqual(['projection:backup'])
	})
})

describe('certificate renewal', () => {
	const certs = (rows: string[], generated = GENERATED) => {
		const parsed = parseCertsState([
			'schema\tajo.certs.state/v1',
			`generated\t${generated}`,
			'result\tready',
			'reason\t',
			...rows,
			'',
		].join('\n'))
		expect(parsed.kind).toBe('ok')
		return parsed
	}

	test('a failing name opens; its recovery closes', () => {
		const steps = run([
			reading({ certs: certs(['cert\tdemo.canary.ajo.dev\tfailed\tacme_status_1']) }),
			reading({ certs: certs(['cert\tdemo.canary.ajo.dev\tfailed\tacme_status_1']) }),
			reading({ certs: certs(['cert\tdemo.canary.ajo.dev\tok\trenewed']) }),
		])

		expect(steps[0].opened.map(incident => incident.key)).toEqual(['cert:demo.canary.ajo.dev'])
		expect(steps[0].opened[0].detail).toContain('acme_status_1')
		expect(steps[1].opened).toEqual([])
		expect(steps[2].closed.map(incident => incident.key)).toEqual(['cert:demo.canary.ajo.dev'])
	})

	test('healthy names open nothing, and an absent projection is silence', () => {
		expect(run([reading({ certs: certs(['cert\tcanary.ajo.dev\tok\tcurrent']) })])[0].opened).toEqual([])
		// A host may predate the projection, or have no certificate work yet:
		// missing must not manufacture an incident.
		expect(run([reading({ certs: { kind: 'missing' } })])[0].opened).toEqual([])
		expect(run([reading({})])[0].opened).toEqual([])
	})

	test('a projection that no longer parses is drift worth a mail', () => {
		const [step] = run([reading({ certs: { kind: 'invalid', schema: 'ajo.certs.state/v9' } })])
		expect(step.opened.map(incident => incident.key)).toEqual(['projection:certs'])
	})

	test('a projection older than a day means the renewal cron died', () => {
		const [step] = run([
			reading({ certs: certs(['cert\tcanary.ajo.dev\tok\tcurrent'], NOW / 1000 - 27 * 3600) }),
		])

		expect(step.opened.map(incident => incident.key)).toEqual(['projection:certs'])
		expect(step.opened[0].title).toContain('stopped running')
	})
})

describe('known vulnerabilities', () => {
	const security = (rows: string[], over: { generated?: number; result?: string; reason?: string } = {}) => {
		const parsed = parseSecurityState([
			'schema\tajo.security.state/v1',
			`generated\t${over.generated ?? GENERATED}`,
			`result\t${over.result ?? 'ready'}`,
			`reason\t${over.reason ?? ''}`,
			...rows,
			'',
		].join('\n'))
		expect(parsed.kind).toBe('ok')
		return parsed
	}
	const FINDING = 'finding\tnginx\t1.30.4-r0\t1.30.5-r0\tCVE-2026-1234'

	test('findings open one incident for the set; zero closes it', () => {
		const steps = run([
			reading({ security: security([FINDING]) }),
			reading({ security: security([FINDING, 'finding\tbusybox\t1.37.0-r31\t1.37.0-r32\tCVE-2026-9999']) }),
			reading({ security: security([]) }),
		])

		expect(steps[0].opened.map(incident => incident.key)).toEqual(['security'])
		expect(steps[0].opened[0].title).toContain('1 known vulnerability')
		expect(steps[0].opened[0].detail).toContain('CVE-2026-1234')
		// A second finding arriving refreshes the words without a second
		// mail — the daily cadence would otherwise mail every count drift.
		expect(steps[1].opened).toEqual([])
		expect(steps[1].state.incidents.find(incident => incident.key === 'security')?.title)
			.toContain('2 known vulnerabilities')
		expect(steps[2].closed.map(incident => incident.key)).toEqual(['security'])
	})

	test('a clean report opens nothing, and missing is silence', () => {
		expect(run([reading({ security: security([]) })])[0].opened).toEqual([])
		expect(run([reading({ security: { kind: 'missing' } })])[0].opened).toEqual([])
	})

	// A checker that cannot see must never read as a clean bill.
	test('a degraded check is its own incident, reason verbatim', () => {
		const [step] = run([reading({ security: security([], { result: 'degraded', reason: 'source_unreachable' }) })])

		expect(step.opened.map(incident => incident.key)).toEqual(['projection:security'])
		expect(step.opened[0].detail).toContain('source_unreachable')
	})

	test('a check silent past a day means the cron died', () => {
		const [step] = run([reading({ security: security([], { generated: NOW / 1000 - 27 * 3600 }) })])

		expect(step.opened.map(incident => incident.key)).toEqual(['projection:security'])
		expect(step.opened[0].title).toContain('stopped running')
	})
})

describe('the backup age', () => {
	const DAY = 24 * 3600

	test('a fresh export is silence; a week-old one opens; a new one closes', () => {
		const steps = run([
			reading({ backup: { taken: NOW / 1000 - DAY } }),
			reading({ backup: { taken: NOW / 1000 - 9 * DAY } }),
			reading({ backup: { taken: NOW / 1000 - DAY } }),
		])

		expect(steps[0].opened).toEqual([])
		expect(steps[1].opened.map(incident => incident.key)).toEqual(['backup'])
		expect(steps[1].opened[0].title).toBe('the last backup is 9 days old')
		expect(steps[2].closed.map(incident => incident.key)).toEqual(['backup'])
	})

	test('never backed up opens once the data itself is a week old', () => {
		const [step] = run([reading({ backup: { dataBorn: NOW / 1000 - 10 * DAY } })])

		expect(step.opened.map(incident => incident.key)).toEqual(['backup'])
		expect(step.opened[0].title).toBe('this host has never been backed up')
		expect(step.opened[0].detail).toContain('10 days old')
	})

	// Young data has nothing worth losing yet, and a host that cannot know
	// must not guess: both are silence, never a manufactured incident.
	test('young data without an export, and not knowing at all, are silence', () => {
		expect(run([reading({ backup: { dataBorn: NOW / 1000 - 2 * DAY } })])[0].opened).toEqual([])
		expect(run([reading({ backup: {} })])[0].opened).toEqual([])
		expect(run([reading({})])[0].opened).toEqual([])
	})

	// A receipt beats the birth time: an old database with a fresh export
	// owes nothing.
	test('a fresh export silences old data', () => {
		const [step] = run([
			reading({ backup: { taken: NOW / 1000 - DAY, dataBorn: NOW / 1000 - 100 * DAY } }),
		])
		expect(step.opened).toEqual([])
	})
})

describe('the backup receipt parser', () => {
	test('reads the taken epoch from a well-formed receipt', () => {
		expect(parseBackupReceipt('ajo.backup.receipt/v1\ntaken\t1786500000\nbytes\t143360\nsha256\tabc\n'))
			.toBe(1786500000)
	})

	test('refuses a different schema, a missing line, or garbage', () => {
		expect(parseBackupReceipt('ajo.backup.receipt/v2\ntaken\t1786500000\n')).toBeUndefined()
		expect(parseBackupReceipt('ajo.backup.receipt/v1\nbytes\t143360\n')).toBeUndefined()
		expect(parseBackupReceipt('ajo.backup.receipt/v1\ntaken\tyesterday\n')).toBeUndefined()
		expect(parseBackupReceipt('')).toBeUndefined()
	})
})

describe('expiring previews', () => {
	const previews = (rows: string[], generated = GENERATED) => {
		const parsed = parsePreviewsState([
			'schema\tajo.previews.state/v1',
			`generated\t${generated}`,
			'result\tready',
			'reason\t',
			...rows,
			'',
		].join('\n'))
		expect(parsed.kind).toBe('ok')
		return parsed
	}
	const at = (expires: number) => `preview\tdf7c7a.blog\t${NOW / 1000 - 6 * 86400}\t${expires}`

	test('inside the last day opens the warning; a redeploy closes it', () => {
		const steps = run([
			reading({ previews: previews([at(NOW / 1000 + 3600 * 12)]) }),
			reading({ previews: previews([at(NOW / 1000 + 7 * 86400)]) }),
		])

		expect(steps[0].opened.map(incident => incident.key)).toEqual(['preview:df7c7a.blog'])
		expect(steps[0].opened[0].title).toBe('preview df7c7a.blog expires tomorrow')
		expect(steps[0].opened[0].detail).toContain('12 h')
		expect(steps[1].closed.map(incident => incident.key)).toEqual(['preview:df7c7a.blog'])
	})

	test('the retirement itself closes the warning: the row is simply gone', () => {
		const steps = run([
			reading({ previews: previews([at(NOW / 1000 + 3600)]) }),
			reading({ previews: previews([]) }),
		])

		expect(steps[1].closed.map(incident => incident.key)).toEqual(['preview:df7c7a.blog'])
	})

	test('a comfortable preview, an empty sweep, and missing are silence', () => {
		expect(run([reading({ previews: previews([at(NOW / 1000 + 5 * 86400)]) })])[0].opened).toEqual([])
		expect(run([reading({ previews: previews([]) })])[0].opened).toEqual([])
		expect(run([reading({ previews: { kind: 'missing' } })])[0].opened).toEqual([])
	})

	test('a sweep silent past a day means retirements are not happening', () => {
		const [step] = run([reading({ previews: previews([], NOW / 1000 - 27 * 3600) })])

		expect(step.opened.map(incident => incident.key)).toEqual(['projection:previews'])
		expect(step.opened[0].title).toContain('stopped running')
	})
})

describe('the letters', () => {
	const incident = { key: 'app:demo', title: 'App demo is down', detail: 'The host reports demo as "exited".', since: NOW - 120000 }

	test('opening carries the host in the subject and the panel in the body', () => {
		const letter = opening(incident, 'canary.ajo.dev')

		expect(letter.subject).toBe('[ajo] canary.ajo.dev: App demo is down')
		expect(letter.text).toContain('The host reports demo as "exited".')
		expect(letter.text).toContain('https://canary.ajo.dev/')
	})

	test('closing is the one follow-up that ends the story', () => {
		const letter = closing(incident, 'canary.ajo.dev', NOW)

		expect(letter.subject).toBe('[ajo] canary.ajo.dev: resolved: App demo is down')
		expect(letter.text).toContain('2 min')
	})
})

// The watchdog's memory crosses deploys through the data leaf: a replaced
// container revives the incidents it already announced, so a standing
// condition mails its opening exactly once — not once per redeploy. The
// canary proved the failure mode: the daily CVE incident re-mailed on every
// admin deploy because the fresh process started from the empty state.
describe('state revival', () => {
	const FINDING = 'finding\tpodman\t5.8.3-r0\t5.8.6-r0\tCVE-2026-19730'
	const security = (rows: string[]) => {
		const parsed = parseSecurityState([
			'schema\tajo.security.state/v1',
			`generated\t${Math.floor(NOW / 1000)}`,
			'result\tready',
			'reason\t',
			...rows,
			'',
		].join('\n'))
		expect(parsed.kind).toBe('ok')
		return parsed
	}

	test('a revived standing incident does not re-open on the next evaluation', () => {
		const before = run([reading({ security: security([FINDING]) })])
		expect(before[0].opened.map(incident => incident.key)).toEqual(['security'])

		const revived = revive(JSON.stringify(before[0].state))
		expect(revived.incidents.map(incident => incident.key)).toEqual(['security'])

		// The new process evaluates the same standing condition: no transition,
		// no mail, and the incident keeps its original opening time.
		const after = run([reading({ security: security([FINDING]) })], revived)
		expect(after[0].opened).toEqual([])
		expect(after[0].closed).toEqual([])
		expect(after[0].state.incidents.find(incident => incident.key === 'security')?.since)
			.toBe(before[0].state.incidents[0].since)

		// And recovery still closes it exactly once.
		const healed = run([reading({ security: security([]) })], revived)
		expect(healed[0].closed.map(incident => incident.key)).toEqual(['security'])
	})

	test('revival fails closed to the empty state on any deviation', () => {
		expect(revive(undefined)).toEqual(initial)
		expect(revive('not json')).toEqual(initial)
		expect(revive('[]')).toEqual(initial)
		expect(revive('{"incidents":{},"states":{},"starving":0}')).toEqual(initial)
		expect(revive('{"incidents":[],"states":[],"starving":0}')).toEqual(initial)
		expect(revive('{"incidents":[],"states":{},"starving":"much"}')).toEqual(initial)
		expect(revive('{"incidents":[{"key":"","title":"","detail":"","since":1}],"states":{},"starving":0}')).toEqual(initial)
		expect(revive('{"incidents":[{"key":"disk","title":"Disk","detail":"","since":"soon"}],"states":{},"starving":0}')).toEqual(initial)
		expect(revive('{"incidents":[],"states":{"demo":7},"starving":0}')).toEqual(initial)

		const kept = revive('{"incidents":[{"key":"disk","title":"Disk low","detail":"d","since":5,"extra":true}],"states":{"demo":"running"},"starving":2}')
		expect(kept).toEqual({
			incidents: [{ key: 'disk', title: 'Disk low', detail: 'd', since: 5 }],
			states: { demo: 'running' },
			starving: 2,
		})
	})
})
