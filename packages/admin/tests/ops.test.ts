// Exercise request validation, the write that is the only probe of the
// channel, and lifecycle receipts. A regular file stands in for the FIFO.

import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, expect, test, vi } from 'vitest'
import { setup } from './helpers'

vi.mock('ajo-admin-host', async importOriginal => {
	const host = await importOriginal<typeof import('ajo-admin-host')>()
	return { ...host, stat: vi.fn(host.stat) }
})

const dir = mkdtempSync(join(tmpdir(), 'admin-ops-'))
const wire = join(dir, 'ops', 'requests')
const results = join(dir, 'ops', 'results')
// The stand-in for the FIFO must pre-exist, as the mounted FIFO would:
// O_WRONLY creates nothing.
mkdirSync(results, { recursive: true })
writeFileSync(wire, '')

process.env.AJO_ROOT = dir
process.env.AJO_TICK_MS = '3600000'

const db = await setup()
const ops = await import('../src/ops')
const handler = await import('../src/(app)/handler')
const host = await import('ajo-admin-host')

afterAll(() => rmSync(dir, { recursive: true, force: true }))

const receipt = (id: string, fields: Record<string, unknown> = {}) => ({
	schema: 'ajo.receipt/v1', id, kind: 'ops', target: 'demo', state: 'succeeded', detail: '', generated: 1754000000, operation: 'restart', ...fields,
})

test('lifecycle receipts are read one per request, bound by name and kind, newest first', () => {
	const earlier = 'a'.repeat(32)
	const later = 'b'.repeat(32)
	writeFileSync(join(results, `ops.${earlier}.json`), JSON.stringify(receipt(earlier)))
	writeFileSync(join(results, `ops.${later}.json`), JSON.stringify(receipt(later, { generated: 1754000060, state: 'failed', detail: 'exit_1 no such thing' })))
	writeFileSync(join(results, 'ops.renamed.json'), JSON.stringify(receipt('other')))
	writeFileSync(join(results, 'ops.unknown.json'), JSON.stringify(receipt('unknown', { state: 'ok' })))
	writeFileSync(join(results, 'ops.torn.json'), '{"schema":')
	writeFileSync(join(results, `deploy.${earlier}.json`), JSON.stringify(receipt(earlier, { kind: 'deploy' })))
	try {
		expect(ops.receipts()).toEqual([
			receipt(later, { generated: 1754000060, state: 'failed', detail: 'exit_1 no such thing' }),
			receipt(earlier),
		])
	} finally {
		for (const name of [`ops.${earlier}`, `ops.${later}`, 'ops.renamed', 'ops.unknown', 'ops.torn', `deploy.${earlier}`]) rmSync(join(results, `${name}.json`))
	}
})

// The write itself is the probe: a stat before it can only go stale. A FIFO
// that is gone and one without a reader both refuse with 503.
test('a missing FIFO and a FIFO without a reader are 503 without a preflight', async () => {
	const operate = () => handler.actions.operate({ user: { id: 1, abilities: ['*'] }, body: { verb: 'restart', app: 'demo' } } as never)
	const stand = join(dir, 'stand-in')
	renameSync(wire, stand)
	try {
		vi.mocked(host.stat).mockClear()
		await expect(operate()).rejects.toMatchObject({ status: 503, message: 'Host operations are unavailable' })
		execFileSync('mkfifo', [wire])
		await expect(operate()).rejects.toMatchObject({ status: 503, message: 'The host agent is not listening' })
		expect(host.stat).not.toHaveBeenCalled()
	} finally {
		rmSync(wire, { force: true })
		renameSync(stand, wire)
	}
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

	expect(id).toMatch(/^[0-9a-f]{32}$/)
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

test('the operate action returns the id the receipt will answer with', async () => {
	const sent = await handler.actions.operate({
		user: { id: 1, abilities: ['*'] },
		body: { verb: 'stop', app: 'demo' },
	} as never) as { id: string }

	expect(sent.id).toMatch(/^[0-9a-f]{32}$/)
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
	expect(sent.id).toMatch(/^[0-9a-f]{32}$/)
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

// The one host-scoped verb: update targets the literal `host` and answers to
// the GLOBAL grant alone — a team claiming an App that happens to be named
// `host` holds the App, never the machine. The wire line and both refusal
// walls are pinned here; the agent enforces the same equality on its side.
test('update targets the host under the global grant, and only the host', async () => {
	const sent = await handler.actions.operate({
		user: { id: 1, abilities: ['*'] },
		body: { verb: 'update', app: 'host' },
	} as never) as { id: string }

	expect(sent.id).toMatch(/^[0-9a-f]{32}$/)
	expect(readFileSync(wire, 'utf8')).toContain(`\t${sent.id}\tupdate\thost\n`)

	try {
		await handler.actions.operate({ user: { id: 1, abilities: ['*'] }, body: { verb: 'update', app: 'demo' } } as never)
		throw new Error('expected a refusal')
	} catch (error) {
		expect((error as { status?: number }).status).toBe(400)
		expect((error as { message?: string }).message).toBe('update targets the host')
	}

	expect(() => ops.request('update', 'host', 'v1')).toThrow('update takes no argument')
	expect(() => ops.request('update', 'demo')).toThrow('update targets the host')
})

test('a team claim on a reserved App never reaches it: only the global grant operates the host\'s own Apps', async () => {
	const { team } = await import('ajo-kit-auth')
	const created = await db()
		.insertInto('users')
		.values({ email: 'hostclaim@scope.dev', name: 'Claimer', password: null, verified: null })
		.returning('id')
		.executeTakeFirstOrThrow()
	const role = await db().selectFrom('roles').select('id').where('name', '=', 'developer').executeTakeFirstOrThrow()
	const crew = await team.create('host-claimers')
	await team.join(crew, created.id, role.id)
	await team.claim(crew, 'app:admin')
	await team.claim(crew, 'app:host')

	const operations = [
		{ verb: 'stop', app: 'admin' },
		{ verb: 'restart', app: 'admin' },
		{ verb: 'remove', app: 'admin', confirm: 'admin' },
		{ verb: 'activate', app: 'admin', arg: 'v1' },
		{ verb: 'restart', app: 'staging.admin' },
		{ verb: 'start', app: 'host' },
		{ verb: 'update', app: 'host' },
	]
	for (const body of operations) {
		try {
			await handler.actions.operate({ user: { id: created.id, abilities: [] }, body } as never)
			throw new Error(`expected a refusal for ${body.verb} ${body.app}`)
		} catch (error) {
			expect((error as { status?: number }).status).toBe(403)
			expect((error as { message?: string }).message).toBe('Missing ability: apps:operate')
		}
	}

	for (const body of operations.slice(0, 4)) {
		const sent = await handler.actions.operate({ user: { id: 1, abilities: ['*'] }, body } as never) as { id: string }
		expect(sent.id).toMatch(/^[0-9a-f]{32}$/)
	}
})
