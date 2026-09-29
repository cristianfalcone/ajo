// @vitest-environment happy-dom

import { render } from 'ajo'
import { render as html } from 'ajo/html'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import Screen from '../src/(app)/account/tokens/page'
import type { Data } from '../src/(app)/account/tokens/handler'

const id = 'a'.repeat(64)
const data: Data = {
	apps: ['blog'],
	tokens: [{
		id, name: 'CI deployment', subject: 'app:blog',
		created: '2026-09-01T00:00:00.000Z', expiry: '2026-11-30T00:00:00.000Z', last: null,
	}],
}

const mount = (payload = data) => render(<Screen params={{}} loading={false} data={payload} />, document.body)

const element = <T extends Element>(selector: string): T => {
	const found = document.querySelector<T>(selector)
	if (!found) throw new Error(`Missing element: ${selector}`)
	return found
}

const button = (label: string) => {
	const found = [...document.querySelectorAll('button')].find(button => button.textContent?.trim() === label)
	if (!found) throw new Error(`Missing button: ${label}`)
	return found
}

beforeEach(() => {
	if (!globalThis.MutationObserver) globalThis.MutationObserver = window.MutationObserver
	document.body.textContent = ''
})

afterEach(() => {
	render(null, document.body)
	vi.unstubAllGlobals()
	document.body.textContent = ''
})

test('the payload renders metadata and App suggestions without a plaintext credential', () => {
	const output = html(<Screen params={{}} loading={false} data={data} />)

	expect(output).toContain('CI deployment')
	expect(output).toContain('>blog<')
	expect(output).toContain('2026-11-30T00:00:00.000Z')
	expect(output).toContain('Never')
	expect(output).toContain('value="blog"')
	expect(output).toContain('production, staging and previews')
	expect(output).toContain('90 days')
	expect(output).not.toContain('You will not see it again')
	expect(output).not.toContain('ajo_')
	expect(output.match(/<h1\b/g)).toHaveLength(1)
	expect(output).toMatch(/<h1[^>]*>Access tokens<\/h1>/)
})

test('absence of route data renders loading rather than an empty inventory', () => {
	const output = html(<Screen params={{}} loading={false} />)

	expect(output).toContain('aria-busy="true"')
	expect(output).not.toContain('No tokens yet.')
})

test('a create response is shown once and hiding it survives another loader payload', async () => {
	const secret = 'ajo_test_only_plaintext'
	const fetch = vi.fn(async () => new Response(JSON.stringify({ token: secret }), {
		headers: { 'Content-Type': 'application/json' },
	}))
	vi.stubGlobal('fetch', fetch)
	mount()

	element<HTMLInputElement>('input[name="name"]').value = 'New CI'
	element<HTMLInputElement>('input[name="app"]').value = 'another-app'
	element<HTMLFormElement>('form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))

	await vi.waitFor(() => expect(document.body.textContent).toContain(secret))
	expect(document.body.textContent).toContain('You will not see it again')
	expect(document.querySelector('.navy code')?.textContent).toBe(secret)
	expect(fetch).toHaveBeenCalledOnce()
	const [url, init] = fetch.mock.calls[0] as unknown as [string, RequestInit]
	expect(url).toBe('?/create')
	expect(JSON.parse(String(init.body))).toEqual({ name: 'New CI', app: 'another-app' })
	expect(init.credentials).toBe('include')
	expect(button('Create token').disabled).toBe(true)

	button('Done').click()
	expect(document.body.textContent).not.toContain(secret)
	// Focus goes back to the form, on its first field, not to the page.
	expect(document.activeElement).toBe(element('input[name="name"]'))
	mount({ ...data, tokens: [...data.tokens, { ...data.tokens[0], id: 'b'.repeat(64), name: 'New CI', subject: 'app:another-app' }] })
	expect(document.body.textContent).toContain('New CI')
	expect(document.body.textContent).not.toContain(secret)
	expect(button('Create token').disabled).toBe(false)

	render(null, document.body)
	mount()
	expect(document.body.textContent).not.toContain(secret)
})

test('revoke sends the full stored id even when there are no deployable App suggestions', async () => {
	const fetch = vi.fn(async () => new Response('{}', { headers: { 'Content-Type': 'application/json' } }))
	vi.stubGlobal('fetch', fetch)
	mount({ ...data, apps: [] })

	element<HTMLButtonElement>('[aria-label="Revoke CI deployment"]').click()

	await vi.waitFor(() => expect(fetch).toHaveBeenCalledOnce())
	const [url, init] = fetch.mock.calls[0] as unknown as [string, RequestInit]
	expect(url).toBe('?/revoke')
	expect(JSON.parse(String(init.body))).toEqual({ id })
})

test('an action refusal stays visible and does not fabricate a credential', async () => {
	vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ error: { status: 403, message: 'No deployment access' } }), {
		status: 403, headers: { 'Content-Type': 'application/json' },
	})))
	mount()

	element<HTMLInputElement>('input[name="name"]').value = 'CI'
	element<HTMLInputElement>('input[name="app"]').value = 'blog'
	element<HTMLFormElement>('form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))

	await vi.waitFor(() => expect(element<HTMLElement>('[role="alert"]').textContent).toBe('No deployment access'))
	expect(document.body.textContent).not.toContain('You will not see it again')
	expect(button('Create token').disabled).toBe(false)
})

test('copy puts exactly the shown token on the clipboard', async () => {
	const secret = 'ajo_test_only_plaintext'
	const writeText = vi.fn(async (_: string) => undefined)
	vi.stubGlobal('navigator', { clipboard: { writeText } })
	vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ token: secret }), { headers: { 'Content-Type': 'application/json' } })))
	mount()

	element<HTMLInputElement>('input[name="name"]').value = 'CI'
	element<HTMLInputElement>('input[name="app"]').value = 'blog'
	element<HTMLFormElement>('form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
	await vi.waitFor(() => expect(button('Copy token')).toBeDefined())

	button('Copy token').click()
	await vi.waitFor(() => expect(button('Copied')).toBeDefined())
	expect(writeText).toHaveBeenCalledExactlyOnceWith(secret)
})
