// Configuration: provenance the process can prove, mounts it can test, and
// the refusal that matters — host-image facts render without values, because
// a tenant container quoting the host's TLS authority or image version would
// be inventing them. The design's mock values must never leak into the render.

import { existsSync, mkdirSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { render } from 'ajo/html'
import { afterAll, expect, test } from 'vitest'

// A host tree with only the data leaf: the state mounts are absent, as on a dev machine.
const root = mkdtempSync(join(tmpdir(), 'admin-config-'))
mkdirSync(join(root, 'data'))
process.env.AJO_ROOT = root
process.env.DATABASE_PATH = ':memory:'
// PORT is the env-provenance probe: nothing else in the suite reads it, so it
// cannot leak meaning into another test file sharing this worker.
process.env.PORT = '9999'

const config = await import('../src/(app)/config/handler')
const { default: wares } = await import('../src/(app)/config/wares')
const { default: Screen } = await import('../src/(app)/config/page')

afterAll(() => {
	delete process.env.PORT
	rmSync(root, { recursive: true, force: true })
})

type Request = Parameters<typeof config.page>[0]
const context = { emit: () => { /* topic sink */ } }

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

	// The data leaf exists; the state bind-mounts do not, and must say so.
	expect(by.get(join(root, 'data'))).toBe(true)
	expect(by.get(join(root, 'state/host.tsv'))).toBe(false)
	expect(by.get(join(root, 'state/apps/apps.tsv'))).toBe(false)
})

test('editable settings precede closed technical details without placeholder features', async () => {
	const data = await config.page({} as Request)
	const html = render(<Screen params={{}} loading={false} data={data} />)

	expect(html).not.toContain('not projected')
	expect(html.indexOf('Email notifications')).toBeLessThan(html.indexOf('<details'))
	expect(html).not.toMatch(/<details[^>]*\sopen(?:[\s=>])/)
	expect(html).toContain('>Set<')
	expect(html).toContain('>Default<')
	expect(html).toContain('>Absent<')
	// The design mock's fantasy values are the regression this test names.
	expect(html).not.toContain('alpine-ajo')
	expect(html).not.toContain('let’s encrypt')
})

test('the mail channel rides the payload as label and addresses, never a key', async () => {
	const data = await config.page({} as Request)

	// No file in this environment, NODE_ENV=test: the dev capture stands in.
	expect(data.mail.label).toBe('capture (dev)')
	expect(JSON.stringify(data.mail)).not.toContain('key')
})

test('the mail card renders the form, and the probe promises a real mail', async () => {
	const data = await config.page({} as Request)
	const html = render(<Screen params={{}} loading={false} data={data} />)

	expect(html).toContain('Email notifications')
	expect(html).toContain('>Save<')
	expect(html).toContain('Send a test mail')
	expect(html).toContain('Sender')
	expect(html).toContain('Recipient')
	expect(html).toContain('Your Resend API key')
})

// Before the client boots, Enter in the form submits it natively as a GET,
// and a configured channel's prefilled addresses leave Save enabled. A named
// key input would put the secret in the URL, the history and the proxy's
// access log; the client sends its own state and never reads FormData.
test('the server-rendered key input has no name, so a native submit cannot carry it', () => {
	const mail = { label: 'resend', from: 'alerts@example.test', to: 'owner@example.test' } as const
	const html = render(<Screen params={{}} loading={false} data={{ panel: [], mounts: [], mail }} />)
	const form = html.match(/<form[\s\S]*?<\/form>/)?.[0] ?? ''
	const save = form.match(/<button\b[^>]*\btype="submit"[^>]*>/)?.[0] ?? ''
	const password = form.match(/<input\b[^>]*\btype="password"[^>]*>/g) ?? []

	expect(form).toContain('value="alerts@example.test"')
	expect(save).toContain('<button')
	expect(save).not.toMatch(/\sdisabled[\s=>]/)
	expect(password).toHaveLength(1)
	expect(password[0]).not.toMatch(/\sname=/)
})

// seal() treats a string sender as a bare address, so a display name would
// fail every send: the action refuses it before anything lands.
test.each([
	{ key: 'k', from: 'Ajo <a@b.dev>', to: 'x@y.dev' },
	{ key: 'k', from: 'a@b.dev', to: 'not-an-address' },
])('the channel action refuses bad addresses with the reason, not a stack', async body => {
	try {
		await config.actions.channel({ body } as never, {} as never, context)
		throw new Error('expected a refusal')
	} catch (error) {
		expect((error as { status?: number }).status).toBe(400)
		expect((error as Error).message).toContain('bare')
	}
	expect(existsSync(join(root, 'data', 'mail.json'))).toBe(false)
})

test('the channel action cannot write where no data leaf exists, and says so', async () => {
	rmSync(join(root, 'data'), { recursive: true })
	try {
		await config.actions.channel({ body: { key: 're_1', from: 'a@b.dev', to: 'x@y.dev' } } as never, {} as never, context)
		throw new Error('expected a refusal')
	} catch (error) {
		expect((error as { status?: number }).status).toBe(400)
		expect((error as Error).message).toContain('cannot write')
	}
})
