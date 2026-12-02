// @vitest-environment happy-dom
import { render } from 'ajo'
import { render as html } from 'ajo/html'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import Profile from '../src/(app)/account/profile/page'
import type { ProfileData } from '../src/(app)/account/profile/handler'

const data: ProfileData = { user: { name: 'Cris', email: 'cris@example.test', roles: ['owner'] } }
const mount = (value = data) => render(<Profile params={{}} loading={false} data={value} />, document.body)
const element = <T extends Element>(selector: string): T => {
	const found = document.querySelector<T>(selector)
	if (!found) throw new Error(`Missing ${selector}`)
	return found
}
const submit = () => element<HTMLFormElement>('form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))

beforeEach(() => {
	if (!globalThis.MutationObserver) globalThis.MutationObserver = window.MutationObserver
	document.body.textContent = ''
})
afterEach(() => { render(null, document.body); vi.unstubAllGlobals(); document.body.textContent = '' })

// One navigation: the sidebar reaches Profile and Access tokens, and each
// page is its own, with its title as the one h1.
test('profile is its own page with one h1 and no section tabs', () => {
	const output = html(<Profile params={{}} loading={false} data={data} />)
	expect(output.match(/<h1\b/g)).toHaveLength(1)
	expect(output).toMatch(/<h1[^>]*>Profile<\/h1>/)
	expect(output).not.toContain('Profile sections')
	expect(output).not.toContain('href="/account/tokens"')
	expect(html(<Profile params={{}} loading={false} />).match(/<h1\b/g)).toHaveLength(1)
})

test('profile displays account identity and editable name without treating absent data as an empty account', () => {
	const output = html(<Profile params={{}} loading={false} data={data} />)
	expect(output).toContain('value="Cris"')
	expect(output).toContain('cris@example.test')
	expect(output).toContain('>Owner</dd>')
	expect(output).not.toContain('name="email"')
	expect(output).not.toContain('type="password"')
	expect(html(<Profile params={{}} loading={false} />)).toContain('aria-busy="true"')
	expect(html(<Profile params={{}} loading={false} data={{ user: { ...data.user, roles: [] } }} />)).toContain('No roles assigned')
})

test('saving a name sends only the name and reports the confirmed response', async () => {
	const fetch = vi.fn(async () => new Response(JSON.stringify({ success: true, name: 'Updated' }), {
		headers: { 'Content-Type': 'application/json' },
	}))
	vi.stubGlobal('fetch', fetch)
	mount()
	element<HTMLInputElement>('input[name="name"]').value = 'Updated'
	submit()
	await vi.waitFor(() => expect(element<HTMLElement>('[role="status"]').textContent).toBe('Name updated.'))
	const [url, init] = fetch.mock.calls[0] as unknown as [string, RequestInit]
	expect(url).toBe('?/name')
	expect(JSON.parse(String(init.body))).toEqual({ name: 'Updated' })
})

test('a live payload preserves the focused name draft', () => {
	mount()
	const input = element<HTMLInputElement>('input[name="name"]')
	input.focus()
	input.value = 'Unsaved draft'
	mount({ user: { ...data.user, roles: ['developer'] } })
	expect(element<HTMLInputElement>('input[name="name"]')).toBe(input)
	expect(input.value).toBe('Unsaved draft')
	expect(document.activeElement).toBe(input)
	expect(document.body.textContent).toContain('Developer')
})

test('a refused name change keeps the draft and displays the error without reporting success', async () => {
	vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ error: { status: 400, message: 'Name is too long' } }), {
		status: 400, headers: { 'Content-Type': 'application/json' },
	})))
	mount()
	element<HTMLInputElement>('input[name="name"]').value = 'Draft'
	submit()
	await vi.waitFor(() => expect(element<HTMLElement>('[role="alert"]').textContent).toBe('Name is too long'))
	expect(element<HTMLInputElement>('input[name="name"]').value).toBe('Draft')
	expect(document.querySelector('[role="status"]')).toBeNull()
})
