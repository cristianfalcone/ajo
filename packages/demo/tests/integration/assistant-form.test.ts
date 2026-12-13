// @vitest-environment happy-dom
import { render } from 'ajo'
import { jsx } from 'ajo/jsx-runtime'
import { afterEach, expect, test, vi } from 'vitest'
import Assistant from '../../src/(app)/assistant/page'
import type { page } from '../../src/(app)/assistant/handler'
import type { Element, Part } from '../../src/data/catalog'

vi.mock('../../../ajo-kit/src/app', () => ({ default: () => null, init: vi.fn() }))

afterEach(() => render(null, document.body))

const pending = (pieces: Element[], failed = false) => render(jsx(Assistant, {
	data: { available: true, messages: [], pending: [{ text: 'Before' }, { ui: pieces, ...(failed && { failed: true }) }, { text: 'After' }] },
}), document.body)
const slot = (name: string) => document.querySelector(`[data-slot="${name}"]`)

test('the page fills children in declared order and renders model strings as text in Playa parts', () => {
	const ui: Element[] = [
		{ id: 'root', type: 'Card', title: '<b>Plans</b>', description: 'Monthly', badge: 'Draft', tone: 'warning', children: ['kpis', 'options', 'note', 'muted', 'book', 'skip'] },
		{ id: 'options', type: 'Section', title: 'Options', children: ['table', 'steps', 'done', 'next', 'chart', 'more'] },
		{ id: 'kpis', type: 'Grid', columns: 2, children: ['tile', 'orders'] },
		{ id: 'tile', type: 'Card', title: 'Pro', badge: 'Best', tone: 'success', children: ['price'] },
		{ id: 'price', type: 'Metric', label: 'Price', value: '$25', detail: '<i>monthly</i>', tone: 'success' },
		{ id: 'orders', type: 'Metric', label: 'Orders', value: '1,239' },
		{
			id: 'table', type: 'Table', columns: ['Plan', 'Price', 'Notes'], tones: ['success', 'danger'],
			rows: [['Base', '$10', 'Good for one person'], ['<b>Pro</b>', '-', 'Teams']],
		},
		{ id: 'steps', type: 'List', ordered: true, items: ['Pick', 'Pay'] },
		{ id: 'done', type: 'Progress', label: 'Design', value: 60, tone: 'warning' },
		{ id: 'next', type: 'Progress', label: 'Build', value: 10 },
		{ id: 'chart', type: 'Chart', label: 'Sales', labels: ['Mon', 'Tue'], values: [568, 624000] },
		{ id: 'more', type: 'Card', title: 'Later', children: [] },
		{ id: 'note', type: 'Callout', title: 'Tip', text: 'Prices are monthly' },
		{ id: 'muted', type: 'Text', tone: 'muted', text: '<i>Compare</i>' },
		{ id: 'skip', type: 'Button', label: 'Skip', variant: 'outline' },
		{ id: 'book', type: 'Button', label: 'Book' },
	]
	pending(ui.slice(0, 1))
	expect(slot('card-title')?.textContent).toBe('<b>Plans</b>')
	expect(slot('card-action')?.textContent).toBe('Draft')
	expect(slot('card-content')).toBeNull()
	pending(ui.slice(0, 2))
	expect(slot('card-content')?.querySelector('section > h3')?.textContent).toBe('Options')
	expect(slot('table')).toBeNull()
	pending(ui, true)
	const content = slot('message-content')!
	const root = slot('card-content')!
	expect(content.querySelector('b, i')).toBeNull()
	expect([...root.children].map(child => child.textContent?.slice(0, 7))).toEqual(['BestPro', 'Options', 'TipPric', '<i>Comp', 'BookSki'])
	expect(root.className).toContain('[&>section:not(:first-child)]:border-t')
	expect(content.textContent).toMatch(/^AssistantBefore<b>Plans<\/b>DraftMonthly.*Part of this reply could not be shown\.After$/)
	// Headings nest under the page's h1: the block title, then Sections and tiles one level per container.
	expect([slot('card-title')?.getAttribute('role'), slot('card-title')?.getAttribute('aria-level')]).toEqual(['heading', '2'])
	expect([...root.querySelectorAll('h2, h3, h4')].map(heading => heading.tagName + heading.textContent)).toEqual(['H3Pro', 'H3Options', 'H4Later'])
	// Only the badged tile is ringed in its tone, and its badge sits outside the title's line.
	const [tile, later] = root.querySelectorAll('[data-slot=block-tile]')
	expect(tile.className).toContain('inset-ring-success/50')
	expect(later.className).not.toContain('inset-ring')
	expect(tile.querySelector('h3')?.parentElement).toBe(tile)
	expect(tile.querySelector('[data-slot=chip]')?.parentElement?.className).toContain('absolute')
	const metric = root.querySelector('[data-slot=block-tile] [data-slot=block-metric]')!
	expect(metric.textContent).toBe('Price$25<i>monthly</i>')
	expect(metric.querySelector('[aria-hidden=true]')?.className).toContain('i-lucide-check-circle')
	expect(root.querySelector(':scope > div > div')?.className).toContain('@md/grid:grid-cols-2')
	const [plan, price, notes] = [0, 1, 2].map(j => [...content.querySelectorAll(`tr > :nth-child(${j + 1})`)])
	expect(plan.map(cell => cell.textContent)).toEqual(['Plan', 'Base', '<b>Pro</b>'])
	expect(plan.slice(1).map(cell => cell.querySelector('[aria-hidden=true]')?.className.match(/bg-\w+/)?.[0])).toEqual(['bg-success', 'bg-danger'])
	for (const cell of plan) expect(cell.hasAttribute('data-align')).toBe(false)
	// Short words keep their width; only a column with a long cell wraps.
	for (const cell of plan.slice(1)) expect(cell.className).not.toContain('!whitespace-normal')
	for (const cell of notes.slice(1)) expect(cell.className).toContain('!whitespace-normal')
	for (const cell of price) expect(cell.getAttribute('data-align')).toBe('right')
	const steps = [...content.querySelectorAll('ol[role=list] li')]
	expect(steps.map(item => item.querySelector('span:last-child')?.textContent)).toEqual(['Pick', 'Pay'])
	for (const item of steps) expect(item.firstElementChild?.getAttribute('aria-hidden')).toBe('true')
	const [design, build] = content.querySelectorAll('[role=progressbar]')
	expect([design.getAttribute('aria-label'), design.getAttribute('aria-valuenow')]).toEqual(['Design', '60'])
	expect(design.className).toContain('!bg-warning')
	expect(build.className).toContain('!bg-muted-foreground')
	expect(content.querySelector('[role=note]')?.textContent).toBe('TipPrices are monthly')
	expect(content.querySelector('[role=note]')?.className).toContain('!bg-transparent')
	expect(content.querySelector('[role=alert]')).toBeNull()
	const bars = content.querySelector('[data-slot=chart-bar]')!
	expect(bars.getAttribute('aria-label')).toBe('Sales')
	// Compact numbers, so the axis never shows a grouping mark that reads as a decimal in another language.
	expect([...bars.querySelectorAll('[role=img]')].map(bar => bar.getAttribute('aria-label'))).toEqual(['Mon Sales 568', 'Tue Sales 624k'])
	expect([...bars.querySelectorAll('[data-slot=chart-axis] text')].map(tick => tick.textContent)).not.toContain('600,000')
	expect([...document.querySelectorAll('style')].some(style => style.textContent?.includes('--color-value:var(--chart-2)'))).toBe(true)
	expect(slot('typography-muted')?.textContent).toBe('<i>Compare</i>')
	const actions = slot('block-actions')!
	expect([...actions.children].map(button => button.textContent)).toEqual(['Book', 'Skip'])
})

test('a root that is not a Card is framed like one', () => {
	pending([{ id: 'root', type: 'Section', title: 'Steps', children: ['text'] }, { id: 'text', type: 'Text', text: 'Mix' }])
	expect(document.querySelector('[data-slot=card] > [data-slot=card-content] > section > h2')?.textContent).toBe('Steps')
})

test('a Select shows only the placeholder the model wrote', () => {
	const select = { type: 'Select' as const, name: 'when', label: 'When', options: ['Today'] }
	pending([
		{ id: 'root', type: 'Card', children: ['a', 'b'] },
		{ id: 'a', ...select, placeholder: 'Elegí' }, { id: 'b', ...select, name: 'time' },
	])
	expect([...document.querySelectorAll('[role=combobox]')].map(trigger => trigger.textContent)).toEqual(['Elegí', ''])
	expect(document.body.textContent).not.toContain('Choose an option')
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
		{ id: 'root', type: 'Card', children: ['first', 'second', 'send'] },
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
