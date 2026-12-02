// Parse preview expiry and retirement state.

import { COMPOSED } from './group'
import { table, type Projection, type Table } from './projection'

/** One living preview: its name, its last deploy, and its appointment. */
export type PreviewRow = {
	name: string
	deployed: number
	expires: number
}

/** The `ajo.previews.state/v1` projection, parsed whole. */
export type PreviewsState = Table<PreviewRow>
export type PreviewsRecord = Projection<PreviewsState>

export const PREVIEWS_SCHEMA = 'ajo.previews.state/v1'

const positive = /^[1-9][0-9]*$/

export const parsePreviewsState = (text: string): PreviewsRecord => {
	const seen = new Set<string>()
	return table(text, PREVIEWS_SCHEMA, {
		results: ['ready', 'degraded'],
		fields: { preview: 4 },
		row: ([, name, deployed, expires]) => {
			// A preview name is exactly `<label>.<app>`: the dot is what makes it a
			// preview, and staging never appears here — staging does not expire.
			if (!COMPOSED.test(name) || name.startsWith('staging.') || seen.has(name)) return undefined
			// An expiry at or before the deploy is not a clock, it is a bug.
			if (!positive.test(deployed) || !positive.test(expires) || Number(expires) <= Number(deployed)) return undefined
			seen.add(name)
			return { name, deployed: Number(deployed), expires: Number(expires) }
		},
	})
}
