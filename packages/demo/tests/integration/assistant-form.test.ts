// @vitest-environment happy-dom
import { render } from 'ajo'
import { jsx } from 'ajo/jsx-runtime'
import { afterEach, expect, test, vi } from 'vitest'
import Assistant from '../../src/(app)/assistant/page'
import type { page } from '../../src/(app)/assistant/handler'
import type { Element, Part } from '../../src/data/catalog'

vi.mock('../../../ajo-kit/src/app', () => ({ default: () => null, init: vi.fn() }))

afterEach(() => render(null, document.body))

test('the page fills children in declared order and renders model strings as text in Playa parts', () => {
	const ui: Element[] = [
		{ id: 'root', type: 'Stack', children: ['heading', 'card', 'separator'] },
		{ id: 'card', type: 'Card', title: '<b>Plans</b>', description: 'Monthly', children: ['row'] },
		{ id: 'row', type: 'Stack', direction: 'row', children: ['intro', 'text', 'list', 'table'] },
		{ id: 'list', type: 'List', ordered: true, items: ['Base', 'Pro'] },
		{ id: 'intro', type: 'Text', text: 'Two plans' },
		{ id: 'text', type: 'Text', tone: 'muted', text: '<i>Compare</i>' },
		{ id: 'separator', type: 'Separator' },
		{ id: 'heading', type: 'Heading', text: 'Options' },
		{ id: 'table', type: 'Table', columns: ['Price'], rows: [['<b>$10</b>']] },
	]
	const show = (pieces: Element[], failed = false) => render(jsx(Assistant, {
		data: { available: true, messages: [], pending: [{ text: 'Before' }, { ui: pieces, ...(failed && { failed: true }) }, { text: 'After' }] },
	}), document.body)
	show(ui.slice(0, 2))
	const slot = (name: string) => document.querySelector(`[data-slot="${name}"]`)
	expect(slot('card-title')?.textContent).toBe('<b>Plans</b>')
	expect(slot('card-content')).toBeNull()
	expect(slot('table')).toBeNull()
	show(ui, true)
	const content = slot('message-content')!
	expect(content.textContent).toBe('AssistantBeforeOptions<b>Plans</b>MonthlyTwo plans<i>Compare</i>BaseProPrice<b>$10</b>Part of this reply could not be shown.After')
	expect(content.querySelector('b, i')).toBeNull()
	expect(content.querySelector('h4')?.textContent).toBe('Options')
	expect(slot('card-content')?.querySelector('p:not([class])')?.textContent).toBe('Two plans')
	expect(slot('typography-muted')?.textContent).toBe('<i>Compare</i>')
	expect([...content.querySelectorAll('ol li')].map(item => item.textContent)).toEqual(['Base', 'Pro'])
	expect(content.querySelector('th[scope="col"]')?.textContent).toBe('Price')
	expect(content.querySelector('td')?.textContent).toBe('<b>$10</b>')
	expect(content.querySelector('[role="separator"]')).not.toBeNull()
})

test('the visible assistant form submits only while its own route is current', async () => {
	const post = vi.spyOn(globalThis, 'fetch').mockResolvedValue(new Response('{"ok":true}'))
	show()
	const input = composer()
	input.value = '  Hello  '
	input.dispatchEvent(new Event('input', { bubbles: true }))
	const form = input.form!

	history.pushState(null, '', '/account/chats/1')
	form.requestSubmit()
	expect(post).not.toHaveBeenCalled()
	expect(input.value).toBe('  Hello  ')

	history.replaceState(null, '', '/assistant/?tab=last')
	form.requestSubmit()
	expect(post).toHaveBeenCalledTimes(1)
	const [target, options] = post.mock.calls[0]
	expect(new URL(String(target), location.href).href).toBe(location.origin + '/assistant/?/send')
	expect(options).toMatchObject({ method: 'POST', body: JSON.stringify({ text: 'Hello' }) })
	await vi.waitFor(() => expect(input.value).toBe(''))
})

