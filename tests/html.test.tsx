import type { Stateful, Children } from 'ajo'
import { describe, it, expect, vi, beforeEach } from 'vitest'
import { render as dom } from 'ajo'
import { render } from 'ajo/html'
import { context, current } from 'ajo/context'
import { jsx } from 'ajo/jsx-runtime'
import { loader } from './loader.js'

const Simple = ({ name, children }: { name: string, children: Children }) => (
	<div>
		Hello {name},<br /> and {children}!
	</div>
)

const Self: Stateful<{ name: string, children: Children }> = function* () {
	for (const { name, children } of this) yield (
		<div>
			Hello {name},<br /> and {children}!
		</div>
	)
}

const Section: Stateful<{ name: string }, 'section'> = function* () {
	for (const { name } of this) yield <p>Hello {name}!</p>
}

Section.is = 'section'

const Safe: Stateful = function* () {
	while (true) yield <span>safe</span>
}

const Names = (args: Record<string, unknown>) => Object.keys(args).join()

const Own: Stateful<Record<string, unknown>> = function* (args) {
	while (true) yield Object.keys(args).join()
}

const Conditional = ({ showExtra }: { showExtra: boolean }) => (
	<div>
		<p>Always shown</p>
		{showExtra && <p>Extra content</p>}
		{showExtra ? null : undefined}
	</div>
)

const List: Stateful<{ items: string[] }> = function* () {
	for (const { items } of this) yield (
		<ul>
			{items.map(item => <li key={item}>{item}</li>)}
		</ul>
	)
}

const Thrower = (): null => {
	throw new Error('test')
}

function* Child() {
	while (true) yield <Thrower />
}

function* Boundary() {
	while (true) {
		try {
			yield <Child />
		} catch (e) {
			yield <p>{e instanceof Error ? e.message : String(e)}</p>
		}
	}
}

const Theme = context('light')
const Language = context('en')

const Themed: Stateful = function* () {
	while (true) yield <button class={`theme-${Theme()}`}>{Language() == 'en' ? 'Hello' : 'Bonjour'}</button>
}

const Flat = () => <span class={`theme-${Theme()}`}>{Language() == 'en' ? 'Hello' : 'Bonjour'}</span>

const Provider: Stateful<{ theme: string, language: string, children: Children }> = function* () {
	for (const { theme, language, children } of this) {
		Theme(theme)
		Language(language)
		yield children
	}
}

const vnode = jsx('img', { src: 'x', onerror: 'alert(1)' })

