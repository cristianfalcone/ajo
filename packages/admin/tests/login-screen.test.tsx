// @vitest-environment happy-dom
import { render } from 'ajo'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import Login from '../src/(public)/login/page'

const bytes = (...values: number[]) => new Uint8Array(values).buffer
const button = () => document.querySelector('button')!
// Each alert's description: what refused, then what to do.
const alerts = () => [...document.querySelectorAll('[data-slot="alert-description"]')].map(alert => [...alert.children].map(line => line.textContent))
const NEXT = 'Try again with a passkey registered on this panel. If you have none, ask the person who runs this host for an invitation.'
const posted = () => vi.mocked(fetch).mock.calls.map(([url, init]) => [url, init?.body && JSON.parse(String(init.body))])

let get: ReturnType<typeof vi.fn>

beforeEach(() => {
	get = vi.fn(async () => ({
		id: 'credential',
		response: { clientDataJSON: bytes(1, 2, 3), authenticatorData: bytes(251, 255), signature: bytes(0), userHandle: null },
	}))
	vi.stubGlobal('navigator', { credentials: { get } })
	vi.stubGlobal('fetch', vi.fn(async (url: string) => new Response(JSON.stringify(url === '?/challenge'
		? { challenge: 'AQID', allowCredentials: [{ type: 'public-key', id: '-_8' }] }
		: { redirect: '/' }), { headers: { 'Content-Type': 'application/json' } })))
	render(<Login />, document.body)
})

afterEach(() => {
	render(null, document.body)
	vi.unstubAllGlobals()
})

test('the ceremony decodes the challenge and sends the base64url assertion to verify', async () => {
	button().click()
	await vi.waitFor(() => expect(fetch).toHaveBeenCalledTimes(2))
	const options = get.mock.calls[0]![0].publicKey
	expect([...options.challenge]).toEqual([1, 2, 3])
	expect([...options.allowCredentials[0].id]).toEqual([251, 255])
	expect(posted()[1]).toEqual(['?/verify', { id: 'credential', clientDataJSON: 'AQID', authenticatorData: '-_8', signature: 'AA' }])
	expect(alerts()).toEqual([])
})

test('a dismissed prompt is quiet; a failed one and a refused challenge each show one message', async () => {
	get.mockRejectedValueOnce(new DOMException('closed', 'NotAllowedError'))
	button().click()
	await vi.waitFor(() => expect(button().getAttribute('aria-busy')).toBeNull())
	expect(alerts()).toEqual([])
	expect(fetch).toHaveBeenCalledOnce()

	get.mockRejectedValueOnce(new Error('authenticator failure'))
	button().click()
	await vi.waitFor(() => expect(alerts()).toEqual([['The passkey ceremony did not complete. Try again.', NEXT]]))

	vi.mocked(fetch).mockResolvedValueOnce(new Response(JSON.stringify({ error: { status: 429, message: 'Too many attempts. Try again later.' } }), { status: 429, headers: { 'Content-Type': 'application/json' } }))
	button().click()
	await vi.waitFor(() => expect(alerts()).toEqual([['Too many attempts. Try again later.', NEXT]]))
})
