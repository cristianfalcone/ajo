// Parse the host's named App-image inventory.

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

const HEADER = ['schema', 'generated', 'result', 'reason']
const RESULTS = ['ready', 'degraded']
const positive = /^[1-9][0-9]*$/
const REPOSITORY = /^[A-Za-z0-9][A-Za-z0-9/_.-]*$/

const split = (line: string): [string, string] | undefined => {
	const at = line.indexOf('\t')
	return at === -1 ? undefined : [line.slice(0, at), line.slice(at + 1)]
}

export const parseImagesState = (text: string): ImagesRecord => {
	const lines = text.split('\n')
	if (lines[lines.length - 1] === '') lines.pop()

	const first = lines[0] === undefined ? undefined : split(lines[0])
	const schema = first && first[0] === 'schema' ? first[1] : (lines[0] ?? '')
	const reject = (): ImagesRecord => ({ kind: 'invalid', schema })

	if (!first || first[0] !== 'schema' || first[1] !== IMAGES_SCHEMA) return reject()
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

	const images: ImageRow[] = []
	const dangling: DanglingRow[] = []
	for (let index = HEADER.length; index < lines.length; index++) {
		const fields = lines[index].split('\t')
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
