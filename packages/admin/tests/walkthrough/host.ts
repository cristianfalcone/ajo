// A fixture host for the walkthrough: the /ajo tree the admin reads (under
// AJO_ROOT), and a fake agent on the operations FIFO that answers lifecycle,
// configuration and domain requests with the receipts and projections a host
// would publish. It stands in for the HostImage so the admin's screens can be
// driven end to end on a desktop; it is not evidence about the host.

import { randomBytes } from 'node:crypto'
import { constants, existsSync, mkdirSync, openSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { Socket } from 'node:net'
import { execFileSync } from 'node:child_process'
import { dirname, join } from 'node:path'

/** The public name the fixture host reports; App URLs derive from it. */
export const HOSTNAME = 'host.example.com'

type App = { name: string; image: string; state: 'running' | 'exited'; created: string; status: string; rss: string; cpu: string }
type Domain = { app: string; name: string; active: boolean; detail: string }
type View = { names: string[]; revision: string }

const hex = (bytes = 16) => randomBytes(bytes).toString('hex')
const now = () => Math.floor(Date.now() / 1000)

/** Writes a file the way the host publishes one: a temporary sibling, then a rename. */
const publish = (path: string, text: string) => {
	mkdirSync(dirname(path), { recursive: true })
	const temporary = join(dirname(path), `.${hex(4)}.tmp`)
	writeFileSync(temporary, text)
	renameSync(temporary, path)
}

const table = (schema: string, rows: string[][], result = 'ready') =>
	[`schema\t${schema}`, `generated\t${now()}`, `result\t${result}`, 'reason\t', ...rows.map(row => row.join('\t'))].join('\n') + '\n'

const VERSIONS: Record<string, string[]> = {
	notes: ['v1790000001', 'v1790000002', 'v1790000003'],
	shop: ['v1790000010'],
	blog: ['v1790000020'],
}

const LOG = [
	'stdout F listening on 8080',
	'stdout F GET / 200 4ms',
	'stdout F GET /items/42 200 7ms',
	'stderr F mail queue: retrying delivery to one recipient in 30s',
	'stdout F POST /items 201 12ms',
	'stdout F GET /health 200 1ms',
]

/**
 * Creates the fixture tree under `root`, which must not exist, and returns
 * the agent that answers its FIFO. `stop` closes the FIFO reader and the
 * minute's rewrites.
 */
export const world = (root: string) => {
	if (existsSync(root)) throw new Error(`The fixture root already exists: ${root}`)
	mkdirSync(root, { recursive: true })
	const state = (path: string) => join(root, 'state', path)

	const apps: App[] = [
		{ name: 'notes', image: 'localhost/notes:v1790000003', state: 'running', created: '2026-09-28 09:12:00 +0000 UTC', status: 'Up 26 hours', rss: '48212', cpu: '5120' },
		{ name: 'staging.notes', image: 'localhost/staging.notes:v1790000004', state: 'running', created: '2026-09-29 08:40:00 +0000 UTC', status: 'Up 2 hours', rss: '41020', cpu: '812' },
		{ name: 'pr-7.notes', image: 'localhost/pr-7.notes:v1790000005', state: 'running', created: '2026-09-29 09:55:00 +0000 UTC', status: 'Up 1 hour', rss: '39880', cpu: '301' },
		{ name: 'shop', image: 'localhost/shop:v1790000010', state: 'running', created: '2026-09-20 14:00:00 +0000 UTC', status: 'Up 9 days', rss: '61004', cpu: '42210' },
		{ name: 'blog', image: 'localhost/blog:v1790000020', state: 'exited', created: '2026-09-10 11:00:00 +0000 UTC', status: 'Exited (0) 3 days ago', rss: '-', cpu: '-' },
	]
	const ports: Record<string, number> = { notes: 8081, 'staging.notes': 8082, 'pr-7.notes': 8083, shop: 8084, blog: 8085 }
	const domains: Domain[] = []
	const certs = new Map<string, string>([[HOSTNAME, 'ok\tcurrent'], ...apps.map(app => [`${app.name}.${HOSTNAME}`, 'ok\tcurrent'] as [string, string])])
	const views = new Map<string, View>([
		['notes', { names: ['APP_SECRET', 'APP_URL', 'MAIL_API_KEY', 'MAIL_FROM'], revision: hex() }],
		['shop', { names: ['APP_SECRET', 'APP_URL', 'PAYMENTS_KEY'], revision: hex() }],
	])

	const writeApps = () => publish(state('apps/apps.tsv'), table('ajo.apps.state/v2', apps.map(app =>
		['app', app.name, app.image, app.state, app.created, app.status, app.rss, app.cpu])))
	const writeDomains = () => publish(state('domains/domains.tsv'), table('ajo.domains.state/v1', domains.map(row =>
		['domain', row.app, row.name, String(row.active), row.detail])))
	const writeCerts = () => publish(state('certs/certs.tsv'), table('ajo.certs.state/v1', [...certs].map(([name, value]) =>
		['cert', name, ...value.split('\t')])))
	const writeView = (app: string) => {
		const view = views.get(app)!
		publish(join(root, 'ops/config/views', `${app}.json`), JSON.stringify({
			schema: 'ajo.env.view/v1', target: app, revision: view.revision, present: true, names: [...view.names].sort(), applied: true, generated: now(),
		}) + '\n')
	}
	const receipt = (kind: string, id: string, fields: Record<string, unknown>) =>
		publish(join(root, 'ops/results', `${kind}.${id}.json`), JSON.stringify({ schema: 'ajo.receipt/v1', id, kind, generated: now(), ...fields }) + '\n')

	publish(state('host.tsv'), [
		'schema\tajo.hostimage.state/v2', 'result\tready', 'host_key_type\tssh-ed25519',
		'host_key_fingerprint\tSHA256:WALKTHROUGH_FIXTURE_HOST_KEY', `hostname\t${HOSTNAME}`, 'authorized_key_count\t1',
		'growth_occurred\tyes', 'filesystem_size_bytes\t53687091200', 'reason\t',
	].join('\n') + '\n')
	writeApps()
	writeDomains()
	writeCerts()
	publish(state('images/images.tsv'), table('ajo.images.state/v1', Object.entries(VERSIONS).flatMap(([app, tags]) =>
		tags.map((tag, index) => ['image', `localhost/${app}`, tag, `sha256:${hex(32)}`, `2026-09-${String(20 + index).padStart(2, '0')} 10:00:00 +0000 UTC`, `${40 + index} MB`]))))
	publish(state('ports/ports.tsv'), table('ajo.ports.state/v1', Object.entries(ports).map(([app, port]) => ['port', app, String(port)])))
	publish(state('data/data.tsv'), table('ajo.data.state/v1', [
		['data', 'notes', '.', '2097152', '48', String(now()), 'complete'],
		['data', 'notes', 'db', '1835008', '3', String(now()), 'complete'],
		['data', 'shop', '.', '8388608', '210', String(now()), 'complete'],
	]))
	publish(state('previews/previews.tsv'), table('ajo.previews.state/v1', [['preview', 'pr-7.notes', String(now() - 3600), String(now() + 6 * 86400)]]))
	publish(state('security/security.tsv'), table('ajo.security.state/v1', []))
	publish(state('backup/last.tsv'), table('ajo.backup.state/v1', [
		['backup', 'notes', String(now() - 7200), '1048576', hex(32), 'ok'],
		['backup', 'shop', String(now() - 7200), '4194304', hex(32), 'ok'],
	], 'ok'))
	const sweep = () => publish(state('contain/last.tsv'), table('ajo.contain.state/v1', [['contained', '5']], 'ok'))
	sweep()
	for (const app of apps) {
		const lines = LOG.map((line, index) => `2026-09-29T10:${String(index).padStart(2, '0')}:00.000000000+00:00 ${line}`)
		publish(join(root, 'logs', app.name, 'ctr.log'), lines.join('\n') + '\n')
	}
	for (const app of views.keys()) writeView(app)
	mkdirSync(join(root, 'ops/results'), { recursive: true })
	mkdirSync(join(root, 'ops/config/requests'), { recursive: true, mode: 0o700 })
	mkdirSync(join(root, 'data'), { recursive: true })
	const fifo = join(root, 'ops/requests')
	execFileSync('mkfifo', ['-m', '0600', fifo])

	const lifecycle = (id: string, verb: string, name: string, arg?: string) => {
		const app = apps.find(row => row.name === name)
		const answer = (state: string, detail: string) => receipt('ops', id, { target: name, state, detail, operation: verb })
		if (verb === 'update') return answer('succeeded', 'no_findings')
		if (!app) return answer('refused', 'target_missing')
		if (verb === 'activate') {
			if (!VERSIONS[name]?.includes(arg ?? '')) return answer('refused', 'image_unknown')
			app.image = `localhost/${name}:${arg}`
		}
		if (verb === 'remove') apps.splice(apps.indexOf(app), 1)
		else if (verb === 'stop') Object.assign(app, { state: 'exited', status: 'Exited (0) just now', rss: '-', cpu: '-' })
		else Object.assign(app, { state: 'running', status: 'Up 1 second', rss: '40960', cpu: '1' })
		writeApps()
		answer('succeeded', 'completed')
	}

	// The request file holds values: read it, apply only its names, delete it.
	const configure = (id: string, target: string) => {
		const path = join(root, 'ops/config/requests', `${id}.json`)
		const request = JSON.parse(readFileSync(path, 'utf8')) as { revision: string; set: { name: string }[]; remove: string[] }
		rmSync(path)
		const view = views.get(target) ?? { names: [], revision: '' }
		if (request.revision !== view.revision) return receipt('config', id, { target, state: 'refused', detail: 'configuration_changed' })
		const names = new Set(view.names)
		for (const { name } of request.set) names.add(name)
		for (const name of request.remove) names.delete(name)
		views.set(target, { names: [...names], revision: hex() })
		writeView(target)
		receipt('config', id, { target, state: 'succeeded', detail: 'applied' })
	}

	const domain = (id: string, operation: string, app: string, name: string) => {
		const answer = (state: string, detail: string, extra: Record<string, unknown> = {}) =>
			receipt('domain', id, { target: app, state, detail, operation, domain: name, ...extra })
		const row = domains.find(entry => entry.name === name)
		if (operation === 'add') {
			if (!row) domains.push({ app, name, active: false, detail: 'awaiting_txt' })
			writeDomains()
			return answer('pending', 'awaiting_txt', { challenge: hex(20), expires: now() + 3600 })
		}
		if (!row || row.app !== app) return answer('refused', 'domain_unknown')
		if (operation === 'check') {
			row.active = true
			row.detail = 'active'
			certs.set(name, 'ok\tcurrent')
			writeCerts()
			writeDomains()
			return answer('succeeded', 'active')
		}
		domains.splice(domains.indexOf(row), 1)
		certs.delete(name)
		writeCerts()
		writeDomains()
		answer('succeeded', 'removed')
	}

	// O_RDWR keeps a writer open, so the reader never sees end of file between requests.
	const reader = new Socket({ fd: openSync(fifo, constants.O_RDWR | constants.O_NONBLOCK), readable: true, writable: false })
	let buffer = ''
	reader.setEncoding('utf8')
	reader.on('data', (chunk: string) => {
		buffer += chunk
		for (let end = buffer.indexOf('\n'); end >= 0; end = buffer.indexOf('\n')) {
			const [schema, id, ...rest] = buffer.slice(0, end).split('\t')
			buffer = buffer.slice(end + 1)
			// The host answers after it worked, never inside the admin's request.
			setTimeout(() => {
				if (schema === 'ajo.ops.request/v1') lifecycle(id, rest[0], rest[1], rest[2])
				else if (schema === 'ajo.env.request/v1') configure(id, rest[0])
				else if (schema === 'ajo.domain.request/v1') domain(id, rest[0], rest[1], rest[2])
			}, 400)
		}
	})

	// The host rewrites its Apps and runs its containment sweep once a minute;
	// the admin raises an alert when either is five minutes old, which a run
	// outlasts, so the fixture keeps them current as a healthy host does.
	const minute = setInterval(() => {
		writeApps()
		sweep()
	}, 60_000)

	return {
		stop: () => {
			clearInterval(minute)
			reader.destroy()
		},
	}
}
