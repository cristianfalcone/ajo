// @vitest-environment happy-dom
import { render } from 'ajo'
import { render as html } from 'ajo/html'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import Screen from '../src/(app)/apps/[name]/settings/domains/page'
import type { DomainsData } from '../src/domains'

const data: DomainsData = {
	domains: { kind: 'ok', record: { generated: 1800000000, result: 'ready', reason: '', rows: [{ app: 'blog', name: 'blog.test', active: false, detail: 'txt_required' }] } },
	target: 'blog', defaultUrl: 'https://blog.panel.example.test', defaultServing: true, certs: [], operable: true, now: 1800000000,
}
const mount = (value = data) => render(<Screen params={{}} loading={false} data={value} />, document.body)
const element = <T extends Element>(selector: string): T => {
	const found = document.querySelector<T>(selector)
	if (!found) throw new Error(`Missing ${selector}`)
	return found
}
const button = (text: string) => {
	const found = [...document.querySelectorAll('button')].find(item => item.textContent?.trim() === text)
	if (!found) throw new Error(`Missing ${text}`)
	return found
}
const fetcher = () => {
	const fetch = vi.fn(async () => new Response('{}', { headers: { 'Content-Type': 'application/json' } }))
	vi.stubGlobal('fetch', fetch)
	return fetch
}
const posted = (fetch: ReturnType<typeof fetcher>, index = 0) => {
	const [url, init] = fetch.mock.calls[index] as unknown as [string, RequestInit]
	expect(url).toBe('?/request')
	expect(init.credentials).toBe('include')
	return JSON.parse(String(init.body))
}
beforeEach(() => {
	if (!globalThis.MutationObserver) globalThis.MutationObserver = window.MutationObserver
	document.body.textContent = ''
})
afterEach(() => { render(null, document.body); vi.unstubAllGlobals(); document.body.textContent = '' })

test('SSR separates the automatic address from a custom domain awaiting verification', () => {
	const output = html(<Screen params={{}} loading={false} data={data} />)
	expect(output).toContain('blog.test')
	expect(output).toContain('https://blog.panel.example.test')
	expect(output).toContain('Point the domain to this server')
	expect(output).toContain('Activation not confirmed')
	expect(output).toContain('DNS verification record')
	expect(output).not.toContain('Open domain')
	expect(output).not.toContain('ajo-domain=')
	expect(html(<Screen params={{}} loading={false} />)).toContain('aria-busy="true"')
	expect(html(<Screen params={{}} loading={false} />)).not.toContain('No custom domains registered for this App.')
})

test('only an exact certificate with an active host row enables the domain link', () => {
	const active: DomainsData = { ...data, domains: { kind: 'ok', record: { generated: data.now, result: 'ready', reason: '', rows: [{ app: 'blog', name: 'blog.test', active: true, detail: 'active' }] } } }
	for (const certs of [[], [{ name: 'www.blog.test', status: 'ok' as const, detail: 'current' }], [{ name: 'blog.test', status: 'failed' as const, detail: 'no_material' }]]) {
		expect(html(<Screen params={{}} loading={false} data={{ ...active, certs }} />)).not.toContain('Open domain')
	}
	const output = html(<Screen params={{}} loading={false} data={{ ...active, certs: [{ name: 'blog.test', status: 'ok', detail: 'current' }] }} />)
	expect(output).toContain('Connected · HTTPS enabled')
	expect(output).toContain('href="https://blog.test"')
	expect(output).toContain('>Open domain</a>')
	expect(output).not.toContain('>Verify domain</button>')
	expect(output).not.toContain('>Get TXT</button>')
})

test('pending private receipt renders exact TXT, expiry and honest expiration or absence', () => {
	const request = { id: 'a'.repeat(32), operation: 'add' as const, app: 'blog', domain: 'blog.test' }
	const receipt = { id: request.id, kind: 'domain' as const, operation: request.operation, target: request.app, domain: request.domain, state: 'pending', detail: 'txt_required', challenge: 'b'.repeat(64), expires: data.now + 3600, generated: data.now }
	const current: DomainsData = { ...data, request, receipt: { kind: 'ok', record: receipt } }
	const output = html(<Screen params={{}} loading={false} data={current} />)
	expect(output).toContain('_ajo.blog.test')
	expect(output).toContain(`ajo-domain=${receipt.challenge}`)
	expect(output).toContain(new Date(receipt.expires * 1000).toISOString())
	expect(output).not.toContain('Open domain')
	const expired = html(<Screen params={{}} loading={false} data={{ ...current, now: receipt.expires }} />)
	expect(expired).toContain('TXT challenge has expired')
	expect(expired).not.toContain(receipt.challenge)
	for (const kind of ['missing', 'invalid'] as const) {
		const unavailable = html(<Screen params={{}} loading={false} data={{ ...data, request, receipt: { kind } }} />)
		expect(unavailable).toContain('Check the result before submitting again')
		expect(unavailable).not.toContain(receipt.challenge)
	}
})

