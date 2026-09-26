// Parse the host's named App-image inventory.

import { table, type Projection, type Table } from './projection'

/** One named image on the host. */
export type ImageRow = {
	repository: string
	tag: string
	id: string
	created: string
	size: string
}

/** One unnamed image: a predecessor some load replaced. */
export type DanglingRow = {
	id: string
	created: string
	size: string
}

/** The `ajo.images.state/v1` projection, parsed whole: named images are its
 * rows, unnamed ones travel beside them. */
export type ImagesState = Table<ImageRow> & { dangling: DanglingRow[] }
export type ImagesRecord = Projection<ImagesState>

export const IMAGES_SCHEMA = 'ajo.images.state/v1'

const REPOSITORY = /^[A-Za-z0-9][A-Za-z0-9/_.-]*$/

export const parseImagesState = (text: string): ImagesRecord => {
	const dangling: DanglingRow[] = []
	const parsed = table(text, IMAGES_SCHEMA, {
		results: ['ready', 'degraded'],
		fields: { image: 6, dangling: 4 },
		empty: true,
		row: fields => {
			if (fields.slice(1).includes('')) return undefined
			if (fields[0] === 'image') {
				const [, repository, tag, id, created, size] = fields
				return REPOSITORY.test(repository) ? { repository, tag, id, created, size } : undefined
			}
			const [, id, created, size] = fields
			dangling.push({ id, created, size })
			return null
		},
	})
	if (parsed.kind !== 'ok') return parsed
	const rows = parsed.record.rows.filter(row => row !== null)
	return { kind: 'ok', record: { ...parsed.record, rows, dangling } }
}
