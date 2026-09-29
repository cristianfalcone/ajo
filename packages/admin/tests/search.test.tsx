// @vitest-environment happy-dom
import { render } from 'ajo'
import { afterEach, expect, test, vi } from 'vitest'
import Shell from '../src/(app)/layout'

const dialog = () => document.querySelector<HTMLDialogElement>('[data-slot="command-dialog"]')

afterEach(() => render(null, document.body))

// The search's dialog is not part of a page's first load: the shell imports
// it the first time someone opens the search, and opens it once it arrives.
test('the command search loads its dialog on first use and opens it', async () => {
	render(<Shell params={{}} loading={false} data={{ user: { name: 'Cris', abilities: ['*'] }, path: '/', beat: 1, step: 5 }}>PAGE</Shell>, document.body)
	expect(dialog()).toBeNull()

	document.dispatchEvent(new KeyboardEvent('keydown', { key: 'k', ctrlKey: true, bubbles: true }))
	await vi.waitFor(() => expect(dialog()?.open).toBe(true))
	expect(dialog()!.textContent).toContain('Invite someone')
})
