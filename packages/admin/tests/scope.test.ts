// The tenancy boundary end to end: a developer attached through a team
// operates and sees exactly the Apps the team claims — environments ride
// with their App — while the owner's global grant passes everywhere. The
// refusals carry their exact reasons, and an App outside the claims is a
// 404, never a 403 that would confirm the name.

import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { beforeAll, expect, test } from 'vitest'
import { setup } from './helpers'

const dir = mkdtempSync(join(tmpdir(), 'admin-scope-'))
const at = (path: string) => { mkdirSync(dirname(join(dir, path)), { recursive: true }); return join(dir, path) }
const wire = at('ops/requests')
writeFileSync(wire, '')

const apps = at('state/apps/apps.tsv')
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

const ports = at('state/ports/ports.tsv')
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

const certs = at('state/certs/certs.tsv')
writeFileSync(certs, [
	'schema\tajo.certs.state/v1',
	'generated\t1786200000',
	'result\tready',
	'reason\t',
	'cert\tcanary.ajo.dev\tok\tcurrent',
	'cert\tdemo.canary.ajo.dev\tok\tcurrent',
	'cert\tstaging.demo.canary.ajo.dev\tok\trenewed',
	'cert\tblog.canary.ajo.dev\tfailed\tacme_status_403',
	'',
].join('\n'))

// One lifecycle receipt per request, each naming the App it operated.
const operation = (id: string, target: string) => writeFileSync(at(`ops/results/ops.${id}.json`), JSON.stringify({
	schema: 'ajo.receipt/v1', id, kind: 'ops', target, state: 'succeeded', detail: '', generated: 1786200000, operation: 'restart',
}))
operation('b'.repeat(32), 'blog')

const previews = at('state/previews/previews.tsv')
writeFileSync(previews, [
	'schema\tajo.previews.state/v1',
	'generated\t1786200000',
	'result\tready',
	'reason\t',
	'preview\tabc123.demo\t1786200000\t1786800000',
	'preview\tfee456.blog\t1786200000\t1786800000',
	'',
].join('\n'))

const backups = at('state/backup/last.tsv')
writeFileSync(backups, [
	'schema\tajo.backup.state/v1',
	'generated\t1786200000',
	'result\tok',
	'reason\t',
	`backup\tdemo\t1786200000\t2048\t${'a'.repeat(64)}\tok`,
	`backup\tblog\t1786200000\t4096\t${'b'.repeat(64)}\tok`,
	'',
].join('\n'))

const usage = at('state/data/data.tsv')
writeFileSync(usage, [
	'schema\tajo.data.state/v1',
	'generated\t1786200000',
	'result\tready',
	'reason\t',
	'data\tdemo\t.\t1024\t3\t1786200000\tcomplete',
	'data\tblog\t.\t2048\t5\t1786200000\tcomplete',
	'',
].join('\n'))

const images = at('state/images/images.tsv')
writeFileSync(images, [
	'schema\tajo.images.state/v1',
	'generated\t1786200000',
	'result\tready',
	'reason\t',
	'image\tlocalhost/demo\tv1\taaa111\t2026-08-19\t5 MB',
	'image\tlocalhost/blog\tv1\tbbb222\t2026-08-19\t5 MB',
	'dangling\tccc333\t2026-08-18\t5 MB',
	'',
].join('\n'))

// Configuration views the host publishes: a deployed App, one no container
// runs yet, a reserved name and a file that is not a view.
for (const file of ['demo.json', 'notes.json', 'admin.json', 'notes.json.new.abc123']) writeFileSync(at(`ops/config/views/${file}`), '{}')

const state = at('state/host.tsv')
writeFileSync(state, [
	'schema\tajo.hostimage.state/v2', 'result\tready', 'host_key_type\ted25519',
	'host_key_fingerprint\tSHA256:scope-test', 'hostname\tcanary.ajo.dev',
	'authorized_key_count\t1', 'growth_occurred\tno', 'filesystem_size_bytes\t1048576', 'reason\t', '',
].join('\n'))
process.env.AJO_ROOT = dir
process.env.AJO_TICK_MS = '3600000'

