// Parse the host's named App-image inventory.

import { projection } from './projection'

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

/** The `ajo.images.state/v1` projection, parsed whole. */
export type ImagesState = {
	generated: number
	result: string
	reason: string
	images: ImageRow[]
	dangling: DanglingRow[]
}

export type ImagesRecord =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; record: ImagesState }

export const IMAGES_SCHEMA = 'ajo.images.state/v1'

const RESULTS = ['ready', 'degraded']
const REPOSITORY = /^[A-Za-z0-9][A-Za-z0-9/_.-]*$/

export const parseImagesState = (text: string): ImagesRecord => {
	const content = projection(text, IMAGES_SCHEMA)
	if (content.kind === 'invalid') return content
	const { header } = content
	const reject = (): ImagesRecord => ({ kind: 'invalid', schema: IMAGES_SCHEMA })

	if (!RESULTS.includes(header.result)) return reject()
	if (header.result === 'ready' && header.reason !== '') return reject()
	if (header.result === 'degraded' && header.reason === '') return reject()

	const images: ImageRow[] = []
	const dangling: DanglingRow[] = []
	for (const line of content.rows) {
		const fields = line.split('\t')
		if (fields[0] === 'image') {
			if (fields.length !== 6) return reject()
			const [, repository, tag, id, created, size] = fields
			if (!REPOSITORY.test(repository)) return reject()
			if (tag === '' || id === '' || created === '' || size === '') return reject()
			images.push({ repository, tag, id, created, size })
		} else if (fields[0] === 'dangling') {
			if (fields.length !== 4) return reject()
			const [, id, created, size] = fields
			if (id === '' || created === '' || size === '') return reject()
			dangling.push({ id, created, size })
		} else {
			return reject()
		}
	}
	if (header.result === 'degraded' && (images.length > 0 || dangling.length > 0)) return reject()

	return {
		kind: 'ok',
		record: {
			generated: Number(header.generated),
			result: header.result,
			reason: header.reason,
			images,
			dangling,
		},
	}
}