test('register and fresh row actions send the exact current tuple', async () => {
	const fetch = fetcher(); mount()
	expect(document.querySelector('#domain-app')).toBeNull()
	element<HTMLInputElement>('#domain-name').value = 'shop.test'
	element<HTMLFormElement>('form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledOnce())
	expect(posted(fetch)).toEqual({ operation: 'add', app: 'blog', domain: 'shop.test' })
	await vi.waitFor(() => expect(button('Get TXT').disabled).toBe(false))
	button('Get TXT').click()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledTimes(2))
	expect(posted(fetch, 1)).toEqual({ operation: 'add', app: 'blog', domain: 'blog.test' })
	await vi.waitFor(() => expect(button('Verify domain').disabled).toBe(false))
	mount({ ...data, domains: { kind: 'ok', record: { generated: data.now + 5, result: 'ready', reason: '', rows: [{ app: 'blog', name: 'new.test', active: false, detail: 'txt_required' }] } } })
	button('Verify domain').click()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledTimes(3))
	expect(posted(fetch, 2)).toEqual({ operation: 'check', app: 'blog', domain: 'new.test' })
})

test('typed retirement survives a live payload without replacing its focused input', async () => {
	const fetch = fetcher(); mount()
	button('Remove blog.test').click()
	const confirm = element<HTMLInputElement>('[aria-label="Type the domain to confirm removal"]')
	confirm.focus(); confirm.value = 'blog.test'
	confirm.dispatchEvent(new Event('input', { bubbles: true }))
	expect(button('Confirm removal').disabled).toBe(false)
	mount({ ...data, now: data.now + 5 })
	expect(element('[aria-label="Type the domain to confirm removal"]')).toBe(confirm)
	expect(document.activeElement).toBe(confirm)
	button('Confirm removal').click()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledOnce())
	expect(posted(fetch)).toEqual({ operation: 'remove', app: 'blog', domain: 'blog.test', confirm: 'blog.test' })
	mount({ ...data, domains: { kind: 'ok', record: { generated: data.now + 5, result: 'ready', reason: '', rows: [] } } })
	expect(document.body.textContent).not.toContain('Type the exact domain to confirm')
})

test('cancel resets typed confirmation, unmounted controls stay disabled, and refusals remain visible', async () => {
	vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ error: { status: 403, message: 'Session no longer authorized' } }), { status: 403, headers: { 'Content-Type': 'application/json' } })))
	mount(); button('Remove blog.test').click()
	expect(button('Confirm removal').disabled).toBe(true)
	button('Cancel').click()
	expect(document.querySelector('[aria-label="Type the domain to confirm removal"]')).toBeNull()
	button('Verify domain').click()
	await vi.waitFor(() => expect(document.body.textContent).toContain('Session no longer authorized'))
	expect(document.body.textContent).not.toContain('Open domain')
	mount({ ...data, operable: false })
	for (const label of ['Add domain', 'Get TXT', 'Verify domain', 'Remove blog.test']) expect(button(label).disabled).toBe(true)
})

test('App settings retain the automatic address alongside each custom domain', () => {
	const output = html(<Screen params={{ name: 'blog' }} loading={false} data={{ ...data, domains: { kind: 'ok', record: { generated: data.now, result: 'ready', reason: '', rows: [
		{ app: 'blog', name: 'blog.test', active: true, detail: 'active' },
		{ app: 'blog', name: 'another.test', active: true, detail: 'active' },
	] } }, certs: [{ name: 'blog.test', status: 'ok', detail: 'current' }, { name: 'another.test', status: 'ok', detail: 'current' }] }} />)
	expect(output).toContain('href="https://blog.panel.example.test"')
	expect(output).toContain('href="https://blog.test"')
	expect(output).toContain('href="https://another.test"')
	expect(output).not.toContain('domain-apps')
})