const db = await setup()
const { team } = await import('ajo-kit-auth')
const scope = await import('../src/scope')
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
	expect(mine.id).toMatch(/^[0-9a-f]{32}$/)

	const environment = await host.actions.operate({ ...scoped(), body: { verb: 'stop', app: 'staging.demo' } } as never) as { id: string }
	expect(environment.id).toMatch(/^[0-9a-f]{32}$/)

	const refused = await failure(host.actions.operate({ ...scoped(), body: { verb: 'restart', app: 'blog' } } as never))
	expect(refused.status).toBe(403)
	expect(refused.message).toBe('Missing ability: apps:operate')
})

test('the owner operates any App through the global grant', async () => {
	const sent = await host.actions.operate({ ...owner(), body: { verb: 'restart', app: 'blog' } } as never) as { id: string }
	expect(sent.id).toMatch(/^[0-9a-f]{32}$/)
})

test('the host inventory is partitioned: claims decide what a developer sees', async () => {
	const everything = await host.page(owner())
	expect(everything.apps.kind).toBe('ok')
	if (everything.apps.kind === 'ok') {
		expect(everything.apps.record.rows.map(row => row.name)).toEqual(['demo', 'staging.demo', 'blog'])
	}

	const mine = await host.page(scoped())
	expect(mine.apps.kind).toBe('ok')
	if (mine.apps.kind === 'ok') {
		expect(mine.apps.record.rows.map(row => row.name)).toEqual(['demo', 'staging.demo'])
	}
	const registry = mine.ports
	expect(registry?.kind).toBe('ok')
	if (registry?.kind === 'ok') {
		expect(registry.record.rows.map(row => row.app)).toEqual(['demo', 'staging.demo'])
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

test('the log tail decodes the last 64 KiB window and drops its torn first line', async () => {
	// 62-byte records put the window's first byte inside a multi-byte character.
	const message = `${'x'.repeat(22)}café ☕`
	const record = `2026-08-19T08:00:00Z stdout F ${message}\n`
	const text = record.repeat(Math.ceil(65536 / Buffer.byteLength(record)) + 1)
	writeFileSync(at('logs/blog/ctr.log'), text)
	const { log } = await detail.page({ ...owner(), params: { name: 'blog' } } as never)
	expect(log.kind).toBe('ok')
	if (log.kind === 'ok') {
		expect(log).toMatchObject({ bytes: Buffer.byteLength(text), clipped: true })
		expect(log.lines.length).toBeGreaterThan(1)
		expect(log.lines.every(line => line.text === message && line.stream === 'stdout')).toBe(true)
	}
})

test('the certs projection travels partitioned: a name serves only with its App', async () => {
	const everything = await host.page(owner())
	expect(everything.certs?.kind).toBe('ok')
	if (everything.certs?.kind === 'ok') {
		expect(everything.certs.record.rows.map(row => row.name))
			.toEqual(['canary.ajo.dev', 'demo.canary.ajo.dev', 'staging.demo.canary.ajo.dev', 'blog.canary.ajo.dev'])
	}

	const mine = await host.page(scoped())
	expect(mine.certs?.kind).toBe('ok')
	if (mine.certs?.kind === 'ok') {
		// The environment's cert rides with its App; the host's own certificate
		// and the foreign App's failure are the operator's alone.
		expect(mine.certs.record.rows.map(row => row.name)).toEqual(['demo.canary.ajo.dev', 'staging.demo.canary.ajo.dev'])
	}
})

test('a foreign operation receipt is absent for a developer, their own is present', async () => {
	const foreign = await host.page(scoped())
	expect(foreign.ops).toEqual([])

	operation('d'.repeat(32), 'staging.demo')
	const own = await host.page(scoped())
	expect(own.ops?.map(receipt => receipt.target)).toEqual(['staging.demo'])

	const audited = await host.page(owner())
	expect(audited.ops?.map(receipt => receipt.target).sort()).toEqual(['blog', 'staging.demo'])
})

test('the alerts card splits: incidents by claim, the mail channel operator-only', async () => {
	const everything = await host.page(owner())
	expect(everything.alerts?.channel).toBeDefined()

	const mine = await host.page(scoped())
	expect(mine.alerts).toBeDefined()
	expect(mine.alerts?.channel).toBeUndefined()
	expect(mine.alerts?.sent).toBeUndefined()

	const visible = new Set(['demo'])
	const kept = scope.incidents([
		{ key: 'app:staging.demo', title: 'App down', detail: '', since: 1 },
		{ key: 'cert:demo.canary.ajo.dev', title: 'Renewal failing', detail: '', since: 1 },
		{ key: 'preview:abc123.demo', title: 'Preview expiring', detail: '', since: 1 },
		{ key: 'app:blog', title: 'App down', detail: '', since: 1 },
		{ key: 'cert:blog.canary.ajo.dev', title: 'Renewal failing', detail: '', since: 1 },
		{ key: 'projection:apps', title: 'Projection stale', detail: '', since: 1 },
		{ key: 'disk', title: 'Disk low', detail: '', since: 1 },
		{ key: 'memory', title: 'Memory low', detail: '', since: 1 },
		{ key: 'security', title: 'CVEs pending', detail: '', since: 1 },
		{ key: 'backup', title: 'Backup overdue', detail: '', since: 1 },
	], visible, 'canary.ajo.dev')
	expect(kept.map(incident => incident.key))
		.toEqual(['app:staging.demo', 'cert:demo.canary.ajo.dev', 'preview:abc123.demo'])

	// The owner's undefined visibility passes the list untouched.
	expect(scope.incidents([{ key: 'disk', title: 'Disk low', detail: '', since: 1 }], undefined))
		.toEqual([{ key: 'disk', title: 'Disk low', detail: '', since: 1 }])
})

test('the App detail payload is partitioned end to end for a developer', async () => {
	const mine = await detail.page({ ...scoped(), params: { name: 'demo' } } as never)

	expect(mine.apps.kind).toBe('ok')
	if (mine.apps.kind === 'ok') {
		expect(mine.apps.record.rows.map(row => row.name)).toEqual(['demo', 'staging.demo'])
	}
	expect(mine.ops.map(receipt => receipt.target)).not.toContain('blog')
	expect(mine.usage.kind).toBe('ok')
	if (mine.usage.kind === 'ok') {
		expect(mine.usage.record.rows.map(row => row.app)).toEqual(['demo'])
	}
	expect(mine.images.kind).toBe('ok')
	if (mine.images.kind === 'ok') {
		expect(mine.images.record.rows.map(row => row.repository)).toEqual(['localhost/demo'])
		// Dangling images carry no name: nobody's, so not a developer's.
		expect(mine.images.record.dangling).toEqual([])
	}
	expect(mine.previews.kind).toBe('ok')
	if (mine.previews.kind === 'ok') {
		expect(mine.previews.record.rows.map(row => row.name)).toEqual(['abc123.demo'])
	}
	expect(mine.backups.kind).toBe('ok')
	if (mine.backups.kind === 'ok') {
		expect(mine.backups.record.rows.map(row => row.app)).toEqual(['demo'])
	}

	const everything = await detail.page({ ...owner(), params: { name: 'demo' } } as never)
	expect(everything.images.kind).toBe('ok')
	if (everything.images.kind === 'ok') {
		expect(everything.images.record.rows.map(row => row.repository))
			.toEqual(['localhost/demo', 'localhost/blog'])
		expect(everything.images.record.dangling.map(row => row.id)).toEqual(['ccc333'])
	}
})

test('the owner sees the Apps whose secrets wait for a first deployment, and names a new one', async () => {
	expect((await host.page(owner())).undeployed).toEqual(['notes'])
	expect((await host.page(scoped())).undeployed).toBeUndefined()
	// Views that cannot be listed are unknown, never an empty list.
	const views = at('ops/config/views')
	rmSync(views, { recursive: true })
	expect((await host.page(owner())).undeployed).toEqual([])
	writeFileSync(views, '')
	try { expect((await host.page(owner())).undeployed).toBeNull() }
	finally {
		rmSync(views)
		for (const file of ['demo.json', 'notes.json', 'admin.json', 'notes.json.new.abc123']) writeFileSync(at(`ops/config/views/${file}`), '{}')
	}

	expect(host.actions.prepare({ ...owner(), body: { name: 'shop' } } as never)).toEqual({ redirect: '/apps/shop/settings/secrets' })
	for (const name of ['admin', 'Shop', 'staging.shop', '../shop', 'a'.repeat(33), undefined]) {
		expect(await failure(Promise.resolve().then(() => host.actions.prepare({ ...owner(), body: { name } } as never)))).toMatchObject({ status: 400 })
	}
	expect(await failure(Promise.resolve().then(() => host.actions.prepare({ ...scoped(), body: { name: 'shop' } } as never)))).toMatchObject({ status: 403 })
})
