// @vitest-environment happy-dom
import { render } from 'ajo'
import { afterEach, expect, test, vi } from 'vitest'
import Screen from '../src/(app)/people/page'

const button = (label: string) => [...document.querySelectorAll('button')].find(item => item.textContent?.trim() === label)!

afterEach(() => {
	render(null, document.body)
	vi.unstubAllGlobals()
})

// The one-time band copies with the same care as Tokens: a refused clipboard
// says so, and hiding is final.
test('the invitation token copies with a visible failure and hides for good', async () => {
	const token = 'ajoinv_test_only_plaintext'
	const writeText = vi.fn(async (_: string): Promise<void> => { throw new Error('denied') })
	vi.stubGlobal('navigator', { clipboard: { writeText } })
	vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ token }), { headers: { 'Content-Type': 'application/json' } })))
	render(<Screen params={{}} loading={false} data={{ accounts: [], invitations: [], teams: [{ id: 1, name: 'platform', created: '2026-09-01', members: [], claims: [] }] }} />, document.body)
	button('Create invitation').click()
	document.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
	await vi.waitFor(() => expect(document.body.textContent).toContain(`/claim/${token}`))

	button('Copy token').click()
	await vi.waitFor(() => expect(document.querySelector('[role="alert"]')?.textContent).toContain('Copy failed'))
	expect(writeText).toHaveBeenCalledWith(token)
	writeText.mockResolvedValueOnce(undefined)
	button('Copy token').click()
	await vi.waitFor(() => expect(button('Copied')).toBeDefined())

	button('I copied it — hide').click()
	expect(document.body.textContent).not.toContain(token)
})
