type Projection =
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; header: { generated: string; result: string; reason: string }; rows: string[] }

const FIELDS = ['generated', 'result', 'reason'] as const

/** Read the fixed projection header; callers validate status and remaining rows. */
export const projection = (text: string, expected: string): Projection => {
	const lines = text.split('\n')
	if (lines.at(-1) === '') lines.pop()

	const first = lines[0] ?? ''
	const schema = first.startsWith('schema\t') ? first.slice(7) : first
	const invalid = { kind: 'invalid' as const, schema }
	if (first !== `schema\t${expected}` || lines.length < 4) return invalid

	const header = { generated: '', result: '', reason: '' }
	for (let index = 0; index < FIELDS.length; index++) {
		const line = lines[index + 1]
		const at = line.indexOf('\t')
		const field = FIELDS[index]
		if (at === -1 || line.slice(0, at) !== field) return invalid
		header[field] = line.slice(at + 1)
	}
	if (!/^[1-9][0-9]*$/.test(header.generated)) return invalid

	return { kind: 'ok', header, rows: lines.slice(4) }
}
