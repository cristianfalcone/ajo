// Pure parser for the previews projection (`ajo.previews.state/v1`): what
// the daily sweep left alive, one row per preview with the epoch its last
// deploy landed and the epoch it expires. The retirement itself is the
// host's; what the admin owes is the 24-hour warning, and this file is
// where it learns who is about to go.

/** One living preview: its name, its last deploy, and its appointment. */
export type PreviewRow = {
	name: string
	deployed: number
	expires: number
}

/** The `ajo.previews.state/v1` projection, parsed whole. */
export type PreviewsState = {
	generated: number
	result: string
	reason: string
	previews: PreviewRow[]
}

export type PreviewsRecord =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; record: PreviewsState }

export const PREVIEWS_SCHEMA = 'ajo.previews.state/v1'

const HEADER = ['schema', 'generated', 'result', 'reason']
const RESULTS = ['ready', 'degraded']
const positive = /^[1-9][0-9]*$/
// A preview name is exactly `<label>.<app>`: the dot is what makes it a
// preview, and staging never appears here — staging does not expire.
const NAME = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/

const split = (line: string): [string, string] | undefined => {
	const at = line.indexOf('\t')
	return at === -1 ? undefined : [line.slice(0, at), line.slice(at + 1)]
}

export const parsePreviewsState = (text: string): PreviewsRecord => {
	const lines = text.split('\n')
	if (lines[lines.length - 1] === '') lines.pop()

	const first = lines[0] === undefined ? undefined : split(lines[0])
	const schema = first && first[0] === 'schema' ? first[1] : (lines[0] ?? '')
	const reject = (): PreviewsRecord => ({ kind: 'invalid', schema })

	if (!first || first[0] !== 'schema' || first[1] !== PREVIEWS_SCHEMA) return reject()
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

	const seen = new Set<string>()
	const previews: PreviewRow[] = []
	for (let index = HEADER.length; index < lines.length; index++) {
		const fields = lines[index].split('\t')
		if (fields.length !== 4 || fields[0] !== 'preview') return reject()
		const [, name, deployed, expires] = fields
		if (!NAME.test(name) || name.startsWith('staging.')) return reject()
		if (!positive.test(deployed) || !positive.test(expires)) return reject()
		// An expiry at or before the deploy is not a clock, it is a bug.
		if (Number(expires) <= Number(deployed)) return reject()
		if (seen.has(name)) return reject()
		seen.add(name)
		previews.push({ name, deployed: Number(deployed), expires: Number(expires) })
	}

	return {
		kind: 'ok',
		record: {
			generated: Number(header.generated),
			result: header.result,
			reason: header.reason,
			previews,
		},
	}
}
