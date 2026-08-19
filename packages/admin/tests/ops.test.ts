// The admin's side of the typed operations channel: the client refuses what
// it can prove invalid before any filesystem is touched, writes exactly one
// well-formed line when it cannot, and parses results as fail-closed as
// every other projection parser. The FIFO itself is POSIX; on Windows the
// wire tests write through a regular file, which exercises everything except
// ENXIO — and ENXIO's mapping is asserted at the action layer by code.

import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { beforeAll, expect, test } from 'vitest'

const dir = mkdtempSync(join(tmpdir(), 'admin-ops-'))
const wire = join(dir, 'requests')
// The stand-in for the FIFO must pre-exist, as the mounted FIFO would:
// available() is an existence test, and O_WRONLY creates nothing.
writeFileSync(wire, '')

process.env.AJO_OPS_FIFO = wire
process.env.DATABASE_PATH = ':memory:'
process.env.AJO_TICK_MS = '3600000'

const ops = await import('../src/ops')
await import('../src/wares')
const handler = await import('../src/(app)/handler')
const { migrate } = await import('./database')
const database = await import('ajo-kit/database')
database.connect(':memory:')
const { db } = await import('../src/data')

beforeAll(async () => {
	await migrate(db())
	return () => rmSync(dir, { recursive: true, force: true })
})

test('the parser refuses everything that is not a well-formed result', () => {
	expect(ops.parseOpsResult('')).toMatchObject({ kind: 'invalid' })
	expect(ops.parseOpsResult('schema\tsomething/else\n')).toMatchObject({ kind: 'invalid', schema: 'something/else' })
	expect(ops.parseOpsResult('schema\tajo.ops.result/v1\ngenerated\tnope\n')).toMatchObject({ kind: 'invalid' })
	expect(ops.parseOpsResult('schema\tajo.ops.result/v1\ngenerated\t100\nstatus\tmaybe\n')).toMatchObject({ kind: 'invalid' })
	expect(ops.parseOpsResult('no tabs here')).toMatchObject({ kind: 'invalid' })
})

test('a well-formed result parses to the letter, detail included', () => {
	const parsed = ops.parseOpsResult(
		'schema\tajo.ops.result/v1\ngenerated\t1754000000\nid\tabc123\nverb\trestart\napp\tdemo\nstatus\tfailed\ndetail\texit_1 no such thing\n',
	)

	expect(parsed).toEqual({
		kind: 'ok',
		record: {
			generated: 1754000000,
			id: 'abc123',
			verb: 'restart',
			app: 'demo',
			status: 'failed',
			detail: 'exit_1 no such thing',
		},
	})
})

test('the client refuses what it can prove before touching the wire', () => {
	expect(() => ops.request('rm', 'demo')).toThrow('unknown verb')
	expect(() => ops.request('start', 'Demo!')).toThrow('invalid app name')
	expect(() => ops.request('start', '-demo')).toThrow('invalid app name')
	expect(() => ops.request('start', 'demo-')).toThrow('invalid app name')
	expect(() => ops.request('start', 'a.b.c')).toThrow('invalid app name')
	expect(() => ops.request('start', '.demo')).toThrow('invalid app name')
	expect(() => ops.request('start', 'staging.-demo')).toThrow('invalid app name')
})

// Environments are Apps with one dot -- `staging.demo`, `df7c7a.demo` --
// and the panel's verbs must reach them: the host agent accepts them, so a
// client that refuses the dot silently breaks every environment button.
test('an environment name rides the wire like any app', () => {
	writeFileSync(wire, '')
	const id = ops.request('restart', 'staging.demo')
	expect(readFileSync(wire, 'utf8')).toBe(`ajo.ops.request/v1\t${id}\trestart\tstaging.demo\n`)
})

