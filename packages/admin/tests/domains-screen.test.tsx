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
const request = { id: 'a'.repeat(32), operation: 'add' as const, app: 'blog', domain: 'blog.test' }
const receipt = { id: request.id, kind: 'domain' as const, operation: request.operation, target: request.app, domain: request.domain, state: 'pending', detail: 'txt_required', challenge: 'b'.repeat(64), expires: data.now + 3600, generated: data.now }

const mount = (value = data) => render(<Screen params={{}} loading={false} data={value} />, document.body)
const ssr = (value?: DomainsData) => html(<Screen params={{}} loading={false} data={value} />)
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
const settle = () => new Promise(resolve => setTimeout(resolve, 0))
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
const submit = () => element<HTMLFormElement>('dialog form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
const type = (input: HTMLInputElement, value: string) => {
	input.value = value
	input.dispatchEvent(new Event('input', { bubbles: true }))
}
beforeEach(() => {
	if (!globalThis.MutationObserver) globalThis.MutationObserver = window.MutationObserver
	document.body.textContent = ''
})
afterEach(() => { render(null, document.body); vi.unstubAllGlobals(); document.body.textContent = '' })

test('SSR lists the automatic address beside a custom domain awaiting its TXT record', () => {
	const output = ssr(data)
	expect(output).toContain('blog.test')
	expect(output).toContain('href="https://blog.panel.example.test"')
	expect(output).toContain('Visitors reach blog at')
	expect(output).toContain('Waiting for its TXT record')
	expect(output).toMatch(/Verify<span[^>]*> blog.test/)
	expect(output).not.toContain('href="https://blog.test"')
	expect(output).not.toContain('ajo-domain=')
	expect(ssr()).toContain('aria-busy="true"')
	expect(ssr()).not.toContain('No custom domains yet')
})

test('only an exact certificate with an active host row links the domain', () => {
	const active: DomainsData = { ...data, domains: { kind: 'ok', record: { generated: data.now, result: 'ready', reason: '', rows: [{ app: 'blog', name: 'blog.test', active: true, detail: 'active' }] } } }
	for (const certs of [[], [{ name: 'www.blog.test', status: 'ok' as const, detail: 'current' }], [{ name: 'blog.test', status: 'failed' as const, detail: 'no_material' }]]) {
		expect(ssr({ ...active, certs })).not.toContain('href="https://blog.test"')
	}
	const output = ssr({ ...active, certs: [{ name: 'blog.test', status: 'ok', detail: 'current' }] })
	expect(output).toContain('Connected, HTTPS enabled')
	expect(output).toContain('href="https://blog.test"')
	expect(output).not.toMatch(/Verify<span/)
})

test('Add domain sends the typed name in lowercase, then the dialog shows the exact TXT record and verifies it', async () => {
	const fetch = fetcher()
	mount({ ...data, domains: { kind: 'ok', record: { generated: data.now, result: 'ready', reason: '', rows: [] } } })
	button('Add domain').click()
	await settle()
	const field = element<HTMLInputElement>('dialog input[name="domain"]')
	expect(field.hasAttribute('autofocus')).toBe(true)
	type(field, 'Blog.Test ')
	submit()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledOnce())
	expect(posted(fetch)).toEqual({ operation: 'add', app: 'blog', domain: 'blog.test' })
	// The host's answer lands with the request in the address: the dialog stays open on the record.
	mount({ ...data, request, receipt: { kind: 'ok', record: receipt } })
	await settle()
	const dialog = element('dialog[open], dialog')
	expect(dialog.textContent).toContain('_ajo.blog.test')
	expect(dialog.textContent).toContain(`ajo-domain=${receipt.challenge}`)
	expect(dialog.textContent).toContain(new Date(receipt.expires * 1000).toISOString().slice(0, 16).replace('T', ' '))
	submit()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledTimes(2))
	expect(posted(fetch, 1)).toEqual({ operation: 'check', app: 'blog', domain: 'blog.test' })
})

