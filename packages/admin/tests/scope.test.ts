// The tenancy boundary end to end: a developer attached through a team
// operates and sees exactly the Apps the team claims — environments ride
// with their App — while the owner's global grant passes everywhere. The
// refusals carry their exact reasons, and an App outside the claims is a
// 404, never a 403 that would confirm the name.

import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { beforeAll, expect, test } from 'vitest'
import { migrate } from './database'

const dir = mkdtempSync(join(tmpdir(), 'admin-scope-'))
const wire = join(dir, 'requests')
writeFileSync(wire, '')

const apps = join(dir, 'apps.tsv')
writeFileSync(apps, [
	'schema\tajo.apps.state/v2',
	'generated\t1786200000',
	'result\tready',
	'reason\t',
	'app\tdemo\tlocalhost/demo:v1\trunning\t2026-08-19 08:00:00 +0000 UTC\tUp 1 hour\t51200\t900',
	'app\tstaging.demo\tlocalhost/demo:v2\trunning\t2026-08-19 09:00:00 +0000 UTC\tUp 5 minutes\t40960\t100',
	'app\tblog\tlocalhost/blog:v1\trunning\t2026-08-19 08:00:00 +0000 UTC\tUp 2 hours\t20480\t300',
	'',
].join('\n'))

const ports = join(dir, 'ports.tsv')
writeFileSync(ports, [
	'schema\tajo.ports.state/v1',
	'generated\t1786200000',
	'result\tready',
	'reason\t',
	'port\tdemo\t8081',
	'port\tstaging.demo\t8082',
	'port\tblog\t8083',
	'',
].join('\n'))

process.env.AJO_OPS_FIFO = wire
process.env.AJO_APPS_FILE = apps
process.env.AJO_PORTS_FILE = ports
process.env.DATABASE_PATH = ':memory:'
process.env.AJO_TICK_MS = '3600000'

const database = await import('ajo-kit/database')
database.connect(':memory:')
const { db } = await import('../src/data')
await import('../src/wares')
const { team } = await import('ajo-kit-auth')
const host = await import('../src/(app)/handler')
const detail = await import('../src/(app)/apps/[name]/handler')

type Request = Parameters<typeof host.page>[0]

let developer: number

const failure = async (work: Promise<unknown>) => {
	try {
		await work
	} catch (error) {
		return error as { status?: number; message?: string }
	}
	throw new Error('expected a refusal')
}

beforeAll(async () => {
	await migrate(db())

	const created = await db()
		.insertInto('users')
		.values({ email: 'dev@scope.dev', name: 'Dev', password: null, verified: null })
		.returning('id')
		.executeTakeFirstOrThrow()
	developer = created.id

	const role = await db().selectFrom('roles').select(['id']).where('name', '=', 'developer').executeTakeFirstOrThrow()
	const crew = await team.create('demo-crew')
	await team.join(crew, developer, role.id)
	await team.claim(crew, 'app:demo')

	return () => rmSync(dir, { recursive: true, force: true })
})

const owner = () => ({ user: { id: 999, abilities: ['*'] }, body: {}, headers: {}, params: {} }) as unknown as Request
const scoped = () => ({ user: { id: developer, abilities: [] }, body: {}, headers: {}, params: {} }) as unknown as Request

test('a developer operates the claimed App and its environments, nothing else', async () => {
	const mine = await host.actions.operate({ ...scoped(), body: { verb: 'restart', app: 'demo' } } as never) as { id: string }
	expect(mine.id).toMatch(/^[0-9a-f]{16}$/)

	const environment = await host.actions.operate({ ...scoped(), body: { verb: 'stop', app: 'staging.demo' } } as never) as { id: string }
	expect(environment.id).toMatch(/^[0-9a-f]{16}$/)

	const refused = await failure(host.actions.operate({ ...scoped(), body: { verb: 'restart', app: 'blog' } } as never))
	expect(refused.status).toBe(403)
	expect(refused.message).toBe('Missing ability: apps:operate')
})

test('the owner operates any App through the global grant', async () => {
	const sent = await host.actions.operate({ ...owner(), body: { verb: 'restart', app: 'blog' } } as never) as { id: string }
	expect(sent.id).toMatch(/^[0-9a-f]{16}$/)
})

test('the host inventory is partitioned: claims decide what a developer sees', async () => {
	const everything = await host.page(owner())
	expect(everything.apps.kind).toBe('ok')
	if (everything.apps.kind === 'ok') {
		expect(everything.apps.record.apps.map(row => row.name)).toEqual(['demo', 'staging.demo', 'blog'])
	}

	const mine = await host.page(scoped())
	expect(mine.apps.kind).toBe('ok')
	if (mine.apps.kind === 'ok') {
		expect(mine.apps.record.apps.map(row => row.name)).toEqual(['demo', 'staging.demo'])
	}
	const registry = mine.ports
	expect(registry?.kind).toBe('ok')
	if (registry?.kind === 'ok') {
		expect(registry.record.ports.map(row => row.app)).toEqual(['demo', 'staging.demo'])
	}
})

test('an App outside the claims is a 404 for a developer, and exists for the owner', async () => {
	const hidden = await failure(detail.page({ ...scoped(), params: { name: 'blog' } } as never))
	expect(hidden.status).toBe(404)
	expect(hidden.message).toBe('No such App')

	const environment = await detail.page({ ...scoped(), params: { name: 'staging.demo' } } as never)
	expect(environment.name).toBe('staging.demo')

	const seen = await detail.page({ ...owner(), params: { name: 'blog' } } as never)
	expect(seen.name).toBe('blog')
})
