// Parse the apps projection without host I/O; this module is client-safe.

import { projection } from './projection'

/** One row of what podman reported: an App the operator runs. */
export type AppRow = {
	name: string
	image: string
	state: string
	created: string
	status: string
	/** KiB resident, summed over the container's process subtree; absent when
	 * the host could not measure (a stopped container, a vanished process). */
	rss?: number
	/** Cumulative CPU ticks (100 Hz) of the same subtree — a total since
	 * start, deliberately not a rate: a rate needs two samples and would be
	 * fabricated from one. Absent when unmeasurable. */
	cpu?: number
}

/** The `ajo.apps.state/v2` projection, parsed whole. */
export type AppsState = {
	generated: number
	result: string
	reason: string
	apps: AppRow[]
}

/**
 * Same shape as HostRecord, same reason: a projection is absent, unrecognized,
 * or parsed whole. A file that deviates anywhere is `invalid`, and the screen
 * then treats the whole inventory as absent.
 */
export type AppsRecord =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; record: AppsState }

/** The schema line the projection writes. A different value is a different contract. */
export const APPS_SCHEMA = 'ajo.apps.state/v2'

const RESULTS = ['ready', 'degraded']
const NAME = /^[A-Za-z0-9][A-Za-z0-9_.-]*$/

export const parseAppsState = (text: string): AppsRecord => {
	const content = projection(text, APPS_SCHEMA)
	if (content.kind === 'invalid') return content
	const { header } = content
	const reject = (): AppsRecord => ({ kind: 'invalid', schema: APPS_SCHEMA })

	if (!RESULTS.includes(header.result)) return reject()
	// The cross-invariant the writer holds: ready carries no reason, degraded
	// carries one, and a degraded projection lists no apps — the writer never
	// got far enough to know any.
	if (header.result === 'ready' && header.reason !== '') return reject()
	if (header.result === 'degraded' && header.reason === '') return reject()

	const counted = /^(0|[1-9][0-9]*)$/
	const apps: AppRow[] = []
	for (const line of content.rows) {
		const fields = line.split('\t')
		if (fields.length !== 8 || fields[0] !== 'app') return reject()
		const [, name, image, state, created, status, rss, cpu] = fields
		if (!NAME.test(name)) return reject()
		if (image === '' || state === '' || created === '' || status === '') return reject()
		// `-` is the host saying it could not measure; anything else must be
		// an honest number. Both or neither would be a nicer invariant than
		// the writer holds, so it is not invented here.
		if (rss !== '-' && !counted.test(rss)) return reject()
		if (cpu !== '-' && !counted.test(cpu)) return reject()
		apps.push({
			name, image, state, created, status,
			rss: rss === '-' ? undefined : Number(rss),
			cpu: cpu === '-' ? undefined : Number(cpu),
		})
	}
	if (header.result === 'degraded' && apps.length > 0) return reject()

	return {
		kind: 'ok',
		record: {
			generated: Number(header.generated),
			result: header.result,
			reason: header.reason,
			apps,
		},
	}
}
