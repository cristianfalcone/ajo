// @vitest-environment happy-dom
import { render } from 'ajo'
import { afterEach, expect, test, vi } from 'vitest'
import Screen from '../src/(app)/config/page'

const button = (label: string) => [...document.querySelectorAll('button')].find(item => item.textContent?.trim() === label)!
const type = (name: string, value: string) => {
	const input = document.querySelector<HTMLInputElement>(`input[name="${name}"]`)!
	input.value = value
	input.dispatchEvent(new Event('input', { bubbles: true }))
}

afterEach(() => {
	render(null, document.body)
	vi.unstubAllGlobals()
})

// The card shows what the actions answered: the saved channel replaces the
// loader's until the next payload, and a save clears the last probe result.
test('the mail card renders the saved channel and the probe result, and a save clears the probe', async () => {
	const answers: Record<string, unknown> = {
		'?/probe': { ok: false, code: 'unauthorized' },
		'?/channel': { mail: { label: 'resend', from: 'alerts@example.test', to: 'owner@example.test' } },
	}
	vi.stubGlobal('fetch', vi.fn(async (url: string) => new Response(JSON.stringify(answers[url]), { headers: { 'Content-Type': 'application/json' } })))
	render(<Screen params={{}} loading={false} data={{ panel: [], mounts: [], mail: { label: 'unconfigured' } }} />, document.body)

	button('Send a test mail').click()
	await vi.waitFor(() => expect(document.body.textContent).toContain('Test mail failed: unauthorized'))

	type('from', 'alerts@example.test')
	type('to', 'owner@example.test')
	button('Save').click()
	await vi.waitFor(() => expect(document.body.textContent).toContain('alerts@example.test'))
	expect(document.body.textContent).toContain('With Resend, from alerts@example.test to owner@example.test.')
	expect(document.body.textContent).not.toContain('Test mail failed')
	expect(JSON.parse(String(vi.mocked(fetch).mock.calls[1]![1]?.body))).toEqual({ key: '', from: 'alerts@example.test', to: 'owner@example.test' })
})
