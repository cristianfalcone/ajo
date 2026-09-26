// Parse bounded data-usage measurements. Missing values stay undefined;
// partial coverage does not invalidate the independently measured total.

import { LISTED } from './group'
import { table, type Projection, type Table } from './projection'

/** One measured path: the App's whole leaf (`path` = '.') or one top-level entry. */
export type UsageRow = {
	app: string
	path: string
	bytes?: number
	items?: number
	modified?: number
	coverage: 'complete' | 'partial'
}

/** The `ajo.data.state/v1` projection, parsed whole. */
export type UsageState = Table<UsageRow>
export type UsageRecord = Projection<UsageState>

export const USAGE_SCHEMA = 'ajo.data.state/v1'

const positive = /^[1-9][0-9]*$/
const counted = /^(0|[1-9][0-9]*)$/
const PATH = /^(\.|[A-Za-z0-9._-]+)$/

/** `-` is absence; anything else must be an honest number. */
const measure = (field: string, pattern: RegExp): number | undefined | null =>
	field === '-' ? undefined : pattern.test(field) ? Number(field) : null

export const parseUsageState = (text: string): UsageRecord => table(text, USAGE_SCHEMA, {
	results: ['ready', 'degraded'],
	fields: { data: 7 },
	empty: true,
	row: ([, app, path, bytes, items, modified, coverage]) => {
		if (!LISTED.test(app) || !PATH.test(path) || (coverage !== 'complete' && coverage !== 'partial')) return undefined
		const row = { app, path, bytes: measure(bytes, counted), items: measure(items, counted), modified: measure(modified, positive), coverage }
		return row.bytes === null || row.items === null || row.modified === null ? undefined : row as UsageRow
	},
})
