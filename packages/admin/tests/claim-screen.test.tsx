// @vitest-environment happy-dom
import { render } from 'ajo'
import { afterEach, expect, test, vi } from 'vitest'
import Claim from '../src/(public)/claim/[token]/page'

const mount = (invite: { role: string; name: string } | null) => render(<Claim params={{ token: 'unused' }} loading={false} data={{ invite }} />, document.body)

afterEach(() => render(null, document.body))

test('an open invitation is a form whose fields carry their labels and help', async () => {
	mount({ role: 'developer', name: 'Ada' })
	for (const [name, label] of [['name', 'Name'], ['email', 'Email']]) {
		const input = document.querySelector<HTMLInputElement>(`input[name="${name}"]`)!
		expect(document.querySelector(`label[for="${input.id}"]`)?.textContent).toBe(label)
		// The help joins the control's description once the field has rendered it.
		await vi.waitFor(() => expect(document.getElementById(input.getAttribute('aria-describedby') ?? '')?.dataset.slot).toBe('field-description'))
	}
	expect(document.querySelector<HTMLInputElement>('input[name="name"]')!.value).toBe('Ada')
	expect(document.querySelector('button[type="submit"]')?.textContent).toBe('Create account with a passkey')
})

test('an unavailable invitation says what to do and offers the way to sign in', () => {
	mount(null)
	expect(document.body.textContent).toContain('Ask the person who invited you for a new link.')
	expect(document.querySelector('a[href="/login"]')?.textContent).toBe('Go to sign in')
	expect(document.querySelector('form')).toBeNull()
})
