// @vitest-environment happy-dom
import { render } from 'ajo'
import { render as html } from 'ajo/html'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import Screen from '../src/(app)/people/page'

const button = (label: string) => [...document.querySelectorAll('button')].find(item => item.textContent?.trim() === label)!
const teams = [{ id: 1, name: 'platform', created: '2026-09-01T00:00:00.000Z', members: [], claims: [] }]
const data = { accounts: [], invitations: [], teams }
const origin = 'https://admin.example.test'

beforeEach(() => {
	;(window as unknown as { happyDOM: { setURL: (url: string) => void } }).happyDOM.setURL(`${origin}/people`)
})

afterEach(() => {
	render(null, document.body)
	vi.unstubAllGlobals()
})

test('people is one page with one h1, and Invite someone is its action', () => {
	const output = html(<Screen params={{}} loading={false} data={data} />)
	expect(output.match(/<h1\b/g)).toHaveLength(1)
	expect(output).toMatch(/<h1[^>]*>People<\/h1>/)
	expect(output).toContain('Invite someone')
	expect(output.match(/Removing an App from a team stops their new deploys of it, not what already runs\./g)).toHaveLength(1)
	expect(html(<Screen params={{}} loading={false} />).match(/<h1\b/g)).toHaveLength(1)
})

// Every field has a default, so inviting is one submit: a developer on the
// first team, no name. The answer is the full claim link, copied whole, and
// closing the dialog drops it for good.
test('an invitation needs no field, copies the full claim link and is gone once the dialog closes', async () => {
	const token = 'ajoinv_fixture'
	const link = `${origin}/claim/${token}`
	const writeText = vi.fn(async (_: string): Promise<void> => { throw new Error('denied') })
	vi.stubGlobal('navigator', { clipboard: { writeText } })
	const fetch = vi.fn(async () => new Response(JSON.stringify({ token }), { headers: { 'Content-Type': 'application/json' } }))
	vi.stubGlobal('fetch', fetch)
	render(<Screen params={{}} loading={false} data={data} />, document.body)

	button('Invite someone').click()
	const form = document.querySelector('dialog form')!
	form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
	await vi.waitFor(() => expect(document.querySelector('.navy code')?.textContent).toBe(link))
	expect(JSON.parse(String((fetch.mock.calls[0] as unknown as [string, RequestInit])[1].body))).toEqual({ name: '', role: 'developer', team: 1 })
	expect(document.body.textContent).toContain('You will not see it again')

	button('Copy link').click()
	await vi.waitFor(() => expect(document.querySelector('[role="alert"]')?.textContent).toContain('Copy failed'))
	expect(writeText).toHaveBeenCalledWith(link)
	writeText.mockResolvedValueOnce(undefined)
	button('Copy link').click()
	await vi.waitFor(() => expect(button('Copied')).toBeDefined())

	button('Done').click()
	await vi.waitFor(() => expect(document.body.textContent).not.toContain(token))
	button('Invite someone').click()
	expect(document.querySelector('dialog form')).not.toBeNull()
	expect(document.body.textContent).not.toContain(token)
})

test('without a team the access has no default and says how to get one', () => {
	const output = html(<Screen params={{}} loading={false} data={{ ...data, teams: [] }} />)
	expect(output).toMatch(/<option value="" disabled selected>Choose access<\/option>/)
	expect(output).toContain('Create a team first to invite a developer.')
})
