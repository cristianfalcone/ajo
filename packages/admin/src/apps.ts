// Pure parser for the apps projection. Same rule as host.ts: no `node:` import
// may ever appear in this file — page.tsx imports its types, so this module
// rides into the client graph. The read lives in handler.ts.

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

/** The `ajo.apps.state/v1` projection, parsed whole. */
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

// Header field order is the contract, exactly like the host projection: a
// reordered file means the writer changed and this reader has not been
// reviewed against it.
const HEADER = ['schema', 'generated', 'result', 'reason']
const RESULTS = ['ready', 'degraded']
const positive = /^[1-9][0-9]*$/
const NAME = /^[A-Za-z0-9][A-Za-z0-9_.-]*$/

/** Split on the first tab only: keys never contain tabs, values may. */
const split = (line: string): [string, string] | undefined => {
	const at = line.indexOf('\t')
	return at === -1 ? undefined : [line.slice(0, at), line.slice(at + 1)]
}

export const parseAppsState = (text: string): AppsRecord => {
	const lines = text.split('\n')
	if (lines[lines.length - 1] === '') lines.pop()

	const first = lines[0] === undefined ? undefined : split(lines[0])
	const schema = first && first[0] === 'schema' ? first[1] : (lines[0] ?? '')
	const reject = (): AppsRecord => ({ kind: 'invalid', schema })

	if (!first || first[0] !== 'schema' || first[1] !== APPS_SCHEMA) return reject()
	if (lines.length < HEADER.length) return reject()

	const header: Record<string, string> = {}
	for (let index = 1; index < HEADER.length; index++) {
		const pair = split(lines[index])
		if (!pair || pair[0] !== HEADER[index]) return reject()
		header[pair[0]] = pair[1]
	}

	if (!positive.test(header.generated)) return reject()
	if (!RESULTS.includes(header.result)) return reject()
	// The cross-invariant the writer holds: ready carries no reason, degraded
	// carries one, and a degraded projection lists no apps — the writer never
	// got far enough to know any.
	if (header.result === 'ready' && header.reason !== '') return reject()
	if (header.result === 'degraded' && header.reason === '') return reject()

	const counted = /^(0|[1-9][0-9]*)$/
	const apps: AppRow[] = []
	for (let index = HEADER.length; index < lines.length; index++) {
		const fields = lines[index].split('\t')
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