test('a refused check stays in the dialog with DNS guidance, and a success closes it for the page to report', async () => {
	fetcher()
	mount({ ...data, request, receipt: { kind: 'ok', record: receipt } })
	button('Verify blog.test').click()
	await settle()
	expect(document.querySelector('dialog form')?.textContent).toContain(`ajo-domain=${receipt.challenge}`)
	submit()
	await settle()
	const check = { ...request, id: 'c'.repeat(32), operation: 'check' as const }
	mount({ ...data, request: check, receipt: { kind: 'ok', record: { ...receipt, id: check.id, operation: 'check', state: 'refused', detail: 'txt_missing' } } })
	await settle()
	const form = element('dialog form')
	expect(form.querySelector('[role="alert"]')?.textContent).toContain('No TXT record _ajo.blog.test with this value was found yet')
	expect(form.textContent).toContain(`ajo-domain=${receipt.challenge}`)
	const done = { ...check, id: 'd'.repeat(32) }
	mount({ ...data, request: done, receipt: { kind: 'ok', record: { ...receipt, id: done.id, operation: 'check', state: 'succeeded', detail: 'active' } } })
	await settle()
	expect(document.querySelector('dialog form')).toBeNull()
	expect(document.body.textContent).toContain('Domain connected.')
})

test('an expired or unknown challenge is never shown, and the dialog offers to show the current one', async () => {
	const expired = ssr({ ...data, now: receipt.expires, request, receipt: { kind: 'ok', record: receipt } })
	expect(expired).not.toContain(receipt.challenge)
	for (const kind of ['missing', 'invalid'] as const) {
		const unavailable = ssr({ ...data, request, receipt: { kind } })
		expect(unavailable).toContain('Check the result before submitting again')
		expect(unavailable).not.toContain(receipt.challenge)
	}
	const fetch = fetcher()
	mount()
	button('Verify blog.test').click()
	await settle()
	expect(element('dialog form').textContent).not.toContain('ajo-domain=')
	button('Show TXT record').click()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledOnce())
	expect(posted(fetch)).toEqual({ operation: 'add', app: 'blog', domain: 'blog.test' })
})

test('removal waits for the exact domain, survives a live payload and sends the confirmation', async () => {
	const fetch = fetcher()
	mount()
	button('Remove blog.test').click()
	await settle()
	const confirm = element<HTMLInputElement>('[aria-label="Type blog.test to confirm"]')
	expect(button('Remove domain').disabled).toBe(true)
	type(confirm, 'blog.test')
	expect(button('Remove domain').disabled).toBe(false)
	mount({ ...data, now: data.now + 5 })
	expect(element('[aria-label="Type blog.test to confirm"]')).toBe(confirm)
	button('Remove domain').click()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledOnce())
	expect(posted(fetch)).toEqual({ operation: 'remove', app: 'blog', domain: 'blog.test', confirm: 'blog.test' })
	mount({ ...data, domains: { kind: 'ok', record: { generated: data.now + 5, result: 'ready', reason: '', rows: [] } } })
	expect(document.querySelector('[aria-label="Type blog.test to confirm"]')).toBeNull()
})

test('refusals of the request stay visible, and an unmounted channel disables every change', async () => {
	vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ error: { status: 403, message: 'Session no longer authorized' } }), { status: 403, headers: { 'Content-Type': 'application/json' } })))
	mount()
	button('Add domain').click()
	await settle()
	type(element<HTMLInputElement>('dialog input[name="domain"]'), 'shop.test')
	submit()
	await vi.waitFor(() => expect(element('dialog form').textContent).toContain('Session no longer authorized'))
	mount({ ...data, operable: false })
	for (const label of ['Add domain', 'Verify blog.test', 'Remove blog.test']) expect(button(label).disabled).toBe(true)
})

test('App settings keep the automatic address alongside each custom domain', () => {
	const output = ssr({ ...data, domains: { kind: 'ok', record: { generated: data.now, result: 'ready', reason: '', rows: [
		{ app: 'blog', name: 'blog.test', active: true, detail: 'active' },
		{ app: 'blog', name: 'another.test', active: true, detail: 'active' },
	] } }, certs: [{ name: 'blog.test', status: 'ok', detail: 'current' }, { name: 'another.test', status: 'ok', detail: 'current' }] })
	expect(output).toContain('href="https://blog.panel.example.test"')
	expect(output).toContain('href="https://blog.test"')
	expect(output).toContain('href="https://another.test"')
})