// The wire order deliberately differs from the order of the fields on screen.
const booking: Element[] = [
	{ id: 'root', type: 'Card', children: ['name', 'plan', 'news', 'book'] },
	{ id: 'news', type: 'Checkbox', name: 'news', label: 'Newsletter' },
	{ id: 'plan', type: 'Select', name: 'plan', label: 'Plan', options: ['Base', 'Pro'] },
	{ id: 'name', type: 'Input', name: 'elements', label: 'Name', placeholder: 'Your name' },
	{ id: 'book', type: 'Button', label: 'Book' },
]
const choice: Element[] = [{ id: 'skip', type: 'Button', label: 'Skip', variant: 'outline' }]
const message = (parts: Part[], id = 1) => ({ id, role: 'assistant' as const, parts })
const show = (data: Partial<ReturnType<typeof page>> = {}) => {
	history.replaceState(null, '', '/assistant/')
	render(jsx(Assistant, {
		data: { available: true, messages: [message([{ ui: booking }, { ui: choice }])], pending: null, ...data },
	}), document.body)
}
const button = (label: string) => [...document.querySelectorAll('button')].find(el => el.textContent === label)!
const field = () => document.querySelector<HTMLInputElement>('input[placeholder="Your name"]')!
const plan = () => document.querySelector<HTMLButtonElement>('[role="combobox"]')!
const news = () => document.querySelector<HTMLInputElement>('input[type="checkbox"]')!
const composer = () => document.querySelector<HTMLInputElement>('input[name="text"]')!

test('a button sends only its own block and checks the current route at activation', async () => {
	const error = 'This form was already answered.'
	const post = vi.spyOn(globalThis, 'fetch').mockResolvedValue(new Response(JSON.stringify({ error: { message: error } }), { status: 409 }))
	show()
	field().value = 'Other block'
	news().click()
	const skip = button('Skip')
	expect(skip.dataset.variant).toBe('outline')
	history.pushState(null, '', '/account/chats/1')
	skip.click()
	expect(post).not.toHaveBeenCalled()
	history.replaceState(null, '', '/assistant/?tab=last')
	skip.click()
	expect(post).toHaveBeenCalledTimes(1)
	const [target, options] = post.mock.calls[0]
	expect(new URL(String(target), location.href).href).toBe(location.origin + '/assistant/?/send')
	expect(options).toMatchObject({ method: 'POST', body: JSON.stringify({ text: 'Skip', after: 1 }) })
	await vi.waitFor(() => expect(composer().form!.querySelector('[role="alert"]')?.textContent).toBe(error))
})

test.each([false, true])('sends the visible fields in order, filled: %s', async filled => {
	const result = Promise.withResolvers<Response>()
	const post = vi.spyOn(globalThis, 'fetch').mockReturnValue(result.promise)
	show()
	expect(field().type).toBe('text')
	expect(field().maxLength).toBe(200)
	// The name the model chose, "elements", cannot replace a property of the form.
	expect(field().name).toBe('reply-elements')
	if (filled) {
		field().value = 'Ana'
		plan().click()
		document.querySelectorAll<HTMLElement>('[role="option"]')[1].click()
		news().click()
	}
	expect(post).not.toHaveBeenCalled()
	button('Book').click()
	expect(post).toHaveBeenCalledTimes(1)
	expect(JSON.parse(post.mock.calls[0][1]!.body as string)).toEqual({
		text: filled ? 'Book\nName: Ana\nPlan: Pro\nNewsletter: yes' : 'Book\nNewsletter: no',
		after: 1,
	})
	for (const control of [button('Book'), field(), plan(), news(), button('Skip')]) expect(control.disabled).toBe(true)
	button('Skip').click()
	expect(post).toHaveBeenCalledTimes(1)
	result.resolve(new Response('{}'))
	await vi.waitFor(() => expect(composer().disabled).toBe(false))
	show({ messages: [message([{ ui: booking }]), { id: 2, role: 'user', parts: [{ text: 'Book' }] },
		message([{ ui: choice }], 3)] })
	expect(button('Book').disabled).toBe(true)
	expect(button('Skip').disabled).toBe(false)
})