// The argument exists for exactly one verb. A tag outside the minted shape
// is refused here, and a verb that takes no argument refuses one instead of
// silently dropping it -- a dropped argument would leave the caller
// believing it took effect.
test('activate demands a minted tag, and no other verb accepts an argument', () => {
	for (const bad of [undefined, '', 'v0', 'v01', 'latest', 'deploy', 'v1.2', 'v-1']) {
		expect(() => ops.request('activate', 'demo', bad), String(bad)).toThrow('invalid version tag')
	}
	expect(() => ops.request('restart', 'demo', 'v100')).toThrow('takes no argument')

	const id = ops.request('activate', 'demo', 'v1785757788')
	expect(readFileSync(wire, 'utf8')).toContain(`ajo.ops.request/v1\t${id}\tactivate\tdemo\tv1785757788\n`)
})

test('a valid request is one schema-lined TSV write carrying a fresh id', () => {
	// The stand-in is a regular file, so an earlier test's longer write
	// leaves a tail behind position zero; the exact-equality below needs a
	// clean slate. The real FIFO has no such memory.
	writeFileSync(wire, '')
	const id = ops.request('restart', 'demo')

	expect(id).toMatch(/^[0-9a-f]{16}$/)
	expect(readFileSync(wire, 'utf8')).toBe(`ajo.ops.request/v1\t${id}\trestart\tdemo\n`)
})

test('the operate action gates on the ability before anything else', async () => {
	try {
		await handler.actions.operate({ user: { id: 1, abilities: [] }, body: { verb: 'start', app: 'demo' } } as never)
		throw new Error('expected a refusal')
	} catch (error) {
		expect((error as { status?: number }).status).toBe(403)
	}
})

test('the operate action maps a provable mistake to a 400 that names it', async () => {
	try {
		await handler.actions.operate({ user: { id: 1, abilities: ['*'] }, body: { verb: 'rm', app: 'demo' } } as never)
		throw new Error('expected a refusal')
	} catch (error) {
		expect((error as { status?: number; message?: string }).status).toBe(400)
		expect((error as { message?: string }).message).toContain('unknown verb')
	}
})

test('the operate action returns the id the projection will answer with', async () => {
	const sent = await handler.actions.operate({
		user: { id: 1, abilities: ['*'] },
		body: { verb: 'stop', app: 'demo' },
	} as never) as { id: string }

	expect(sent.id).toMatch(/^[0-9a-f]{16}$/)
	expect(readFileSync(wire, 'utf8')).toContain(`\t${sent.id}\tstop\tdemo\n`)
})

// The typed confirmation is server-enforced: a client that renders its own
// button — or a replayed request body missing the field — never reaches the
// wire. Only remove carries this friction; the other verbs must never grow it.
test('remove without the typed name is refused before the wire, with it it rides', async () => {
	const attempt = (body: Record<string, string | undefined>) =>
		handler.actions.operate({ user: { id: 1, abilities: ['*'] }, body } as never)

	for (const body of [
		{ verb: 'remove', app: 'demo' },
		{ verb: 'remove', app: 'demo', confirm: 'demo-typo' },
		{ verb: 'remove', app: 'demo', confirm: '' },
	]) {
		try {
			await attempt(body)
			throw new Error('expected a refusal')
		} catch (error) {
			expect((error as { status?: number }).status).toBe(400)
			expect((error as { message?: string }).message).toContain('confirm')
		}
	}
	expect(readFileSync(wire, 'utf8')).not.toContain('\tremove\t')

	const sent = await attempt({ verb: 'remove', app: 'demo', confirm: 'demo' }) as { id: string }
	expect(sent.id).toMatch(/^[0-9a-f]{16}$/)
	expect(readFileSync(wire, 'utf8')).toContain(`\t${sent.id}\tremove\tdemo\n`)
})

test('the operate action carries the activate tag through, and 400s a bad one', async () => {
	const attempt = (body: Record<string, string | undefined>) =>
		handler.actions.operate({ user: { id: 1, abilities: ['*'] }, body } as never)

	try {
		await attempt({ verb: 'activate', app: 'demo', arg: 'latest' })
		throw new Error('expected a refusal')
	} catch (error) {
		expect((error as { status?: number }).status).toBe(400)
		expect((error as { message?: string }).message).toContain('version tag')
	}

	const sent = await attempt({ verb: 'activate', app: 'demo', arg: 'v100' }) as { id: string }
	expect(readFileSync(wire, 'utf8')).toContain(`\t${sent.id}\tactivate\tdemo\tv100\n`)
})
