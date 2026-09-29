// @vitest-environment happy-dom
import { render } from 'ajo'
import { render as html } from 'ajo/html'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import Screen from '../src/(app)/apps/[name]/settings/secrets/page'
import type { SecretsData } from '../src/(app)/apps/[name]/settings/secrets/handler'

const revision = 'b'.repeat(32)
const marker = 'marker-value-never-render'
const view = { schema: 'ajo.env.view/v1' as const, target: 'blog', revision, present: true, names: ['APP_SECRET', 'MAIL_TOKEN'], applied: true, generated: 1800000000 }
const data: SecretsData = { target: 'blog', available: true, deployed: true, view: { kind: 'ok', record: view }, locked: [] }

const mount = (value = data) => render(<Screen params={{ name: 'blog' }} loading={false} data={value} />, document.body)
const ssr = (value?: SecretsData) => html(<Screen params={{ name: 'blog' }} loading={false} data={value} />)
const element = <T extends Element>(selector: string) => {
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
const fetcher = (answer: () => Promise<Response> | Response = () => new Response('{}', { headers: { 'Content-Type': 'application/json' } })) => {
	const fetch = vi.fn(async () => answer())
	vi.stubGlobal('fetch', fetch)
	return fetch
}
const posted = (fetch: ReturnType<typeof fetcher>) => JSON.parse(String((fetch.mock.calls as unknown as [string, RequestInit][])[0]![1].body))
const submit = () => element<HTMLFormElement>('dialog form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))

beforeEach(() => {
	if (!globalThis.MutationObserver) globalThis.MutationObserver = window.MutationObserver
	document.body.textContent = ''
})
afterEach(() => {
	render(null, document.body)
	vi.unstubAllGlobals()
	document.body.textContent = ''
})

test('SSR lists names with masked values and holds no value field until a change opens one', () => {
	const output = ssr(data)
	expect(output).toContain('APP_SECRET')
	expect(output).toContain('MAIL_TOKEN')
	expect(output).toContain('••••••••')
	expect(output).not.toContain(marker)
	expect(output).not.toContain('type="password"')
	expect(output).not.toContain('APP_URL')
	expect(output).toContain('primary URL is configured during deployment')
	expect(ssr()).toContain('aria-busy="true"')
})

test('the section and the table\'s scroll region are landmarks with different names', () => {
	const output = ssr(data)
	expect(output).toContain('aria-label="Secrets"')
	expect(output).toContain('aria-label="Secrets of blog"')
	expect(output.match(/aria-label="Secrets"/g)).toHaveLength(1)
})

test('a protected name renders read-only, with no change or removal', () => {
	const output = ssr({ ...data, view: { kind: 'ok', record: { ...view, names: ['APP_URL', 'APP_SECRET'] } }, locked: ['APP_URL'] })
	expect(output).toContain('APP_URL')
	expect(output).toContain('Set by the platform')
	expect(output).not.toMatch(/Change<span[^>]*> APP_URL/)
	expect(output).not.toMatch(/Remove<span[^>]*> APP_URL/)
	expect(output).toMatch(/Change<span[^>]*> APP_SECRET/)
})

test('unverified and invalid states disable mutation with truthful fixed copy', () => {
	const unverified = ssr({ ...data, view: { kind: 'ok', record: { ...view, applied: false } } })
	expect(unverified).toContain('not verified as applied')
	expect(unverified).toMatch(/<button[^>]*disabled[^>]*>(?:(?!<\/button>).)*Add secret/)
	const invalid = ssr({ ...data, view: { kind: 'invalid' } })
	expect(invalid).toContain('Configuration unavailable')
	expect(invalid).not.toContain(marker)
})

test('result states use fixed copy and never reflect an invalid or unknown detail', () => {
	const attempt = 'a'.repeat(32)
	const failed = ssr({ ...data, attempt, result: { kind: 'ok', record: { id: attempt, kind: 'config', target: 'blog', state: 'failed', detail: 'rollback_failed', generated: 1800000001 } } })
	expect(failed).toContain('Application did not complete')
	expect(failed).not.toContain('rollback_failed')
	expect(ssr({ ...data, attempt, result: { kind: 'invalid' } })).toContain('could not be verified')
})

test('Change opens an empty field, clears it before the request resolves and sends only that change', async () => {
	let release: () => void = () => {}
	const pending = new Promise<void>(resolve => release = resolve)
	const fetch = fetcher(async () => {
		await pending
		return new Response('{}', { headers: { 'Content-Type': 'application/json' } })
	})
	vi.stubGlobal('crypto', { getRandomValues: (bytes: Uint8Array) => bytes.fill(10) })
	mount()
	button('Change MAIL_TOKEN').click()
	await settle()
	const field = element<HTMLInputElement>('dialog input[type="password"]')
	// Never pre-filled: no value, no value attribute, and a fresh field on every open.
	expect(field.value).toBe('')
	expect(field.hasAttribute('value')).toBe(false)
	expect(field.getAttribute('autocomplete')).toBe('new-password')
	field.value = marker
	submit()
	expect(field.value).toBe('')
	expect(document.querySelector('dialog input[type="password"]')).toBeNull()
	expect(document.body.innerHTML).not.toContain(marker)
	release()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledOnce())
	const body = posted(fetch)
	expect(body.id).toBe('0a'.repeat(16))
	expect(body.revision).toBe(revision)
	expect(body.set).toEqual([{ name: 'MAIL_TOKEN', value: marker }])
	expect(body.remove).toEqual([])

	await vi.waitFor(() => expect(button('Change MAIL_TOKEN').disabled).toBe(false))
	button('Change MAIL_TOKEN').click()
	await settle()
	expect(element<HTMLInputElement>('dialog input[type="password"]').value).toBe('')
})

test('an empty value or a malformed name is refused in the dialog and sends nothing', async () => {
	const fetch = fetcher()
	mount()
	button('Change MAIL_TOKEN').click()
	await settle()
	submit()
	await settle()
	expect(document.body.textContent).toContain('Enter the new value.')
	button('Cancel').click()
	await settle()
	button('Add secret').click()
	await settle()
	const name = element<HTMLInputElement>('dialog input[autocomplete="off"]')
	name.value = 'mail-token'
	element<HTMLInputElement>('dialog input[type="password"]').value = marker
	submit()
	await settle()
	expect(document.body.textContent).toContain('Use capital letters, digits and underscores')
	expect(fetch).not.toHaveBeenCalled()
})

test('removal is explicit and names only the chosen secret', async () => {
	const fetch = fetcher()
	mount()
	button('Remove APP_SECRET').click()
	await settle()
	expect(document.body.textContent).toContain('can invalidate prior signed links')
	button('Remove secret').click()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledOnce())
	const body = posted(fetch)
	expect(body.set).toEqual([])
	expect(body.remove).toEqual(['APP_SECRET'])
})

