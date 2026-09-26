// Parse the apps projection without host I/O; this module is client-safe.

import { table, type Projection, type Table } from './projection'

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
export type AppsState = Table<AppRow>
export type AppsRecord = Projection<AppsState>

/** The schema line the projection writes. A different value is a different contract. */
export const APPS_SCHEMA = 'ajo.apps.state/v2'

// The podman grammar apps-projection.sh enforces: hand-made containers are listed too.
const NAME = /^[A-Za-z0-9][A-Za-z0-9_.-]*$/
const counted = /^(0|[1-9][0-9]*)$/

// `-` is the host saying it could not measure; anything else must be an
// honest number. Both or neither would be a nicer invariant than the writer
// holds, so it is not invented here.
const measure = (field: string) => field === '-' ? undefined : counted.test(field) ? Number(field) : null

// A degraded projection lists no apps: the writer never got far enough to know any.
export const parseAppsState = (text: string): AppsRecord => table(text, APPS_SCHEMA, {
	results: ['ready', 'degraded'],
	fields: { app: 8 },
	empty: true,
	row: ([, name, image, state, created, status, rss, cpu]) => {
		if (!NAME.test(name) || image === '' || state === '' || created === '' || status === '') return undefined
		const row = { name, image, state, created, status, rss: measure(rss), cpu: measure(cpu) }
		return row.rss === null || row.cpu === null ? undefined : row as AppRow
	},
})
