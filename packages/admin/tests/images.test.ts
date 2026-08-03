// The images parser holds the projection's one moral rule: named rows carry
// their podman literals verbatim, and dangling rows carry NO name — a parser
// that attributed an unnamed image to an App would be fabricating provenance.

import { expect, test } from 'vitest'
import { parseImagesState } from '../src/images'

const header = [
	'schema\tajo.images.state/v1',
	'generated\t1785757788',
	'result\tready',
	'reason\t',
]

const state = (rows: string[]) => [...header, ...rows, ''].join('\n')

test('named and dangling rows parse to their own kinds, literals untouched', () => {
	const parsed = parseImagesState(state([
		'image\tlocalhost/demo\tdeploy\tsha256:d529dd0c6e55\t2026-08-03 09:00:00 +0000 UTC\t168 MB',
		'dangling\tsha256:aa11bb22cc33\t2026-08-01 09:00:00 +0000 UTC\t168 MB',
	]))

	expect(parsed.kind).toBe('ok')
	if (parsed.kind !== 'ok') return
	expect(parsed.record.images).toEqual([{
		repository: 'localhost/demo',
		tag: 'deploy',
		id: 'sha256:d529dd0c6e55',
		created: '2026-08-03 09:00:00 +0000 UTC',
		size: '168 MB',
	}])
	expect(parsed.record.dangling).toEqual([{
		id: 'sha256:aa11bb22cc33',
		created: '2026-08-01 09:00:00 +0000 UTC',
		size: '168 MB',
	}])
})

test('a dangling row that smuggles a name field rejects the file whole', () => {
	expect(parseImagesState(state([
		'dangling\tlocalhost/demo\tsha256:aa\t2026-08-01\t168 MB',
	]))).toMatchObject({ kind: 'invalid' })
})

test('everything malformed rejects the file whole', () => {
	for (const bad of [
		'image\tlocalhost/demo\tdeploy\tsha256:aa\t2026-08-03\t',
		'image\t\tdeploy\tsha256:aa\t2026-08-03\t168 MB',
		'image\t-bad\tdeploy\tsha256:aa\t2026-08-03\t168 MB',
		'image\tlocalhost/demo\t\tsha256:aa\t2026-08-03\t168 MB',
		'row\tlocalhost/demo\tdeploy\tsha256:aa\t2026-08-03\t168 MB',
		'dangling\tsha256:aa\t2026-08-01',
	]) {
		expect(parseImagesState(state([bad])), bad).toMatchObject({ kind: 'invalid' })
	}
	expect(parseImagesState('schema\tother/v9\n')).toMatchObject({ kind: 'invalid', schema: 'other/v9' })
})

test('a degraded projection carries a reason and no rows of either kind', () => {
	const degraded = [
		'schema\tajo.images.state/v1',
		'generated\t1785757788',
		'result\tdegraded',
		'reason\tpodman_unavailable',
		'',
	].join('\n')

	expect(parseImagesState(degraded)).toMatchObject({
		kind: 'ok',
		record: { result: 'degraded', images: [], dangling: [] },
	})
	expect(parseImagesState(`${degraded.trimEnd()}\nimage\tlocalhost/x\tdeploy\tsha256:aa\tnow\t1 MB\n`)).toMatchObject({ kind: 'invalid' })
})

test('an empty host parses ready with nothing to report', () => {
	expect(parseImagesState(state([]))).toMatchObject({
		kind: 'ok',
		record: { images: [], dangling: [] },
	})
})
