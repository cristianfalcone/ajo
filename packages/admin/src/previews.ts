// Parse preview expiry and retirement state.

import { projection } from './projection'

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

const RESULTS = ['ready', 'degraded']
const positive = /^[1-9][0-9]*$/
// A preview name is exactly `<label>.<app>`: the dot is what makes it a
// preview, and staging never appears here — staging does not expire.
const NAME = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/

export const parsePreviewsState = (text: string): PreviewsRecord => {
	const content = projection(text, PREVIEWS_SCHEMA)
	if (content.kind === 'invalid') return content
	const { header } = content
	const reject = (): PreviewsRecord => ({ kind: 'invalid', schema: PREVIEWS_SCHEMA })

	if (!RESULTS.includes(header.result)) return reject()
	if (header.result === 'ready' && header.reason !== '') return reject()
	if (header.result === 'degraded' && header.reason === '') return reject()

	const seen = new Set<string>()
	const previews: PreviewRow[] = []
	for (const line of content.rows) {
		const fields = line.split('\t')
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
