// Parse bounded data-usage measurements. Missing values stay undefined;
// partial coverage does not invalidate the independently measured total.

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

const HEADER = ['schema', 'generated', 'result', 'reason']
const RESULTS = ['ready', 'degraded']
const positive = /^[1-9][0-9]*$/
const counted = /^(0|[1-9][0-9]*)$/
// Names have at most one environment label.
const APP = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)?$/
const PATH = /^(\.|[A-Za-z0-9._-]+)$/

const split = (line: string): [string, string] | undefined => {
	const at = line.indexOf('\t')
	return at === -1 ? undefined : [line.slice(0, at), line.slice(at + 1)]
}

/** `-` is absence; anything else must be an honest number. */
const measure = (field: string, pattern: RegExp): number | undefined | null =>
	field === '-' ? undefined : pattern.test(field) ? Number(field) : null

export const parseUsageState = (text: string): UsageRecord => {
	const lines = text.split('\n')
	if (lines[lines.length - 1] === '') lines.pop()

	const first = lines[0] === undefined ? undefined : split(lines[0])
	const schema = first && first[0] === 'schema' ? first[1] : (lines[0] ?? '')
	const reject = (): UsageRecord => ({ kind: 'invalid', schema })

	if (!first || first[0] !== 'schema' || first[1] !== USAGE_SCHEMA) return reject()
	if (lines.length < HEADER.length) return reject()

	const header: Record<string, string> = {}
	for (let index = 1; index < HEADER.length; index++) {
		const pair = split(lines[index])
		if (!pair || pair[0] !== HEADER[index]) return reject()
		header[pair[0]] = pair[1]
	}

	if (!positive.test(header.generated)) return reject()
	if (!RESULTS.includes(header.result)) return reject()
	if (header.result === 'ready' && header.reason !== '') return reject()
	if (header.result === 'degraded' && header.reason === '') return reject()

	const rows: UsageRow[] = []
	for (let index = HEADER.length; index < lines.length; index++) {
		const fields = lines[index].split('\t')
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
