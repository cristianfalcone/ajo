// @vitest-environment happy-dom
import { render } from 'ajo'
import { jsx } from 'ajo/jsx-runtime'
import { afterEach, expect, test, vi } from 'vitest'
import Assistant from '../../src/(app)/assistant/page'

vi.mock('../../../ajo-kit/src/app', () => ({ default: () => null, init: vi.fn() }))

afterEach(() => render(null, document.body))

test('the visible assistant form submits only while its own route is current', async () => {
	const post = vi.spyOn(globalThis, 'fetch').mockResolvedValue(new Response('{"ok":true}'))
	history.replaceState(null, '', '/assistant/')
	render(jsx(Assistant, { data: { available: true, messages: [], pending: null }, params: {}, loading: false }), document.body)
	const input = document.querySelector('input')!
	input.value = 'Hello'
	input.dispatchEvent(new Event('input', { bubbles: true }))
	const form = document.querySelector('form')!

	history.pushState(null, '', '/account/chats/1')
	form.requestSubmit()
	expect(post).not.toHaveBeenCalled()
	expect(input.value).toBe('Hello')

	history.replaceState(null, '', '/assistant/?tab=last')
	form.requestSubmit()
	expect(post).toHaveBeenCalledTimes(1)
	const [target, options] = post.mock.calls[0]
	expect(new URL(String(target), location.href).href).toBe(location.origin + '/assistant/?/send')
	expect(options).toMatchObject({ method: 'POST', body: JSON.stringify({ text: 'Hello' }) })
	await vi.waitFor(() => expect(input.value).toBe(''))
})
