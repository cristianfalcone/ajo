// Parse bounded data-usage measurements. Missing values stay undefined;
// partial coverage does not invalidate the independently measured total.

import { projection } from './projection'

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
export type UsageState = {
	generated: number
	result: string
	reason: string
	rows: UsageRow[]
}

export type UsageRecord =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; record: UsageState }

export const USAGE_SCHEMA = 'ajo.data.state/v1'

const RESULTS = ['ready', 'degraded']
const positive = /^[1-9][0-9]*$/
const counted = /^(0|[1-9][0-9]*)$/
// Names have at most one environment label.
const APP = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)?$/
const PATH = /^(\.|[A-Za-z0-9._-]+)$/

/** `-` is absence; anything else must be an honest number. */
const measure = (field: string, pattern: RegExp): number | undefined | null =>
	field === '-' ? undefined : pattern.test(field) ? Number(field) : null

export const parseUsageState = (text: string): UsageRecord => {
	const content = projection(text, USAGE_SCHEMA)
	if (content.kind === 'invalid') return content
	const { header } = content
	const reject = (): UsageRecord => ({ kind: 'invalid', schema: USAGE_SCHEMA })

	if (!RESULTS.includes(header.result)) return reject()
	if (header.result === 'ready' && header.reason !== '') return reject()
	if (header.result === 'degraded' && header.reason === '') return reject()

	const rows: UsageRow[] = []
	for (const line of content.rows) {
		const fields = line.split('\t')
		if (fields.length !== 7 || fields[0] !== 'data') return reject()
		const [, app, path, bytes, items, modified, coverage] = fields
		if (!APP.test(app)) return reject()
		if (!PATH.test(path)) return reject()
		if (coverage !== 'complete' && coverage !== 'partial') return reject()

		const parsedBytes = measure(bytes, counted)
		const parsedItems = measure(items, counted)
		const parsedModified = measure(modified, positive)
		if (parsedBytes === null || parsedItems === null || parsedModified === null) return reject()

		rows.push({
			app,
			path,
			bytes: parsedBytes,
			items: parsedItems,
			modified: parsedModified,
			coverage,
		})
	}
	if (header.result === 'degraded' && rows.length > 0) return reject()

	return {
		kind: 'ok',
		record: {
			generated: Number(header.generated),
			result: header.result,
			reason: header.reason,
			rows,
		},
	}
}
