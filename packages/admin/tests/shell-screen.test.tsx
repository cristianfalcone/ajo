// @vitest-environment happy-dom
import { render } from 'ajo'
import { render as html } from 'ajo/html'
import type { DetachedWindowAPI } from 'happy-dom'
import { afterEach, expect, test, vi } from 'vitest'
import Shell from '../src/(app)/layout'

const page = <main>PAGE</main>
const data = { user: { name: 'Cris', abilities: ['*'] }, path: '/', beat: 1, step: 5 }
const dialog = () => document.querySelector<HTMLDialogElement>('[data-slot="command-dialog"]')
/** Resizes happy-dom's window, which fires the media queries' change events. */
const viewport = (width: number, height: number) => (window as unknown as { happyDOM: DetachedWindowAPI }).happyDOM.setViewport({ width, height })
const mobile = () => document.querySelector('[data-slot="sidebar-wrapper"]')!.getAttribute('data-mobile')

afterEach(() => {
	render(null, document.body)
	viewport(1024, 768)
})

// The search's dialog is not part of a page's first load: the shell imports
// it the first time someone opens the search, and opens it once it arrives.
test('the command search loads its dialog on first use and opens it', async () => {
	render(<Shell params={{}} loading={false} data={data}>PAGE</Shell>, document.body)
	expect(dialog()).toBeNull()

	document.dispatchEvent(new KeyboardEvent('keydown', { key: 'k', ctrlKey: true, bubbles: true }))
	await vi.waitFor(() => expect(dialog()?.open).toBe(true))
	expect(dialog()!.textContent).toContain('Invite someone')
})

// Below md the sidebar becomes a drawer. The page beside it must not notice:
// a recreated main loses its state, such as the tab a person selected.
test('crossing the md breakpoint keeps the page and its state', async () => {
	viewport(1280, 800)
	render(<Shell params={{}} loading={false} data={data}>{page}</Shell>, document.body)
	const main = document.querySelector('main')
	expect(mobile()).toBe('false')

	viewport(390, 844)
	await vi.waitFor(() => expect(mobile()).toBe('true'))
	expect(document.querySelector('main')).toBe(main)

	viewport(1280, 800)
	await vi.waitFor(() => expect(mobile()).toBe('false'))
	expect(document.querySelector('main')).toBe(main)
})

// The server renders the desktop shell; a phone that hydrates it swaps the
// sidebar for the drawer and keeps the server's page.
test('a phone hydrating the server markup keeps its page', () => {
	document.body.innerHTML = html(<Shell params={{}} loading={false} data={data}>{page}</Shell>)
	const main = document.querySelector('main')
	viewport(390, 844)
	render(<Shell params={{}} loading={false} data={data}>{page}</Shell>, document.body)

	expect(mobile()).toBe('true')
	expect(document.querySelector('main')).toBe(main)
})