const cases: [string, Children, string][] = [
	['an element', <div>Hello, World!</div>, '<div>Hello, World!</div>'],
	['nested elements', <div><h1>Title</h1><p>Paragraph</p></div>, '<div><h1>Title</h1><p>Paragraph</p></div>'],
	['fragments', <><div>First</div><div>Second</div></>, '<div>First</div><div>Second</div>'],
	['attributes', <div id="test" class="sample">Attributes</div>, '<div id="test" class="sample">Attributes</div>'],
	['boolean attributes', <input type="checkbox" checked disabled />, '<input type="checkbox" checked disabled>'],
	['numeric attributes', <div><input type="number" value={42} min={0} max={100} /><progress value={0.5}></progress></div>, '<div><input type="number" value="42" min="0" max="100"><progress value="0.5"></progress></div>'],
	['numbers and booleans', <div>{42}{true}{false}{null}{undefined}</div>, '<div>42</div>'],
	['void elements', <div><input type="text" /><br /><img src="image.jpg" alt="An image" /><hr /></div>, '<div><input type="text"><br><img src="image.jpg" alt="An image"><hr></div>'],
	['set: attributes as properties only', <div id="test" set:hidden={false} data-test="shown"><button set:onclick={() => { }}>Click me</button></div>, '<div id="test" data-test="shown"><button>Click me</button></div>'],
	['forged vnode-shaped objects as text', { nodeName: 'img', src: 'x', onerror: 'alert(1)' }, '[object Object]'],
	['inherited nodeName properties as text', Object.assign(Object.create({ nodeName: 'img' }), { src: 'x', onerror: 'alert(1)' }), '[object Object]'],
	['copied vnode markers as text', { ...vnode }, '[object Object]'],
	['inherited vnode markers as text', Object.create(vnode), '[object Object]'],
	['own vnode attributes only', jsx('input', Object.assign(Object.create({ autofocus: true, onfocus: 'alert(1)' }), { type: 'text' })), '<input type="text">'],
	['own attr: args only on stateful components', jsx(Safe, Object.create({ 'attr:onmouseover': 'alert(1)' })), '<div><span>safe</span></div>'],
	['null and undefined components', <>{jsx(() => null, {})}{jsx(() => undefined, {})}</>, ''],
	['a stateless component with args and children', <Simple name="world">you</Simple>, '<div>Hello world,<br> and you!</div>'],
	['a stateful component with args, attrs and children', <Self name="world" attr:class="container">you</Self>, '<div class="container"><div>Hello world,<br> and you!</div></div>'],
	['only the caller\'s args on components', <><Names a={1} b={2} /><Own a={1} b={2} attr:id="own" /></>, 'a,b<div id="own">a,b</div>'],
	['a stateful component on a built-in element', <Section name="world" attr:class="container" />, '<section class="container"><p>Hello world!</p></section>'],
	['conditional content', <><Conditional showExtra={true} /><Conditional showExtra={false} /></>, '<div><p>Always shown</p><p>Extra content</p></div><div><p>Always shown</p></div>'],
	['a keyed list', <List items={['Apple', 'Banana', 'Cherry']} />, '<div><ul><li>Apple</li><li>Banana</li><li>Cherry</li></ul></div>'],
	['an error caught from children', <Boundary />, '<div><p>test</p></div>'],
	['context defaults', <><Themed /><Flat /></>, '<div><button class="theme-light">Hello</button></div><span class="theme-light">Hello</span>'],
	['contexts set by an ancestor', <Provider theme="dark" language="fr"><Themed /><Flat /></Provider>, '<div><div><button class="theme-dark">Bonjour</button></div><span class="theme-dark">Bonjour</span></div>'],
	['contexts through stateless components and elements', <Provider theme="dark" language="fr"><section><Simple name="x"><Themed /></Simple></section></Provider>, '<div><section><div>Hello x,<br> and <div><button class="theme-dark">Bonjour</button></div>!</div></section></div>'],
	['nested context values', <Provider theme="dark" language="fr"><Flat /><Provider theme="blue" language="en"><Flat /></Provider><Flat /></Provider>, '<div><span class="theme-dark">Bonjour</span><div><span class="theme-blue">Hello</span></div><span class="theme-dark">Bonjour</span></div>'],
]

describe('DOM and SSR parity', () => {

	beforeEach(() => {
		dom(null, document.body)
	})

	it.each(cases)('should render %s alike and hydrate it in place', (_, h, html) => {

		expect(render(h)).toBe(html)

		document.body.innerHTML = html

		const markup = document.body.innerHTML, nodes = [...document.body.querySelectorAll('*')]

		dom(h, document.body)

		expect(document.body.innerHTML).toBe(markup)
		expect([...document.body.querySelectorAll('*')].filter((node, i) => node != nodes[i])).toEqual([])

		dom(null, document.body)
		dom(h, document.body)

		expect(document.body.innerHTML).toBe(markup)
	})
})