test('implicit submission from a text field cannot choose a reply', () => {
	const post = vi.spyOn(globalThis, 'fetch').mockResolvedValue(new Response('{}'))
	const ui: Element[] = [
		{ id: 'root', type: 'Card', children: ['name', 'cancel', 'book'] },
		{ id: 'name', type: 'Input', name: 'name', label: 'Name', placeholder: 'Your name' },
		{ id: 'cancel', type: 'Button', label: 'Cancel' }, { id: 'book', type: 'Button', label: 'Book' },
	]
	show({ messages: [message([{ ui }], 8)] })
	field().focus()
	field().value = 'Ana'
	const form = field().form!
	// Reproduce the browser's implicit submission from this single text input.
	const defaultButton = [...form.querySelectorAll('button')].find(el => el.type === 'submit')
	if (defaultButton) defaultButton.click()
	else form.requestSubmit()
	expect(post.mock.calls.map(([, options]) => JSON.parse(options!.body as string))).toEqual([])
	button('Book').click()
	expect(JSON.parse(post.mock.calls[0][1]!.body as string)).toEqual({ text: 'Book\nName: Ana', after: 8 })
})

test.each<[string, Partial<ReturnType<typeof page>>]>([
	['older message', { messages: [message([{ ui: booking }]), { id: 2, role: 'user', parts: [{ text: 'Done' }] }] }],
	['pending reply', { messages: [], pending: [{ ui: booking }] }],
	['unavailable assistant', { available: false }],
	['failed block', { messages: [message([{ ui: booking, failed: true }])] }],
])('disables every control in a block with %s', (_, data) => {
	const post = vi.spyOn(globalThis, 'fetch')
	show(data)
	for (const control of [button('Book'), field(), plan(), news()]) expect(control.disabled).toBe(true)
	button('Book').click()
	expect(post).not.toHaveBeenCalled()
})

test('sends the full generated message and shows an action error in the composer', async () => {
	const post = vi.spyOn(globalThis, 'fetch').mockResolvedValue(new Response(
		JSON.stringify({ error: { message: 'Message is too long' } }), { status: 400 },
	))
	const inputs: Element[] = Array.from({ length: 20 }, (_, i) => ({
		id: 'f' + i, type: 'Input', name: 'f' + i, label: 'Amount ' + i, kind: i === 0 ? 'number' : 'email',
	}))
	const ui: Element[] = [
		{ id: 'root', type: 'Stack', children: ['first', 'second', 'send'] },
		{ id: 'first', type: 'Card', children: inputs.slice(0, 10).map(p => p.id) },
		{ id: 'second', type: 'Card', children: inputs.slice(10).map(p => p.id) },
		...inputs, { id: 'send', type: 'Button', label: 'Confirm' },
	]
	show({ messages: [message([{ ui }])] })
	const controls = [...button('Confirm').form!.querySelectorAll('input')]
	expect(controls[0].type).toBe('number')
	expect(controls[1].type).toBe('email')
	for (const input of controls) {
		expect(input.maxLength).toBe(200)
		input.value = '1'.repeat(input.type === 'number' ? 201 : 200)
		input.dispatchEvent(new Event('input', { bubbles: true }))
		expect(input.value).toHaveLength(200)
	}
	button('Confirm').click()
	expect(JSON.parse(post.mock.calls[0][1]!.body as string).text).toBe([
		'Confirm', ...controls.map((input, i) => `Amount ${i}: ${input.value}`),
	].join('\n'))
	await vi.waitFor(() => expect(document.querySelector('form [role="alert"]')?.textContent).toBe('Message is too long'))
	controls[1].value = ''
	button('Confirm').click()
	expect(post).toHaveBeenCalledTimes(2)
	expect(JSON.parse(post.mock.calls[1][1]!.body as string).text).not.toContain('Amount 1:')
})
