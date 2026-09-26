/** A host projection is absent, unrecognized, or parsed whole: a file that
 * deviates anywhere is `invalid`, and screens treat it as absent. */
export type Projection<T> =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; record: T }

/** A header plus its rows, the shape every tabular projection parses into. */
export type Table<T> = {
	generated: number
	result: string
	reason: string
	rows: T[]
}

type Rules<T> = {
	/** Allowed results; the first is the healthy one, which carries no reason. */
	results: string[]
	/** Reason required on any other result; a non-empty reason by default. */
	reason?: RegExp
	/** Tag and exact field count, tag included, of every row kind. */
	fields: Record<string, number>
	/** An unhealthy writer never got far enough to know any rows. */
	empty?: boolean
	/** Maps one row's fields, tag included; undefined rejects the whole file. */
	row: (fields: string[]) => T | undefined
}

const HEADER = ['generated', 'result', 'reason'] as const

/** Parses the fixed header, the result and reason rules and every row, failing closed. */
export const table = <T>(text: string, schema: string, rules: Rules<T>): Projection<Table<T>> => {
	const lines = text.split('\n')
	if (lines.at(-1) === '') lines.pop()

	const first = lines[0] ?? ''
	const invalid = { kind: 'invalid' as const, schema: first.startsWith('schema\t') ? first.slice(7) : first }
	if (first !== `schema\t${schema}` || lines.length < 4) return invalid

	const header = { generated: '', result: '', reason: '' }
	for (let index = 0; index < HEADER.length; index++) {
		const line = lines[index + 1]
		const at = line.indexOf('\t')
		if (at === -1 || line.slice(0, at) !== HEADER[index]) return invalid
		header[HEADER[index]] = line.slice(at + 1)
	}
	if (!/^[1-9][0-9]*$/.test(header.generated) || !rules.results.includes(header.result)) return invalid
	const healthy = header.result === rules.results[0]
	const reasoned = rules.reason ? rules.reason.test(header.reason) : header.reason !== ''
	if (healthy ? header.reason !== '' : !reasoned) return invalid

	const rows: T[] = []
	for (const line of lines.slice(4)) {
		const fields = line.split('\t')
		if (!Object.hasOwn(rules.fields, fields[0]) || fields.length !== rules.fields[fields[0]]) return invalid
		const row = rules.row(fields)
		if (row === undefined) return invalid
		rows.push(row)
	}
	if (!healthy && rules.empty && rows.length > 0) return invalid

	return { kind: 'ok', record: { generated: Number(header.generated), result: header.result, reason: header.reason, rows } }
}
