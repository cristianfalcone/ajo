// @vitest-environment happy-dom
import { render } from 'ajo'
import { render as html } from 'ajo/html'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import Account from '../src/(app)/account/layout'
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

test('profile and personal tokens share navigation, title the current section and highlight it', () => {
	vi.stubGlobal('location', undefined)
	for (const [path, title] of [['/account/profile', 'Profile'], ['/account/tokens', 'Access tokens']]) {
		const output = html(<Account params={{}} loading={false} data={{ path }}>ACCOUNT-CONTENT</Account>)
		expect(output.match(/<h1[^>]*>([^<]*)<\/h1>/g)).toEqual([expect.stringContaining(`>${title}</h1>`)])
		expect(output).toContain('aria-label="Profile sections"')
		expect(output).toContain('href="/account/profile"')
		expect(output).toContain('href="/account/tokens"')
		expect(output).toContain(`href="${path}" aria-current="page"`)
		expect(output.match(/aria-current="page"/g)).toHaveLength(1)
		expect(output).toContain('ACCOUNT-CONTENT')
	}
})

test('browser navigation highlights its destination before the route payload arrives', () => {
	vi.stubGlobal('location', { pathname: '/account/tokens' })
	const output = html(<Account params={{}} loading={false} data={{ path: '/account/profile' }}>TOKENS</Account>)
	expect(output).toContain('href="/account/tokens" aria-current="page"')
	expect(output).toMatch(/<h1[^>]*>Access tokens<\/h1>/)
})

test('profile displays account identity and editable name without treating absent data as an empty account', () => {
	const output = html(<Profile params={{}} loading={false} data={data} />)
	expect(output).toContain('value="Cris"')
	expect(output).toContain('cris@example.test')
	expect(output).toContain('owner')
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
	element<HTMLInputElement>('#profile-name').value = 'Updated'
	submit()
	await vi.waitFor(() => expect(element<HTMLElement>('[role="status"]').textContent).toBe('Name updated.'))
	const [url, init] = fetch.mock.calls[0] as unknown as [string, RequestInit]
	expect(url).toBe('?/name')
	expect(JSON.parse(String(init.body))).toEqual({ name: 'Updated' })
})

test('a live payload preserves the focused name draft', () => {
	mount()
	const input = element<HTMLInputElement>('#profile-name')
	input.focus()
	input.value = 'Unsaved draft'
	mount({ user: { ...data.user, roles: ['developer'] } })
	expect(element<HTMLInputElement>('#profile-name')).toBe(input)
	expect(input.value).toBe('Unsaved draft')
	expect(document.activeElement).toBe(input)
	expect(document.body.textContent).toContain('developer')
})

test('a refused name change keeps the draft and displays the error without reporting success', async () => {
	vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ error: { status: 400, message: 'Name is too long' } }), {
		status: 400, headers: { 'Content-Type': 'application/json' },
	})))
	mount()
	element<HTMLInputElement>('#profile-name').value = 'Draft'
	submit()
	await vi.waitFor(() => expect(element<HTMLElement>('[role="alert"]').textContent).toBe('Name is too long'))
	expect(element<HTMLInputElement>('#profile-name').value).toBe('Draft')
	expect(document.querySelector('[role="status"]')).toBeNull()
})