describe('render', () => {

	it('should export only render', async () => {

		expect(Object.keys(await import('ajo/html'))).toEqual(['render'])
	})

	it('should close command but not keygen', () => {

		expect(render(jsx('command', {}))).toBe('<command></command>')
		expect(render(jsx('keygen', {}))).toBe('<keygen>')
	})

	it('should escape attribute values', () => {

		const html = render(<div data-text="<script>alert('XSS')</script>">Safe</div>)

		expect(html).toBe('<div data-text="&#60;script&#62;alert(&#39;XSS&#39;)&#60;/script&#62;">Safe</div>')
	})

	it('should escape text content', () => {

		const html = render(<div>{'<script>alert("XSS")</script>'}</div>)

		expect(html).toBe('<div>&#60;script&#62;alert(&#34;XSS&#34;)&#60;/script&#62;</div>')
	})

	it('should render primitive top-level values without throwing', () => {

		expect(render(null)).toBe('')
		expect(render(false)).toBe('')
		expect(render(undefined)).toBe('')
		expect(render(1n)).toBe('1')
		expect(render(Symbol('x'))).toBe('Symbol(x)')
	})

	it('should not emit unsafe tag or attribute names', () => {

		expect(render(jsx('img', { src: 'x', ['onerror=alert(1)']: true }))).toBe('<img src="x">')
		expect(render(jsx('div><script>alert(1)</script><div', { children: 'safe text' }))).toBe('<div>safe text</div>')
	})

	it('should not copy polluted Object.prototype attrs onto stateful components', () => {

		Object.defineProperty(Object.prototype, 'attr:onmouseover', {
			configurable: true,
			enumerable: true,
			writable: true,
			value: 'alert(1)',
		})

		try {
			expect(render(<Safe />)).toBe('<div><span>safe</span></div>')
		} finally {
			delete (Object.prototype as Record<string, unknown>)['attr:onmouseover']
		}
	})

	it('should run a stateful component once and finish it', () => {

		const init = vi.fn()
		const loop = vi.fn()
		const end = vi.fn()

		const Component: Stateful<{ name: string }> = function* () {

			init()

			try {
				for (const { name } of this) {
					loop()
					yield <div>Hello {name}!</div>
				}
			} finally {
				end()
			}
		}

		const html = render(<Component name="world" attr:class="container" />)

		expect(html).toBe('<div class="container"><div>Hello world!</div></div>')
		expect(init).toHaveBeenCalledTimes(1)
		expect(loop).toHaveBeenCalledTimes(1)
		expect(end).toHaveBeenCalledTimes(1)
	})

	it('should restore the current host after each component and leave none after a render', () => {

		const NameContext = context('fallback')

		const Inner: Stateful = function* () {
			NameContext('inner')
			while (true) yield 'inner'
		}

		const Thrower = () => { throw new Error('boom') }

		const Outer: Stateful = function* () {
			NameContext('outer')
			while (true) {
				try {
					yield <><Inner /><Thrower /></>
				} catch {
					yield 'caught:' + NameContext()
				}
			}
		}

		expect(render(<Outer />)).toBe('<div>caught:outer</div>')

		expect(current()).toBeNull()

		const Reader = () => <span>{NameContext()}</span>

		expect(render(<Reader />)).toBe('<span>fallback</span>')
	})

	it('should start no fetch from the loader clove', () => {

		const fetch = vi.fn(() => new Promise(() => { }))

		vi.stubGlobal('fetch', fetch)

		const User: Stateful<{ id: number }> = function* () {

			const q = loader<{ name: string }>(this)

			for (const { id } of this) {
				q.load(`/api/users/${id}`)
				yield q.loading ? 'loading' : q.data!.name
			}
		}

		try {
			expect(render(<User id={1} />)).toBe('<div>loading</div>')
			expect(fetch).not.toHaveBeenCalled()
		} finally {
			vi.unstubAllGlobals()
		}
	})

	it('should provide an aborted this.signal after SSR', () => {

		let signal: AbortSignal | null = null

		const Component: Stateful = function* () {
			signal = this.signal
			while (true) yield <div>test</div>
		}

		render(<Component />)

		expect(signal).toBeInstanceOf(AbortSignal)
		expect(signal!.aborted).toBe(true)
	})
})