test('an App not deployed yet takes secrets without a view, sending no revision, and says who reads them', async () => {
	const fresh: SecretsData = { ...data, deployed: false, view: { kind: 'missing' } }
	const output = ssr(fresh)
	expect(output).toContain('Not deployed yet')
	expect(output).not.toContain('Configuration unavailable')
	expect(output).not.toMatch(/\sdisabled(="")?[\s>]/)
	expect(ssr(data)).not.toContain('Not deployed yet')
	const attempt = 'a'.repeat(32)
	const stored = { attempt, result: { kind: 'ok' as const, record: { id: attempt, kind: 'config' as const, target: 'blog', state: 'succeeded' as const, detail: 'ready', generated: 1800000001 } } }
	expect(ssr({ ...fresh, ...stored })).toContain('stored this configuration for the App’s first deployment')
	const unknown = ssr({ ...data, deployed: undefined, ...stored })
	expect(unknown).not.toContain('Not deployed yet')
	expect(unknown).not.toContain('first deployment')

	const fetch = fetcher()
	mount(fresh)
	button('Add secret').click()
	await settle()
	element<HTMLInputElement>('dialog input[autocomplete="off"]').value = 'MAIL_URL'
	element<HTMLInputElement>('dialog input[type="password"]').value = marker
	submit()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledOnce())
	const body = posted(fetch)
	expect(body.revision).toBe('')
	expect(body.set).toEqual([{ name: 'MAIL_URL', value: marker }])
})
