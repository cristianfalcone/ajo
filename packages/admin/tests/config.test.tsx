// Configuration: provenance the process can prove, mounts it can test, and
// the refusal that matters — host-image facts render without values, because
// a tenant container quoting the host's TLS authority or image version would
// be inventing them. The design's mock values must never leak into the render.

import { render } from 'ajo/html'
import { afterAll, expect, test } from 'vitest'

process.env.AJO_DB = ':memory:'
// PORT is the env-provenance probe: nothing else in the suite reads it, so it
// cannot leak meaning into another test file sharing this worker.
process.env.PORT = '9999'

const config = await import('../src/(app)/config/handler')
const { default: wares } = await import('../src/(app)/config/wares')
const { default: Screen } = await import('../src/(app)/config/page')

afterAll(() => {
	delete process.env.PORT
})

type Request = Parameters<typeof config.page>[0]

test('the gate: config:manage passes, an empty ability set is refused', () => {
	const next = () => { /* reached only when admitted */ }

	expect(() => wares[0]!({ user: { id: 1, abilities: ['*'] } } as never, {} as never, next)).not.toThrow()
	try {
		wares[0]!({ user: { id: 2, abilities: [] } } as never, {} as never, next)
		throw new Error('expected a refusal')
	} catch (error) {
		expect((error as { status?: number }).status).toBe(403)
	}
})

test('every setting carries its provenance: env when deployed set it, default otherwise', async () => {
	const data = await config.page({} as Request)
	const by = new Map(data.panel.map(row => [row.key, row]))

	expect(by.get('port')).toEqual({ key: 'port', value: '9999', source: 'env' })
	expect(by.get('relying party')).toMatchObject({ value: 'localhost', source: 'default' })
	expect(by.get('database')).toMatchObject({ value: ':memory:', source: 'env' })
})

test('mounts are tested, not assumed: the absent state mount says absent', async () => {
	const data = await config.page({} as Request)
	const by = new Map(data.mounts.map(mount => [mount.path, mount.present]))

	// The database's directory exists wherever the suite runs; the host's
	// bind-mount paths do not exist on a dev machine, and must say so.
	expect(by.get('.')).toBe(true)
	expect(by.get('/ajo/state/host.tsv')).toBe(false)
	expect(by.get('/ajo/state/apps/apps.tsv')).toBe(false)
})

test('host-image facts render as not projected, never with invented values', async () => {
	const data = await config.page({} as Request)
	const html = render(<Screen params={{}} loading={false} data={data} />)

	expect([...html.matchAll(/>not projected</g)].length).toBe(3)
	expect(html).toContain('TLS authority')
	expect(html).toContain('>env<')
	expect(html).toContain('>default<')
	expect(html).toContain('>absent<')
	// The design mock's fantasy values are the regression this test names.
	expect(html).not.toContain('alpine-ajo')
	expect(html).not.toContain('let’s encrypt')
})
