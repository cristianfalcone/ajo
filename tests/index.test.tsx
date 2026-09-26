import type { Children, Stateful } from 'ajo'
import { describe, it, expect, beforeEach, vi } from 'vitest'
import { render } from 'ajo'
import { context, current } from 'ajo/context'
import { jsx } from 'ajo/jsx-runtime'

describe('render', () => {

	it('should export only defaults and render', async () => {

		expect(Object.keys(await import('ajo')).sort()).toEqual(['defaults', 'render'])
	})

	beforeEach(() => {
		render(null, document.body)
	})

	it('should render a simple element', () => {

		render(<div>Hello, World!</div>, document.body)

		expect(document.body.innerHTML).toBe('<div>Hello, World!</div>')
	})

	it('should render nested elements', () => {

		render(
			<div>
				<h1>Title</h1>
				<p>Paragraph</p>
			</div>,
			document.body
		)

		expect(document.body.innerHTML).toBe('<div><h1>Title</h1><p>Paragraph</p></div>')
	})

	it('should render fragments', () => {

		render(
			<>
				<div>First</div>
				<div>Second</div>
			</>,
			document.body
		)

		expect(document.body.innerHTML).toBe('<div>First</div><div>Second</div>')
	})

	it('should render with attributes', () => {

		render(<div id="test" class="sample">Attributes</div>, document.body)

		expect(document.body.innerHTML).toBe('<div id="test" class="sample">Attributes</div>')
	})

	it('should handle boolean attributes', () => {

		render(<input type="checkbox" checked disabled />, document.body)

		const input = document.body.querySelector('input')

		expect(input).not.toBeNull()
		expect(input!.checked).toBe(true)
		expect(input!.disabled).toBe(true)
	})

	it('should render numbers and booleans correctly', () => {

		render(<div>{42}</div>, document.body)

		expect(document.body.innerHTML).toBe('<div>42</div>')

		render(<div>{true}</div>, document.body)

		expect(document.body.innerHTML).toBe('<div></div>')
	})

	it('should render forged vnode-shaped objects as text', () => {

		render({ nodeName: 'img', src: 'x', onerror: 'window.__xss = true' }, document.body)

		expect(document.body.querySelector('img')).toBeNull()
		expect(document.body.textContent).toBe('[object Object]')
	})

	it('should not treat inherited nodeName properties as vnodes', () => {

		render(Object.assign(Object.create({ nodeName: 'img' }), {
			src: 'x',
			onerror: 'window.__xss = true',
		}), document.body)

		expect(document.body.querySelector('img')).toBeNull()
		expect(document.body.textContent).toBe('[object Object]')
	})

	it('should not treat copied or inherited vnode markers as vnodes', () => {

		const vnode = jsx('img', { src: 'x', onerror: 'window.__xss = true' })

		render({ ...vnode }, document.body)

		expect(document.body.querySelector('img')).toBeNull()
		expect(document.body.textContent).toBe('[object Object]')

		render(Object.create(vnode), document.body)

		expect(document.body.querySelector('img')).toBeNull()
		expect(document.body.textContent).toBe('[object Object]')
	})

	it('should render SVG elements', () => {

		const ns = 'http://www.w3.org/2000/svg'

		render(
			<svg xmlns={ns} width="100" height="100" class="icon">
				<circle class="dot" cx="50" cy="50" r="40" stroke="green" stroke-width="4" fill="yellow" />
			</svg>,
			document.body
		)

		const svg = document.body.querySelector('svg')
		const circle = document.body.querySelector('circle')

		expect(svg).not.toBeNull()
		expect(circle).not.toBeNull()
		expect(svg!.namespaceURI).toBe(ns)
		expect(circle!.namespaceURI).toBe(ns)
		expect(svg!.getAttribute('class')).toBe('icon')
		expect(circle!.getAttribute('class')).toBe('dot')
	})

	it('should not render set: prefixed attributes', () => {

		render(
			<button set:onclick={() => { }} data-testid="test-button">
				Click me
			</button>,
			document.body
		)

		const button = document.body.querySelector('button')

		expect(button).not.toBeNull()
		expect(button!.getAttribute('set:onclick')).toBeNull()
		expect(button!.getAttribute('onclick')).toBeNull()
		expect(button!.getAttribute('data-testid')).toBe('test-button')
	})

	it('should start rendering from the provided child node', () => {

		document.body.innerHTML = '<p>Keep</p><div>Replace me</div><div>Remove me</div>'

		const [before, start] = Array.from(document.body.children)

		render(
			<section>
				<span>New content</span>
			</section>,
			document.body,
			start
		)

		expect(document.body.firstElementChild).toBe(before)
		expect(document.body.innerHTML).toBe('<p>Keep</p><section><span>New content</span></section>')
	})

	it('should stop rendering before the provided ref node', () => {

		document.body.innerHTML = '<header>Before</header><main>Old main</main><aside>Old aside</aside><footer>After</footer>'

		const [header, main, , footer] = Array.from(document.body.children)

		render(
			<>
				<main>
					<p>Updated</p>
				</main>
				<aside>Updated aside</aside>
			</>,
			document.body,
			main,
			footer
		)

		expect(document.body.firstElementChild).toBe(header)
		expect(document.body.lastElementChild).toBe(footer)
		expect(document.body.innerHTML).toBe('<header>Before</header><main><p>Updated</p></main><aside>Updated aside</aside><footer>After</footer>')
	})

	it('should remove nodes inside the range without touching the ref node', () => {

		document.body.innerHTML = '<header>Before</header><main>Old main</main><section>Remove me</section><footer>After</footer>'

		const [header, main, , footer] = Array.from(document.body.children)

		render(
			<main>New main</main>,
			document.body,
			main,
			footer
		)

		expect(document.body.firstElementChild).toBe(header)
		expect(document.body.lastElementChild).toBe(footer)
		expect(document.body.innerHTML).toBe('<header>Before</header><main>New main</main><footer>After</footer>')
	})

	it('should not reconcile the ref node when a bounded range grows', () => {

		document.body.innerHTML = '<ul><li id="old">old</li><li id="sentinel" data-guard="keep">sentinel</li></ul>'

		const ul = document.querySelector('ul')!
		const [start, sentinel] = Array.from(ul.children)

		render(
			<>
				<li id="first">first</li>
				<li id="extra">extra</li>
			</>,
			ul,
			start,
			sentinel
		)

		expect(sentinel.id).toBe('sentinel')
		expect(sentinel.getAttribute('data-guard')).toBe('keep')
		expect(ul.innerHTML).toBe('<li id="first">first</li><li id="extra">extra</li><li id="sentinel" data-guard="keep">sentinel</li>')
	})

	it('should support keyed nodes inside bounded ranges', () => {

		document.body.innerHTML = '<ul><li id="old">old</li><li id="sentinel">sentinel</li></ul>'

		const ul = document.querySelector('ul')!
		const [start, sentinel] = Array.from(ul.children)

		render(<li key="next" id="new">new</li>, ul, start, sentinel)

		expect(ul.innerHTML).toBe('<li id="new">new</li><li id="sentinel">sentinel</li>')
	})

	it('should not advance the attribute cache when a setter throws', () => {

		const onclick = vi.fn()

		render(jsx('button', { children: 'Go' }), document.body)

		const button = document.querySelector('button')!

		Object.defineProperty(button, 'guard', {
			configurable: true,
			set(value) {
				if (value == 'boom') throw new Error('boom')
			},
		})

		render(jsx('button', { 'set:guard': 'ok', 'set:onclick': onclick, children: 'Go' }), document.body)

		expect(() => render(jsx('button', { 'set:guard': 'boom', 'set:onclick': null, children: 'Go' }), document.body)).toThrow('boom')
		expect(button.onclick).toBe(onclick)

		render(jsx('button', { 'set:guard': 'ok', 'set:onclick': null, children: 'Go' }), document.body)

		expect(button.onclick).toBeNull()
	})
})

describe('components', () => {

	beforeEach(() => {
		render(null, document.body)
	})

	it('should render null and undefined correctly', () => {

		const NullComponent = () => null

		render(<NullComponent />, document.body)

		expect(document.body.innerHTML).toBe('')

		const UndefinedComponent = () => undefined

		render(<UndefinedComponent />, document.body)

		expect(document.body.innerHTML).toBe('')
	})

	it('should render a stateless component with attrs and children', () => {

		const Simple = ({
			name,
			children,
		}: {
			name: string
			children: Children
		}) => (
			<div class="container">
				Hello {name},<br /> and {children}!
			</div>
		)

		render(<Simple name="world">you</Simple>, document.body)

		expect(document.body.innerHTML).toBe('<div class="container">Hello world,<br> and you!</div>')
	})

	it('should hydrate a stateless component', () => {

		const fn = vi.fn()

		const Simple = () => (
			<div class="container" set:onclick={fn} ref={el => ref = el}>
				Hello world
			</div>
		)

		const html = '<div class="container">Hello world</div>'

		let ref: HTMLDivElement | null = null

		document.body.innerHTML = html

		render(<Simple />, document.body)

		expect(document.body.innerHTML).toBe(html)
		expect(ref!.onclick).toBe(fn)

		ref!.click()

		expect(fn).toHaveBeenCalled()
	})

	it('should render a stateful component with attrs and children', () => {

		const Self: Stateful<{ name: string, children: Children }> = function* () {
			for (const { name, children } of this) yield (
				<div>
					Hello {name},<br /> and {children}!
				</div>
			)
		}

		render(
			<Self name="world" attr:class="container">
				you
			</Self>,
			document.body
		)

		expect(document.body.innerHTML).toBe('<div class="container"><div>Hello world,<br> and you!</div></div>')
	})

	it('should not copy inherited attr: args on stateful components', () => {

		const Component: Stateful = function* () {
			while (true) yield <span>safe</span>
		}

		const args = Object.create({ 'attr:onmouseover': 'alert(1)' })

		render(jsx(Component, args), document.body)

		expect(document.body.firstElementChild!.getAttribute('onmouseover')).toBeNull()
		expect(document.body.innerHTML).toBe('<div><span>safe</span></div>')
	})

	it('should reuse the same stateful component instance', () => {

		const Self: Stateful<{ name: string }> = function* () {
			for (const { name } of this) yield (
				<div
					ref={(el) => {
						ref = el
						count++
					}}
				>
					Hello {name}!
				</div>
			)
		}

		let ref: HTMLDivElement | null = null, count = 0

		render(<Self name="world" attr:class="container" />, document.body)

		expect(document.body.innerHTML).toBe('<div class="container"><div>Hello world!</div></div>')

		const firstDiv = ref

		render(<Self name="you" />, document.body)

		const secondDiv = ref

		expect(document.body.innerHTML).toBe('<div><div>Hello you!</div></div>')
		expect(firstDiv).toBe(secondDiv)
		expect(count).toBe(2)
	})

	it('should extend a built-in element', () => {

		const Self: Stateful<{ name: string }, 'section'> = function* () {
			for (const { name } of this) yield <div>Hello {name}!</div>
		}

		Self.is = 'section'

		render(<Self name="world" attr:class="container" />, document.body)

		expect(document.body.innerHTML).toBe('<section class="container"><div>Hello world!</div></section>')
	})

	it('should properly use generator function', () => {

		const html = '<section class="container"><span>Hello world!</span></section>'

		document.body.innerHTML = html

		const el = document.querySelector(
			'[class="container"]'
		) as typeof ref

		let ref: ThisParameterType<typeof Self> | null = null
		let child: HTMLSpanElement | null = null

		const init = vi.fn()
		const loop = vi.fn()
		const end = vi.fn()
		const click = vi.fn()

		const Self: Stateful<{ name: string }, 'section'> = function* () {

			init()

			try {
				for (const { name } of this) {
					loop()
					yield (
						<span ref={(el) => (child = el)} set:onclick={click}>
							Hello {name}!
						</span>
					)
				}
			} finally {
				end()
			}
		}

		Self.is = 'section'

		render(
			<Self
				name="world"
				ref={(el) => (ref = el)}
				attr:class="container"
			/>,
			document.body
		)

		child!.click()

		expect(document.body.innerHTML).toBe(html)
		expect(init).toHaveBeenCalledTimes(1)
		expect(loop).toHaveBeenCalledTimes(1)
		expect(click).toHaveBeenCalledTimes(1)
		expect(end).not.toHaveBeenCalled()
		expect(el).toBe(ref)
		expect(child!.innerHTML).toBe('Hello world!')

		el!.next()

		expect(loop).toHaveBeenCalledTimes(2)

		render(null, document.body)

		expect(end).toHaveBeenCalledTimes(1)
		expect(ref).toBe(null)
		expect(child).toBe(null)
	})

	it('should catch errors from children', () => {

		function Thrower() {
			throw new Error('test')
		}

		function* Child() {
			while (true) yield <Thrower />
		}

		function* Parent() {
			while (true) {
				try {
					yield <Child />
				} catch (e) {
					yield <div>{e instanceof Error ? e.message : String(e)}</div>
				}
			}
		}

		render(<Parent />, document.body)

		expect(document.body.innerHTML).toBe('<div><div>test</div></div>')
	})

	it('should pass the original error through non-catching components', () => {

		class Custom extends Error {}

		const thrown = new Custom('custom')

		let caught: unknown

		function Thrower(): null {
			throw thrown
		}

		function* Middle() {
			while (true) yield <Thrower />
		}

		function* Child() {
			while (true) yield <Middle />
		}

		function* Parent() {
			while (true) {
				try {
					yield <Child />
				} catch (e) {
					caught = e
					yield <p>caught</p>
				}
			}
		}

		render(<Parent />, document.body)

		expect(caught).toBe(thrown)
		expect(document.body.innerHTML).toBe('<div><p>caught</p></div>')
	})

	it('should render and update simple elements', () => {

		const App: Stateful = function* () {

			let count = 0

			const increment = () => this.next(() => count++)

			while (true) yield <button set:onclick={increment}>Count: {count}</button>
		}

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><button>Count: 0</button></div>')

		document.querySelector('button')!.click()

		expect(document.body.innerHTML).toBe('<div><button>Count: 1</button></div>')
	})

	it('should handle conditional rendering', () => {

		const App: Stateful = function* () {

			let showExtra = false

			const toggle = () => this.next(() => showExtra = !showExtra)

			while (true) yield (
				<div>
					<button set:onclick={toggle}>Toggle</button>
					{showExtra && <p>Extra content</p>}
				</div>
			)
		}

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><button>Toggle</button></div></div>')

		document.querySelector('button')!.click()

		expect(document.body.innerHTML).toBe('<div><div><button>Toggle</button><p>Extra content</p></div></div>')
	})

	it('should handle list rendering and updates', () => {

		const App: Stateful = function* () {

			let items = ['Apple', 'Banana']

			const addItem = () => this.next(() => items.push('Cherry'))

			while (true) yield (
				<>
					<ul>
						{items.map(item => <li key={item}>{item}</li>)}
					</ul>
					<button set:onclick={addItem}>Add Item</button>
				</>
			)
		}

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><ul><li>Apple</li><li>Banana</li></ul><button>Add Item</button></div>')

		document.querySelector('button')!.click()

		expect(document.body.innerHTML).toBe('<div><ul><li>Apple</li><li>Banana</li><li>Cherry</li></ul><button>Add Item</button></div>')
	})

	it('should handle form inputs and state', () => {

		const App: Stateful = function* () {

			let inputValue = ''

			const handleInput = (e: Event) => this.next(() => inputValue = (e.target as HTMLInputElement).value)

			while (true) yield (
				<>
					<input type="text"  value={inputValue} set:oninput={handleInput} />
					<p>You typed: {inputValue}</p>
				</>
			)
		}

		render(<App />, document.body)

		const input = document.querySelector('input')

		input!.value = 'Hello, Ajo!'
		input!.dispatchEvent(new Event('input'))

		expect(document.body.innerHTML).toBe('<div><input type="text" value="Hello, Ajo!"><p>You typed: Hello, Ajo!</p></div>')
	})

	it('should handle custom events', () => {

		const CustomButton: Stateful<{ onCustomClick: () => void }> = function* () {
			for (const { onCustomClick } of this) {
				yield <button set:onclick={onCustomClick}>Custom Button</button>
			}
		}

		const App: Stateful = function* () {

			let clickCount = 0

			const handleCustomClick = () => this.next(() => clickCount++)

			while (true) yield (
				<>
					<CustomButton onCustomClick={handleCustomClick} />
					<p>Clicks: {clickCount}</p>
				</>
			)
		}

		render(<App />, document.body)

		document.querySelector('button')!.click()

		expect(document.body.innerHTML).toBe('<div><div><button>Custom Button</button></div><p>Clicks: 1</p></div>')
	})

	it('should handle component lifecycle', () => {

		const lifecycleEvents: string[] = []

		const ChildComponent: Stateful = function* () {

			lifecycleEvents.push('Child mounted')

			try {
				while (true) yield <div>Child Component</div>
			} finally {
				lifecycleEvents.push('Child unmounted')
			}
		}

		const App: Stateful = function* () {

			let showChild = true

			const toggleChild = () => this.next(() => showChild = !showChild)

			lifecycleEvents.push('Parent mounted')

			try {
				while (true) yield (
					<div>
						<button set:onclick={toggleChild}>Toggle Child</button>
						{showChild && <ChildComponent />}
					</div>
				)
			} finally {
				lifecycleEvents.push('Parent unmounted')
			}
		}

		render(<App />, document.body)

		expect(lifecycleEvents).toEqual(['Parent mounted', 'Child mounted'])

		document.querySelector('button')!.click()

		expect(lifecycleEvents).toEqual(['Parent mounted', 'Child mounted', 'Child unmounted'])

		document.querySelector('button')!.click()

		expect(lifecycleEvents).toEqual(['Parent mounted', 'Child mounted', 'Child unmounted', 'Child mounted'])

		render(null, document.body)

		expect(lifecycleEvents).toEqual(['Parent mounted', 'Child mounted', 'Child unmounted', 'Child mounted', 'Child unmounted', 'Parent unmounted'])
	})

	it('should handle async operations', async () => {

		vi.useFakeTimers()

		const AsyncComponent: Stateful = function* () {

			let data = 'Loading...'

			const fetchData = async () => {

				await new Promise(resolve => setTimeout(resolve, 1000))

				this.next(() => data = 'Data loaded')
			}

			fetchData()

			while (true) yield <div>{data}</div>
		}

		render(<AsyncComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><div>Loading...</div></div>')

		await vi.runAllTimersAsync()

		expect(document.body.innerHTML).toBe('<div><div>Data loaded</div></div>')

		vi.useRealTimers()
	})

	it('should replace stateful component when generator function changes without key', () => {

		const PageA: Stateful = function* () {
			let i = 0
			while (true) yield <span>A{i++}</span>
		}

		const PageB: Stateful = function* () {
			let i = 0
			while (true) yield <span>B{i++}</span>
		}

		let useA = true

		const App: Stateful = function* () {
			while (true) yield (useA ? <PageA /> : <PageB />)
		}

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><span>A0</span></div></div>')

		useA = false

		render(<App />, document.body)

		// Expect a fresh instance of PageB, not reuse of PageA
		expect(document.body.innerHTML).toBe('<div><div><span>B0</span></div></div>')

		// Subsequent updates should advance PageB, not PageA
		const pageWrapper = document.querySelector('div > div') as ThisParameterType<typeof PageB>
		pageWrapper.next()

		expect(document.body.innerHTML).toBe('<div><div><span>B1</span></div></div>')
	})

	it('should work with args, this.next(), and cleanup', () => {

		type Args = { label: string }

		const events: string[] = []

		const Counter: Stateful<Args, 'article'> = function* ({ label }) {

			let count = 0

			this.signal.addEventListener('abort', () => events.push('abort'))

			for ({} of this) {
				yield <span>{label}:{count}</span>
				count++
			}
		}

		Counter.is = 'article'

		let ref: ThisParameterType<typeof Counter> | null = null

		render(<Counter ref={e => ref = e} label="x" />, document.body)

		expect(document.body.innerHTML).toBe('<article><span>x:0</span></article>')

		ref!.next()

		expect(document.body.innerHTML).toBe('<article><span>x:1</span></article>')

		render(null, document.body)

		expect(events).toEqual(['abort'])
	})

	it('should keep the args parameter live across renders', () => {

		const Secret: Stateful<{ isAdmin?: boolean }> = function* (args) {
			while (true) yield <span>{args.isAdmin ? 'secret' : 'public'}</span>
		}

		render(<Secret isAdmin={true} />, document.body)
		render(<Secret />, document.body)

		expect(document.body.textContent).toBe('public')
	})

	it('should take default args only from destructuring', () => {

		const Label: Stateful<{ text?: string }> = function* ({ text = 'default' }) {
			while (true) yield <span>{text}</span>
		}

		// @ts-expect-error Stateful has no default args
		Label.args = { text: 'static' }

		render(<Label />, document.body)

		expect(document.body.textContent).toBe('default')
	})
})

describe('context', () => {

	beforeEach(() => {
		render(null, document.body)
	})

	it('should export only context and a read-only current', async () => {

		expect(Object.keys(await import('ajo/context')).sort()).toEqual(['context', 'current'])
	})

	it('should have no current host after a render and inside a next() callback', () => {

		let host: ThisParameterType<Stateful> | null = null, inside: unknown = 'unset'

		const App: Stateful = function* () {
			host = this
			while (true) yield <span />
		}

		render(<App />, document.body)

		expect(current()).toBeNull()

		host!.next(() => { inside = current() })

		expect(inside).toBeNull()
		expect(current()).toBeNull()
	})

	it('should ignore context calls outside a render, even with an explicit this', () => {

		const ThemeContext = context('light')

		let host: ThisParameterType<Stateful> | null = null

		const App: Stateful = function* () {
			host = this
			while (true) yield <span>{ThemeContext()}</span>
		}

		render(<App />, document.body)

		expect(ThemeContext.call(host, 'dark')).toBe('light')

		host!.next()

		expect(document.body.innerHTML).toBe('<div><span>light</span></div>')
	})

	it('should create and use a context with default value', () => {

		const ThemeContext = context('light')

		const ThemedButton: Stateful = function* () {
			while (true) {
				const theme = ThemeContext()
				yield <button class={`theme-${theme}`}>Click me</button>
			}
		}

		render(<ThemedButton />, document.body)

		expect(document.body.innerHTML).toBe('<div><button class="theme-light">Click me</button></div>')
	})

	it('should set and retrieve context value', () => {

		const UserContext = context<{ name: string } | null>(null)

		const UserProfile: Stateful = function* () {
			while (true) {
				const user = UserContext()
				yield <div>Welcome, {user ? user.name : 'Guest'}!</div>
			}
		}

		const App: Stateful = function* () {
			while (true) {
				UserContext({ name: 'John' })
				yield <UserProfile />
			}
		}

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><div>Welcome, John!</div></div></div>')
	})

	it('should update context and re-render', () => {

		const CountContext = context(0)

		const Counter: Stateful = function* () {
			while (true) {
				const count = CountContext()
				yield <span>Count: {count}</span>
			}
		}

		const App: Stateful = function* () {

			let count = 0

			const increment = () => this.next(() => count++)

			while (true) {
				CountContext(count)
				yield (
					<>
						<Counter />
						<button set:onclick={increment}>Increment</button>
					</>
				)
			}
		}

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><span>Count: 0</span></div><button>Increment</button></div>')

		document.querySelector('button')!.click()

		expect(document.body.innerHTML).toBe('<div><div><span>Count: 1</span></div><button>Increment</button></div>')
	})

	it('should handle multiple contexts', () => {

		const ThemeContext = context('light')
		const LanguageContext = context('en')

		const Component: Stateful = function* () {
			while (true) {
				const theme = ThemeContext()
				const lang = LanguageContext()
				yield <span class={`theme-${theme}`}>{lang === 'en' ? 'Hello' : 'Hola'}</span>
			}
		}

		const App: Stateful = function* () {
			while (true) {
				ThemeContext('dark')
				LanguageContext('es')
				yield <Component />
			}
		}

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><span class="theme-dark">Hola</span></div></div>')
	})

	it('should propagate context through nested components', () => {

		const ColorContext = context('blue')

		const GrandChild: Stateful = function* () {
			while (true) {
				const color = ColorContext()
				yield <span style={`color: ${color}`}>Text</span>
			}
		}

		const Child = () => <div><GrandChild /></div>

		const Parent: Stateful = function* () {
			while (true) {
				ColorContext('red')
				yield <Child />
			}
		}

		render(<Parent />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><div><span style="color: red">Text</span></div></div></div>')
	})

	it('should access context in a stateless component', () => {

		const ThemeContext = context('light')

		const ThemedButton = () => {
			const theme = ThemeContext()
			return <button class={`theme-${theme}`}>Click me</button>
		}

		const App = () => (
			<div>
				<ThemedButton />
			</div>
		)

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><button class="theme-light">Click me</button></div>')
	})

	it('should update context for stateless components', () => {

		const CountContext = context(0)

		const Counter = () => {
			const count = CountContext()
			return <span>Count: {count}</span>
		}

		const App: Stateful = function* () {
			let count = 0

			const increment = () => this.next(() => count++)

			while (true) {
				CountContext(count)
				yield (
					<>
						<Counter />
						<button set:onclick={increment}>Increment</button>
					</>
				)
			}
		}

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><span>Count: 0</span><button>Increment</button></div>')

		document.querySelector('button')!.click()

		expect(document.body.innerHTML).toBe('<div><span>Count: 1</span><button>Increment</button></div>')
	})

	it('should handle multiple contexts in stateless components', () => {

		const ThemeContext = context('light')
		const LanguageContext = context('en')

		const ThemedMultiLingualButton = () => {
			const theme = ThemeContext()
			const lang = LanguageContext()
			return <button class={`theme-${theme}`}>{lang === 'en' ? 'Click me' : 'Cliquez-moi'}</button>
		}

		const App: Stateful = function* () {
			while (true) {
				ThemeContext('dark')
				LanguageContext('fr')
				yield <ThemedMultiLingualButton />
			}
		}

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><button class="theme-dark">Cliquez-moi</button></div>')
	})

	it('should propagate context through nested stateless components', () => {

		const ColorContext = context('blue')

		const GrandChild = () => {
			const color = ColorContext()
			return <span style={`color: ${color}`}>Text</span>
		}

		const Child = () => <div><GrandChild /></div>

		const Parent: Stateful = function* () {
			while (true) {
				ColorContext('red')
				yield <Child />
			}
		}

		render(<Parent />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><span style="color: red">Text</span></div></div>')
	})
})

describe('key special attribute', () => {

	beforeEach(() => {
		document.body.innerHTML = ''
	})

	it('should render a list with keyed items', () => {

		const List = ({ items }: { items: string[] }) => (
			<ul>
				{items.map(item => (
					<li key={item}>{item}</li>
				))}
			</ul>
		)

		const items = ['Apple', 'Banana', 'Cherry']

		render(<List items={items} />, document.body)

		const listItems = document.querySelectorAll('li')

		expect(listItems.length).toBe(3)
		expect(listItems[0].textContent).toBe('Apple')
		expect(listItems[1].textContent).toBe('Banana')
		expect(listItems[2].textContent).toBe('Cherry')
	})

	it('should update keyed list efficiently', () => {

		const List: Stateful<{ items: string[] }> = function* () {
			for (const { items } of this) yield (
				<ul>
					{items.map(item => (
						<li key={item}>{item}</li>
					))}
				</ul>
			)
		}

		let items = ['Apple', 'Banana', 'Cherry']

		render(<List items={items} />, document.body)

		// Initial render
		let listItems = document.querySelectorAll('li')

		expect(listItems.length).toBe(3)

		// Store references to original DOM nodes
		const originalNodes = Array.from(listItems)

		// Update list: remove 'Banana' and add 'Date'
		items = ['Apple', 'Cherry', 'Date']

		render(<List items={items} />, document.body)

		listItems = document.querySelectorAll('li')

		expect(listItems.length).toBe(3)
		expect(listItems[0].textContent).toBe('Apple')
		expect(listItems[1].textContent).toBe('Cherry')
		expect(listItems[2].textContent).toBe('Date')

		// Check if 'Apple' and 'Cherry' nodes are reused
		expect(listItems[0]).toBe(originalNodes[0])
		expect(listItems[1]).toBe(originalNodes[2])

		// 'Date' should be a new node
		expect(listItems[2]).not.toBe(originalNodes[1])
	})

	it('should keep state when a keyed row switches component and then moves', () => {

		const View: Stateful = function* () {
			while (true) yield 'view'
		}

		const Edit: Stateful = function* () {
			let count = 0
			while (true) yield <button set:onclick={() => this.next(() => count++)}>{count}</button>
		}

		const row = (key: string) => <p key={key}>{key}</p>

		render([<View key="a" />, row('b'), row('c')], document.body)

		render([<Edit key="a" />, row('b'), row('c')], document.body)

		const edit = document.querySelector('button')!.parentElement

		document.querySelector('button')!.click()

		render([row('b'), <Edit key="a" />, row('c')], document.body)

		expect(document.body.innerHTML).toBe('<p>b</p><div><button>1</button></div><p>c</p>')
		expect(document.body.children[1] == edit).toBe(true)
	})

	it('should handle keyed elements with the same content but different keys', () => {

		const KeyedComponent: Stateful = function* () {
			while (true) yield (
				<div>Content</div>
			)
		}

		const App: Stateful = function* () {

			let id = 'a'

			const toggle = () => this.next(() => id = id === 'a' ? 'b' : 'a')

			while (true) yield (
				<>
					<KeyedComponent key={id} />
					<button set:onclick={toggle}>Toggle</button>
				</>
			)
		}

		render(<App />, document.body)

		// App host > KeyedComponent host > content div
		const getContent = () => document.querySelector('div > div > div')

		const originalContent = getContent()

		expect(originalContent).not.toBeNull()
		expect(originalContent!.textContent).toBe('Content')

		document.querySelector('button')!.click()

		const newContent = getContent()

		// Content should be the same, but it should be a new DOM node due to different key
		expect(newContent).not.toBeNull()
		expect(newContent!.textContent).toBe('Content')
		expect(newContent).not.toBe(originalContent)
	})

	// Displacing a child that contains focus would blur it (and `before`
	// would skip the move, leaking the node past the trailing cleanup).
	// Insert the matched node in front of it instead: reorders keep the
	// focused node in place, removals leave it behind for the cleanup.
	const focusable = (items: string[]) => items.map(item => (
		<li key={item}>
			{item}
			<button type="button">x</button>
		</li>
	))

	it('should remove a middle keyed item when nothing is focused', () => {

		render(<ul>{focusable(['a', 'b', 'c'])}</ul>, document.body)

		render(<ul>{focusable(['a', 'c'])}</ul>, document.body)

		const texts = Array.from(document.querySelectorAll('li')).map(li => li.textContent)

		expect(texts).toEqual(['ax', 'cx'])
	})

	it('should remove a keyed item that contains focus', () => {

		render(<ul>{focusable(['a', 'b', 'c'])}</ul>, document.body);

		// Click-like focus on the button INSIDE the row about to be removed.
		(document.querySelectorAll('button')[1] as HTMLButtonElement).focus()

		expect(document.activeElement?.closest('li')?.textContent).toBe('bx')

		render(<ul>{focusable(['a', 'c'])}</ul>, document.body)

		const texts = Array.from(document.querySelectorAll('li')).map(li => li.textContent)

		expect(texts).toEqual(['ax', 'cx'])
	})

	it('should remove the first keyed item when it contains focus', () => {

		render(<ul>{focusable(['a', 'b', 'c'])}</ul>, document.body);

		(document.querySelectorAll('button')[0] as HTMLButtonElement).focus()

		render(<ul>{focusable(['b', 'c'])}</ul>, document.body)

		const texts = Array.from(document.querySelectorAll('li')).map(li => li.textContent)

		expect(texts).toEqual(['bx', 'cx'])
	})

	it('should keep focus when reordering around a focused keyed item', () => {

		render(<ul>{focusable(['a', 'b', 'c'])}</ul>, document.body)

		const button = document.querySelectorAll('button')[0] as HTMLButtonElement

		button.focus()

		render(<ul>{focusable(['b', 'c', 'a'])}</ul>, document.body)

		const texts = Array.from(document.querySelectorAll('li')).map(li => li.textContent)

		expect(texts).toEqual(['bx', 'cx', 'ax'])
		expect(document.activeElement).toBe(button)
	})
})

it('should hydrate a server-rendered keyed list', () => {

	document.body.innerHTML = '<div><ul><li>Apple</li><li>Banana</li><li>Cherry</li></ul></div>'

	const List: Stateful<{ items: string[] }> = function* () {
		for (const { items } of this) yield (
			<ul>
				{items.map(item => <li key={item}>{item}</li>)}
			</ul>
		)
	}

	const items = ['Apple', 'Banana', 'Cherry']

	const original = Array.from(document.querySelectorAll('li'))

	render(<List items={items} />, document.body)

	const hydrated = document.querySelectorAll('li')

	// Same order, same text, same DOM nodes
	expect(Array.from(hydrated).map(n => n.textContent)).toEqual(items)
	expect(hydrated[0]).toBe(original[0])
	expect(hydrated[1]).toBe(original[1])
	expect(hydrated[2]).toBe(original[2])
})

it('should remove stale attributes when hydrating reused elements', () => {

	document.body.innerHTML = '<button onclick="alert(document.domain)" data-old="1">Click</button>'

	const original = document.querySelector('button')

	render(<button class="safe">Click</button>, document.body)

	const button = document.querySelector('button')

	expect(button).toBe(original)
	expect(button!.getAttribute('onclick')).toBeNull()
	expect(button!.getAttribute('data-old')).toBeNull()
	expect(button!.getAttribute('class')).toBe('safe')
	expect(button!.textContent).toBe('Click')
})

it('should remove stale attributes when hydrating undefined values', () => {

	document.body.innerHTML = '<button id="stale">Click</button>'

	render(jsx('button', { id: undefined, children: 'Click' }), document.body)

	expect(document.querySelector('button')!.getAttribute('id')).toBeNull()
})

it('should remove stale attributes when hydrating memoized elements', () => {

	document.body.innerHTML = '<a onclick="alert(document.domain)" href="/old">old</a>'

	const original = document.querySelector('a')

	render(<a memo={true} href="/safe">safe</a>, document.body)

	const link = document.querySelector('a')!

	expect(link).toBe(original)
	expect(link.getAttribute('onclick')).toBeNull()
	expect(link.getAttribute('href')).toBe('/safe')
	expect(link.textContent).toBe('safe')
})

describe('skip special attribute', () => {

	beforeEach(() => {
		render(null, document.body)
	})

	it('should not render children when skip is true', () => {

		const Skip = () => (
			<div skip={true}>
				<p>This should not be rendered</p>
			</div>
		)

		render(<Skip />, document.body)

		expect(document.body.innerHTML).toBe('<div></div>')
	})

	it('should render children when skip is false', () => {

		const NoSkip = () => (
			<div skip={false}>
				<p>This should be rendered</p>
			</div>
		)

		render(<NoSkip />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>This should be rendered</p></div>')
	})

	it('should not update children when skip is true', () => {

		let count = 0

		const SkipUpdate: Stateful = function* () {

			while (true) yield (
				<div skip={true}>
					<p>{count}</p>
				</div>
			)
		}

		render(<SkipUpdate />, document.body)

		expect(document.body.innerHTML).toBe('<div><div></div></div>')

		count = 1

		render(<SkipUpdate />, document.body)

		expect(document.body.innerHTML).toBe('<div><div></div></div>')
	})

	it('should update attributes and set: properties but not children when skip is true', () => {

		let oldCalls = 0, newCalls = 0

		render(
			<a href="https://example.com/old" title="old" set:onclick={() => oldCalls++} skip>
				<span>never rendered</span>
			</a>,
			document.body,
		)

		const link = document.body.querySelector('a')!

		expect(link.getAttribute('href')).toBe('https://example.com/old')
		expect(link.getAttribute('title')).toBe('old')
		expect(link.innerHTML).toBe('')

		render(
			<a href="/revoked" set:onclick={() => newCalls++} skip>
				<span>never rendered</span>
			</a>,
			document.body,
		)

		expect(document.body.querySelector('a')).toBe(link)

		expect(link.getAttribute('href')).toBe('/revoked')
		expect(link.getAttribute('title')).toBeNull()
		expect(link.innerHTML).toBe('')

		link.click()

		expect(oldCalls).toBe(0)
		expect(newCalls).toBe(1)
	})

	it('should update children when skip changes from true to false', () => {

		let shouldSkip = true

		const DynamicSkip: Stateful = function* () {
			while (true) yield (
				<div skip={shouldSkip}>
					<p>Content</p>
				</div>
			)
		}

		render(<DynamicSkip />, document.body)

		expect(document.body.innerHTML).toBe('<div><div></div></div>')

		shouldSkip = false

		render(<DynamicSkip />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><p>Content</p></div></div>')
	})

	it('should work with nested components and skip', () => {

		const Child = () => <p>Child content</p>

		const Parent = ({ skip }: { skip: boolean }) => (
			<div skip={skip}>
				<Child />
			</div>
		)

		render(<Parent skip={true} />, document.body)

		expect(document.body.innerHTML).toBe('<div></div>')

		render(<Parent skip={false} />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>Child content</p></div>')
	})

	it('should not affect siblings when skip is used', () => {

		const Sibling = () => (
			<div>
				<p skip={true}>
					<span>Skipped content</span>
				</p>
				<p>Visible content</p>
			</div>
		)

		render(<Sibling />, document.body)

		expect(document.body.innerHTML).toBe('<div><p></p><p>Visible content</p></div>')
	})

	it('should respect skip on host element of stateful component', () => {

		const SkipWrapper: Stateful = function* () {
			while (true) yield <p>This content may or may not be skipped</p>
		}

		render(<SkipWrapper skip={true} />, document.body)

		expect(document.body.innerHTML).toBe('<div></div>')

		render(<SkipWrapper skip={false} />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>This content may or may not be skipped</p></div>')
	})

	it('should update attributes when skip keeps children unmanaged', () => {

		let href: string | null = '/old'
		let title: string | null = 'old'

		const Link = () => jsx('a', { skip: true, href, title, children: 'unmanaged' })

		render(<Link />, document.body)

		href = '/new'
		title = null

		render(<Link />, document.body)

		const link = document.querySelector('a')!

		expect(link.getAttribute('href')).toBe('/new')
		expect(link.getAttribute('title')).toBeNull()
		expect(link.textContent).toBe('')
	})
})

describe('ref special attribute', () => {

	beforeEach(() => {
		render(null, document.body)
	})

	it('should set ref for DOM elements', () => {

		let divRef: HTMLDivElement | null = null

		const RefComponent = () => (
			<div ref={el => divRef = el}>
				Test content
			</div>
		)

		render(<RefComponent />, document.body)

		expect(divRef).not.toBeNull()
		expect(divRef!.textContent).toBe('Test content')
	})

	it('should update ref when component re-renders', () => {

		let buttonRef: HTMLButtonElement | null = null
		let count = 0

		const CounterComponent: Stateful = function* () {
			while (true) yield (
				<button ref={el => buttonRef = el} set:onclick={() => this.next(() => count++)}>
					Count: {count}
				</button>
			)
		}

		render(<CounterComponent />, document.body)

		expect(buttonRef).not.toBeNull()
		expect(buttonRef!.textContent).toBe('Count: 0')

		buttonRef!.click()

		expect(buttonRef).not.toBeNull()
		expect(buttonRef!.textContent).toBe('Count: 1')
	})

	it('should call ref with null when unmounting', () => {

		const refCallback = vi.fn()
		const UnmountTestComponent = () => <div ref={refCallback}>Test</div>

		render(<UnmountTestComponent />, document.body)

		expect(refCallback).toHaveBeenCalledWith(expect.any(HTMLDivElement))

		render(null, document.body)

		expect(refCallback).toHaveBeenLastCalledWith(null)
	})

	it('should work with stateful components', () => {

		type ComponentElement = ThisParameterType<typeof StatefulComponent> | null

		let componentRef: ComponentElement = null

		const StatefulComponent: Stateful = function* () {

			let count = 0

			while (true) {
				yield <div>{count}</div>
				count++
			}
		}

		render(<StatefulComponent ref={el => componentRef = el} />, document.body)

		expect(componentRef).not.toBeNull()
		expect(document.body.innerHTML).toBe('<div><div>0</div></div>')

		componentRef!.next()

		expect(document.body.innerHTML).toBe('<div><div>1</div></div>')
	})

	it('should call ref with null when unmounting a stateful component', () => {

		let ref: ThisParameterType<typeof Self> | null = null

		type Args = {
			name: string
		}

		const Self: Stateful<Args> = function* () {
			for (const { name } of this) yield <div>Hello {name}!</div>
		}

		render(
			<div>
				<Self name="world" ref={(el) => (ref = el)} />
			</div>,
			document.body
		)

		expect(ref).not.toBe(null)

		render(null, document.body)

		expect(ref).toBe(null)
	})

	it('should handle multiple refs', () => {

		let ref1: HTMLDivElement | null = null
		let ref2: HTMLSpanElement | null = null

		const MultiRefComponent = () => (
			<div ref={el => ref1 = el}>
				<span ref={el => ref2 = el}>Multiple refs</span>
			</div>
		)

		render(<MultiRefComponent />, document.body)

		expect(ref1).not.toBeNull()
		expect(ref2).not.toBeNull()
		expect(ref1!.contains(ref2)).toBe(true)
	})

	it('should work with function components that return null', () => {

		const refCallback = vi.fn()

		const NullComponent = (_args: { ref: typeof refCallback }) => null

		render(<NullComponent ref={refCallback} />, document.body)

		expect(refCallback).not.toHaveBeenCalled()
		expect(document.body.innerHTML).toBe('')
	})
})

describe('memo attribute', () => {

	beforeEach(() => {
		render(null, document.body)
	})

	it('should not update memoized element and its children when memo values are the same', () => {

		let count = 0
		let otherProp = 'initial'

		const MemoComponent = () => (
			<div>
				<p>This will always update: {otherProp}</p>
				<div memo={[count]}>
					<p>Memoized count: {count}</p>
					<p>This won't update: {otherProp}</p>
				</div>
			</div>
		)

		render(<MemoComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>This will always update: initial</p><div><p>Memoized count: 0</p><p>This won\'t update: initial</p></div></div>')

		otherProp = 'changed'

		render(<MemoComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>This will always update: changed</p><div><p>Memoized count: 0</p><p>This won\'t update: initial</p></div></div>')
	})

	it('should not update attributes or children when memo values are the same', () => {

		let href = '/old'
		let label = 'old'

		const Link = () => <a memo={0} href={href}>{label}</a>

		render(<Link />, document.body)

		href = '/new'
		label = 'new'

		render(<Link />, document.body)

		const link = document.querySelector('a')!

		expect(link.getAttribute('href')).toBe('/old')
		expect(link.textContent).toBe('old')
	})

	it('should update memoized element and its children when memo values change', () => {

		let count = 0
		let otherProp = 'initial'

		const MemoComponent = () => (
			<div>
				<p>This will always update: {otherProp}</p>
				<div memo={[count]}>
					<p>Memoized count: {count}</p>
					<p>This will update with count: {otherProp}</p>
				</div>
			</div>
		)

		render(<MemoComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>This will always update: initial</p><div><p>Memoized count: 0</p><p>This will update with count: initial</p></div></div>')

		count = 1
		otherProp = 'changed'

		render(<MemoComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>This will always update: changed</p><div><p>Memoized count: 1</p><p>This will update with count: changed</p></div></div>')
	})

	it('should only memo the specific element with memo attribute and its children', () => {

		let count = 0
		let text = 'Hello'

		const MemoComponent = () => (
			<div>
				<p memo={[count]}>
					Memoized count: {count}
					<span>{text}</span>
				</p>
				<p>{text}</p>
			</div>
		)

		render(<MemoComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>Memoized count: 0<span>Hello</span></p><p>Hello</p></div>')

		text = 'World'

		render(<MemoComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>Memoized count: 0<span>Hello</span></p><p>World</p></div>')

		count = 1

		render(<MemoComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>Memoized count: 1<span>World</span></p><p>World</p></div>')
	})

	it('should work with stateful components', () => {

		type Args = {
			count: number
			text: string
		}

		const StatefulMemoComponent: Stateful<Args> = function* () {

			for (const { count, text } of this) yield (
				<div>
					<p>Always updates: {text}</p>
					<div memo={[count]}>
						<p>Memoized count: {count}</p>
						<p>Won't update unless count changes: {text}</p>
					</div>
				</div>
			)
		}

		render(<StatefulMemoComponent count={0} text="initial" />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><p>Always updates: initial</p><div><p>Memoized count: 0</p><p>Won\'t update unless count changes: initial</p></div></div></div>')

		render(<StatefulMemoComponent count={0} text="changed" />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><p>Always updates: changed</p><div><p>Memoized count: 0</p><p>Won\'t update unless count changes: initial</p></div></div></div>')

		render(<StatefulMemoComponent count={1} text="changed again" />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><p>Always updates: changed again</p><div><p>Memoized count: 1</p><p>Won\'t update unless count changes: changed again</p></div></div></div>')
	})

	it('should work when memo is on a parent element of a stateful component', () => {

		let childRef: ThisParameterType<typeof StatefulChild> | null

		type Args = {
			text: string
		}

		const StatefulChild: Stateful<Args> = function* () {

			let internalCount = 0

			for (const { text } of this) {
				yield (
					<div>
						<p>Child internal count: {internalCount}</p>
						<p>Child prop: {text}</p>
					</div>
				)
				internalCount++
			}
		}

		let parentCount = 0
		let childText = 'initial'

		const ParentComponent = () => (
			<div memo={[parentCount]}>
				<p>Parent count: {parentCount}</p>
				<StatefulChild text={childText} ref={el => childRef = el} />
			</div>
		)

		render(<ParentComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>Parent count: 0</p><div><div><p>Child internal count: 0</p><p>Child prop: initial</p></div></div></div>')

		childText = 'updated'

		render(<ParentComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>Parent count: 0</p><div><div><p>Child internal count: 0</p><p>Child prop: initial</p></div></div></div>')

		parentCount = 1

		render(<ParentComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>Parent count: 1</p><div><div><p>Child internal count: 1</p><p>Child prop: updated</p></div></div></div>')

		childRef!.next()

		expect(document.body.innerHTML).toBe('<div><p>Parent count: 1</p><div><div><p>Child internal count: 2</p><p>Child prop: updated</p></div></div></div>')
	})

	it('should work when memo is directly on the stateful component', () => {

		let componentRef: ThisParameterType<typeof MemoStatefulComponent> | null

		type Args = {
			count: number
			text: string
		}

		const MemoStatefulComponent: Stateful<Args> = function* () {

			let internalCount = 0

			for (const { count, text } of this) {
				yield (
					<div memo={[count]}>
						<p>Args count: {count}</p>
						<p>Internal count: {internalCount}</p>
						<p>Text: {text}</p>
					</div>
				)
				internalCount++
			}
		}

		render(<MemoStatefulComponent count={0} text="initial" ref={el => componentRef = el} />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><p>Args count: 0</p><p>Internal count: 0</p><p>Text: initial</p></div></div>')

		componentRef!.next()

		expect(document.body.innerHTML).toBe('<div><div><p>Args count: 0</p><p>Internal count: 0</p><p>Text: initial</p></div></div>')

		render(<MemoStatefulComponent count={0} text="updated" ref={(el) => { componentRef = el }} />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><p>Args count: 0</p><p>Internal count: 0</p><p>Text: initial</p></div></div>')

		render(<MemoStatefulComponent count={1} text="final" ref={(el) => { componentRef = el }} />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><p>Args count: 1</p><p>Internal count: 3</p><p>Text: final</p></div></div>')

		componentRef!.next()

		expect(document.body.innerHTML).toBe('<div><div><p>Args count: 1</p><p>Internal count: 3</p><p>Text: final</p></div></div>')
	})

	it('should work when memo is applied at the component JSX level', () => {

		let componentRef: ThisParameterType<typeof StatefulComponent> | null = null

		type Args = {
			count: number
			text: string
		}

		const StatefulComponent: Stateful<Args> = function* () {

			let internalCount = 0

			for (const { count, text } of this) {
				yield (
					<div>
						<p>Args count: {count}</p>
						<p>Internal count: {internalCount}</p>
						<p>Text: {text}</p>
					</div>
				)
				internalCount++
			}
		}

		let count = 0
		let text = 'initial'

		const ParentComponent = () => (
			<div>
				<p>Parent text: {text}</p>
				<StatefulComponent
					memo={[count]}
					count={count}
					text={text}
					ref={(el) => { componentRef = el }}
				/>
			</div>
		)

		render(<ParentComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>Parent text: initial</p><div><div><p>Args count: 0</p><p>Internal count: 0</p><p>Text: initial</p></div></div></div>')

		text = 'updated'

		render(<ParentComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>Parent text: updated</p><div><div><p>Args count: 0</p><p>Internal count: 0</p><p>Text: initial</p></div></div></div>')

		componentRef!.next()

		expect(document.body.innerHTML).toBe('<div><p>Parent text: updated</p><div><div><p>Args count: 0</p><p>Internal count: 1</p><p>Text: initial</p></div></div></div>')

		count = 1

		render(<ParentComponent />, document.body)

		expect(document.body.innerHTML).toBe('<div><p>Parent text: updated</p><div><div><p>Args count: 1</p><p>Internal count: 2</p><p>Text: updated</p></div></div></div>')

		componentRef!.next()

		expect(document.body.innerHTML).toBe('<div><p>Parent text: updated</p><div><div><p>Args count: 1</p><p>Internal count: 3</p><p>Text: updated</p></div></div></div>')
	})
})

describe('render callback', () => {

	beforeEach(() => {
		render(null, document.body)
	})

	it('should update state via render(fn) callback', () => {

		const App: Stateful = function* () {

			let count = 0

			const onclick = () => this.next(() => count++)

			while (true) yield (
				<button set:onclick={onclick}>Count: {count}</button>
			)
		}

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><button>Count: 0</button></div>')

		document.querySelector('button')!.click()

		expect(document.body.innerHTML).toBe('<div><button>Count: 1</button></div>')
	})

	it('should receive args in render(fn) and use them', () => {

		const App: Stateful<{ step: number }> = function* () {

			let count = 0

			const increment = () => this.next(({ step }) => count += Number(step))

			while (true) yield (
				<button set:onclick={increment}>Count: {count}</button>
			)
		}

		render(<App step={2} />, document.body)

		expect(document.body.innerHTML).toBe('<div><button>Count: 0</button></div>')

		document.querySelector('button')!.click()

		expect(document.body.innerHTML).toBe('<div><button>Count: 2</button></div>')
	})
})

describe('async next', () => {

	beforeEach(() => {
		render(null, document.body)
	})

	it('should return undefined from next() without callback', () => {

		const App: Stateful = function* () {
			while (true) yield <div>Hello</div>
		}

		render(<App />, document.body)

		const el = document.body.firstElementChild as ThisParameterType<typeof App>
		const result = el.next()

		expect(result).toBeUndefined()
	})

	it('should return sync callback value directly', () => {

		const App: Stateful = function* () {
			while (true) yield <div>Hello</div>
		}

		render(<App />, document.body)

		const el = document.body.firstElementChild as ThisParameterType<typeof App>
		const result = el.next(() => 42)

		expect(result).toBe(42)
		expect(result).not.toBeInstanceOf(Promise)
	})

	it('should return a promise from async callback', () => {

		const App: Stateful = function* () {
			while (true) yield <div>Hello</div>
		}

		render(<App />, document.body)

		const el = document.body.firstElementChild as ThisParameterType<typeof App>
		const result = el.next(async () => 42)

		expect(result).toBeInstanceOf(Promise)
	})

	it('should resolve with the async callback result', async () => {

		const App: Stateful = function* () {

			let data = 'loading'

			while (true) yield <div>{data}</div>
		}

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><div>loading</div></div>')

		const el = document.body.firstElementChild as ThisParameterType<typeof App>
		const result = await el.next(async () => {
			return await Promise.resolve('fetched')
		})

		expect(result).toBe('fetched')
	})

	it('should update DOM with sync part of async callback before promise resolves', async () => {

		const App: Stateful = function* () {

			let count = 0

			const inc = () => this.next(async () => {
				count++
				await Promise.resolve()
				return 'done'
			})

			while (true) yield (
				<button set:onclick={inc}>Count: {count}</button>
			)
		}

		render(<App />, document.body)

		expect(document.body.innerHTML).toBe('<div><button>Count: 0</button></div>')

		document.querySelector('button')!.click()

		// count++ runs synchronously before the await, so DOM updates immediately
		expect(document.body.innerHTML).toBe('<div><button>Count: 1</button></div>')
	})

	it('should allow explicit error routing with this.throw()', async () => {

		const Child: Stateful = function* () {
			while (true) yield <div>child</div>
		}

		const Parent: Stateful = function* () {
			while (true) {
				try {
					yield <Child />
				} catch (e) {
					yield <div>{e instanceof Error ? e.message : String(e)}</div>
				}
			}
		}

		render(<Parent />, document.body)

		expect(document.body.innerHTML).toBe('<div><div><div>child</div></div></div>')

		const child = document.body.querySelector('div > div') as ThisParameterType<typeof Child>

		await child.next(async () => {
			try {
				throw new Error('async failure')
			} catch (e) {
				child.throw(e)
			}
		})

		expect(document.body.innerHTML).toBe('<div><div>async failure</div></div>')
	})

	it('should allow post-render work after sync next()', () => {

		const App: Stateful = function* () {

			let count = 0

			while (true) yield (
				<button set:onclick={() => this.next(() => count++)}>Count: {count}</button>
			)
		}

		render(<App />, document.body)

		const el = document.body.firstElementChild as ThisParameterType<typeof App>

		el.next(() => { })

		// DOM was updated synchronously during next()
		expect(document.body.innerHTML).toBe('<div><button>Count: 0</button></div>')
	})

	it('should allow post-render work after async next()', async () => {

		const actions: string[] = []

		const App: Stateful = function* () {

			let count = 0

			while (true) yield (
				<button set:onclick={() => this.next(() => count++)}>Count: {count}</button>
			)
		}

		render(<App />, document.body)

		const el = document.body.firstElementChild as ThisParameterType<typeof App>

		actions.push('before next')

		await el.next(async () => {
			actions.push('async callback')
			await Promise.resolve()
			actions.push('after await inside callback')
		})

		actions.push('after await')

		expect(actions).toEqual(['before next', 'async callback', 'after await inside callback', 'after await'])
	})
})

describe('this.signal', () => {

	beforeEach(() => {
		render(null, document.body)
	})

	it('should provide an AbortSignal that is not aborted during render', () => {

		let signal: AbortSignal | null = null

		const Component: Stateful = function* () {
			signal = this.signal
			while (true) yield <div>test</div>
		}

		render(<Component />, document.body)

		expect(signal).toBeInstanceOf(AbortSignal)
		expect(signal!.aborted).toBe(false)
	})

	it('should abort signal on unmount', () => {

		let signal: AbortSignal | null = null

		const Component: Stateful = function* () {
			signal = this.signal
			while (true) yield <div>test</div>
		}

		render(<Component />, document.body)

		expect(signal!.aborted).toBe(false)

		render(null, document.body)

		expect(signal!.aborted).toBe(true)
	})

	it('should not restart from abort-triggered next during unmount', () => {

		let starts = 0
		let aborts = 0

		const Component: Stateful = function* () {
			starts++
			this.signal.addEventListener('abort', () => {
				aborts++
				this.next()
			})
			while (true) yield <div>test</div>
		}

		render(<Component />, document.body)
		render(null, document.body)

		expect(starts).toBe(1)
		expect(aborts).toBe(1)
		expect(document.body.innerHTML).toBe('')
	})

	it('should not restart from abort-triggered next during an explicit return', () => {

		let starts = 0
		let el: ThisParameterType<typeof Component> | null = null

		const Component: Stateful = function* () {
			starts++
			this.signal.addEventListener('abort', () => this.next())
			while (true) yield <div>test</div>
		}

		render(<Component ref={e => el = e} />, document.body)

		el!.return()

		expect(starts).toBe(1)
		expect(el!.signal.aborted).toBe(true)

		el!.next()

		expect(starts).toBe(2)
	})

	it('should abort signal after generator finally block runs', () => {

		const events: string[] = []

		const Component: Stateful = function* () {
			try {
				while (true) yield <div>test</div>
			} finally {
				events.push(this.signal.aborted ? 'finally:aborted' : 'finally:active')
			}
		}

		render(<Component />, document.body)

		render(null, document.body)

		expect(events).toEqual(['finally:active'])
	})

	it('should auto-remove addEventListener on unmount', () => {

		const handler = vi.fn()

		const Component: Stateful = function* () {
			document.body.addEventListener('click', handler, { signal: this.signal })
			while (true) yield <div>test</div>
		}

		render(<Component />, document.body)

		document.body.click()
		expect(handler).toHaveBeenCalledTimes(1)

		render(null, document.body)

		document.body.click()
		expect(handler).toHaveBeenCalledTimes(1)
	})

	it('should abort child signal when parent removes child', () => {

		let childSignal: AbortSignal | null = null

		const Child: Stateful = function* () {
			childSignal = this.signal
			while (true) yield <div>child</div>
		}

		const Parent: Stateful = function* () {
			let show = true
			while (true) yield (
				<>
					<button set:onclick={() => this.next(() => show = !show)}>toggle</button>
					{show && <Child />}
				</>
			)
		}

		render(<Parent />, document.body)

		expect(childSignal!.aborted).toBe(false)

		document.querySelector('button')!.click()

		expect(childSignal!.aborted).toBe(true)
	})

	it('should provide fresh signal on re-initialization', () => {

		let signals: AbortSignal[] = []
		let el: ThisParameterType<typeof Component> | null = null

		const Component: Stateful = function* () {
			signals.push(this.signal)
			yield <div>test</div>
		}

		render(<Component ref={e => el = e} />, document.body)

		expect(signals).toHaveLength(1)
		expect(signals[0].aborted).toBe(false)

		el!.next() // generator finishes (done: true) → return() → abort

		expect(signals[0].aborted).toBe(true)

		el!.next() // re-initializes with fresh controller + iterator

		expect(signals).toHaveLength(2)
		expect(signals[0]).not.toBe(signals[1])
		expect(signals[1].aborted).toBe(false)
	})

	it('should abort signal after native DOM removal', async () => {

		const events: string[] = []
		let signal: AbortSignal | null = null

		const Component: Stateful = function* () {
			signal = this.signal
			try {
				while (true) yield <span>test</span>
			} finally {
				events.push('finally')
			}
		}

		render(<Component />, document.body)

		document.body.firstElementChild!.remove()

		await Promise.resolve()
		await Promise.resolve()

		expect(signal!.aborted).toBe(true)
		expect(events).toEqual(['finally'])
	})

	it('should forget keyed stateful nodes after native DOM removal', async () => {

		const Component: Stateful<{ label: string }> = function* () {
			for (const { label } of this) yield <span>{label}</span>
		}

		render(<Component key="item" label="one" />, document.body)

		const removed = document.body.firstElementChild!

		removed.remove()

		await Promise.resolve()
		await Promise.resolve()

		render(<Component key="item" label="two" />, document.body)

		expect(document.body.firstElementChild).not.toBe(removed)
		expect(document.body.textContent).toBe('two')
	})
})

describe('post-render work via queueMicrotask', () => {

	beforeEach(() => {
		render(null, document.body)
	})

	it('should run queueMicrotask after DOM is updated on first render', async () => {

		let domContentDuringMicrotask = ''

		const App: Stateful = function* () {
			while (true) {
				queueMicrotask(() => {
					domContentDuringMicrotask = document.body.innerHTML
				})
				yield <p>hello</p>
			}
		}

		render(<App />, document.body)

		// microtask hasn't run yet
		expect(domContentDuringMicrotask).toBe('')

		await Promise.resolve()

		// microtask ran after render() completed
		expect(domContentDuringMicrotask).toBe('<div><p>hello</p></div>')
	})

	it('should run queueMicrotask after DOM is updated on re-render', async () => {

		const snapshots: string[] = []
		let el: ThisParameterType<typeof Counter> | null = null

		const Counter: Stateful = function* () {
			let count = 0
			while (true) {
				queueMicrotask(() => {
					snapshots.push(document.body.innerHTML)
				})
				yield <p>count: {count}</p>
				count++ // runs when generator resumes on next this.next()
			}
		}

		render(<Counter ref={e => el = e} />, document.body)
		await Promise.resolve()

		expect(snapshots).toHaveLength(1)
		expect(snapshots[0]).toContain('count: 0')

		el!.next()
		await Promise.resolve()

		expect(snapshots).toHaveLength(2)
		expect(snapshots[1]).toContain('count: 1')
	})

	it('should see updated DOM when scrolling after render', async () => {

		let container: HTMLUListElement | null = null
		let scrollTopSet = false
		const List: Stateful<{ items: string[] }> = function* () {
			for (const { items } of this) {
				queueMicrotask(() => {
					if (container) {
						container.scrollTop = container.scrollHeight
						scrollTopSet = true
					}
				})
				yield (
					<ul ref={e => container = e as HTMLUListElement}>
						{items.map((item, i) => <li key={i}>{item}</li>)}
					</ul>
				)
			}
		}

		render(<List items={['a', 'b']} />, document.body)
		await Promise.resolve()

		expect(scrollTopSet).toBe(true)
		expect(container).toBeInstanceOf(HTMLUListElement)
		expect(container!.children.length).toBe(2)
	})
})

describe('error handling during cleanup', () => {

	beforeEach(() => {
		render(null, document.body)
	})

	it('should run finally block on unmount', () => {

		const events: string[] = []

		const Component: Stateful = function* () {
			try {
				while (true) yield <div>content</div>
			} finally {
				events.push('finally')
			}
		}

		render(<Component />, document.body)
		render(null, document.body)

		expect(events).toEqual(['finally'])
	})

	it('should run finally blocks depth-first on unmount', () => {

		const events: string[] = []

		const GrandChild: Stateful = function* () {
			try {
				while (true) yield <span>gc</span>
			} finally {
				events.push('grandchild')
			}
		}

		const Child: Stateful = function* () {
			try {
				while (true) yield <GrandChild />
			} finally {
				events.push('child')
			}
		}

		const Parent: Stateful = function* () {
			try {
				while (true) yield <Child />
			} finally {
				events.push('parent')
			}
		}

		render(<Parent />, document.body)
		render(null, document.body)

		expect(events).toEqual(['grandchild', 'child', 'parent'])
	})

	it('should propagate cleanup error to top-level when no boundary exists', () => {

		const events: string[] = []

		const Faulty: Stateful = function* () {
			try {
				while (true) yield <span>faulty</span>
			} finally {
				events.push('faulty:finally')
				throw new Error('cleanup boom')
			}
		}

		render(<Faulty />, document.body)

		expect(() => render(null, document.body)).toThrow('cleanup boom')

		expect(events).toEqual(['faulty:finally'])
	})

	it('should clean up throwing node even when error propagates', () => {

		let signal: AbortSignal | null = null

		const Faulty: Stateful = function* () {
			signal = this.signal
			try {
				while (true) yield <span>faulty</span>
			} finally {
				throw new Error('cleanup boom')
			}
		}

		render(<Faulty />, document.body)

		expect(signal!.aborted).toBe(false)

		try { render(null, document.body) } catch { }

		expect(signal!.aborted).toBe(true)
		expect(document.body.innerHTML).toBe('')
	})

	it('should catch cleanup error in ancestor error boundary via this.throw()', () => {

		const events: string[] = []

		const Faulty: Stateful = function* () {
			try {
				while (true) yield <span>faulty</span>
			} finally {
				throw new Error('cleanup boom')
			}
		}

		const Boundary: Stateful = function* () {
			while (true) {
				try {
					yield <Faulty />
				} catch (e) {
					events.push('caught:' + (e instanceof Error ? e.message : e))
					yield <div>recovered</div>
				}
			}
		}

		render(<Boundary />, document.body)

		expect(document.body.innerHTML).toContain('faulty')

		// unmount triggers Faulty's finally → throws → this.throw(e) → Boundary catches
		render(null, document.body)

		expect(events).toContain('caught:cleanup boom')
	})

	it('should recover zombie nodes on re-render after unhandled cleanup error', () => {

		const Faulty: Stateful = function* () {
			try {
				while (true) yield <span>faulty</span>
			} finally {
				throw new Error('cleanup boom')
			}
		}

		render(<Faulty />, document.body)

		try { render(null, document.body) } catch { }

		// re-render recovers — reconciler cleans up zombie nodes
		render(<div>recovered</div>, document.body)

		expect(document.body.innerHTML).toBe('<div>recovered</div>')
	})

	it('should return() deep — reset all descendant generators', () => {

		const events: string[] = []

		const GrandChild: Stateful = function* () {
			events.push('grandchild:init')
			try {
				while (true) yield <span>gc</span>
			} finally {
				events.push('grandchild:finally')
			}
		}

		const Child: Stateful = function* () {
			events.push('child:init')
			try {
				while (true) yield <div><GrandChild /></div>
			} finally {
				events.push('child:finally')
			}
		}

		let app: ThisParameterType<typeof App> | null = null

		const App: Stateful = function* () {
			events.push('app:init')
			try {
				while (true) yield <Child />
			} finally {
				events.push('app:finally')
			}
		}

		render(<App ref={e => app = e} />, document.body)

		expect(events).toEqual(['app:init', 'child:init', 'grandchild:init'])

		events.length = 0

		app!.return()
		app!.next()

		expect(events).toEqual([
			'grandchild:finally',
			'child:finally',
			'app:finally',
			'app:init',
			'child:init',
			'grandchild:init',
		])
	})

	it('should return() deep — find generators through plain elements', () => {

		const events: string[] = []

		const Deep: Stateful = function* () {
			events.push('deep:init')
			try {
				while (true) yield <span>deep</span>
			} finally {
				events.push('deep:finally')
			}
		}

		let app: ThisParameterType<typeof App> | null = null

		const App: Stateful = function* () {
			events.push('app:init')
			while (true) yield (
				<div>
					<section>
						<Deep />
					</section>
				</div>
			)
		}

		render(<App ref={e => app = e} />, document.body)

		expect(events).toEqual(['app:init', 'deep:init'])

		events.length = 0

		app!.return()
		app!.next()

		expect(events).toEqual(['deep:finally', 'app:init', 'deep:init'])
	})

	it('should return(false) — shallow, only reset self not children', () => {

		const events: string[] = []

		const Child: Stateful = function* () {
			events.push('child:init')
			try {
				while (true) yield <span>child</span>
			} finally {
				events.push('child:finally')
			}
		}

		let app: ThisParameterType<typeof App> | null = null

		const App: Stateful = function* () {
			events.push('app:init')
			try {
				while (true) yield <Child />
			} finally {
				events.push('app:finally')
			}
		}

		render(<App ref={e => app = e} />, document.body)

		expect(events).toEqual(['app:init', 'child:init'])

		events.length = 0

		app!.return(false)
		app!.next()

		expect(events).toEqual(['app:finally', 'app:init'])
		expect(events).not.toContain('child:finally')
	})

	it('should abort all descendant signals on deep return', () => {

		const signals: AbortSignal[] = []

		const C: Stateful = function* () {
			signals.push(this.signal)
			while (true) yield <span>c</span>
		}

		const B: Stateful = function* () {
			signals.push(this.signal)
			while (true) yield <C />
		}

		let app: ThisParameterType<typeof A> | null = null

		const A: Stateful = function* () {
			signals.push(this.signal)
			while (true) yield <B />
		}

		render(<A ref={e => app = e} />, document.body)

		expect(signals).toHaveLength(3)
		expect(signals.every(s => !s.aborted)).toBe(true)

		app!.return()

		expect(signals.every(s => s.aborted)).toBe(true)

		app!.next()

		// three new fresh signals
		expect(signals).toHaveLength(6)
		expect(signals.slice(3).every(s => !s.aborted)).toBe(true)
	})

	it('should reset child state and UI after return() + next()', () => {

		const Counter: Stateful = function* () {

			let count = 0

			while (true) {
				yield <span>{count}</span>
				count++
			}
		}

		let app: ThisParameterType<typeof App> | null = null

		const App: Stateful = function* () {
			while (true) yield <Counter />
		}

		render(<App ref={e => app = e} />, document.body)

		expect(document.body.textContent).toBe('0')

		// advance Counter twice
		const counter = document.body.querySelector('div > div') as ThisParameterType<typeof Counter>

		counter.next()
		expect(document.body.textContent).toBe('1')

		counter.next()
		expect(document.body.textContent).toBe('2')

		// deep return + restart — Counter should reset to 0
		app!.return()
		app!.next()

		expect(document.body.textContent).toBe('0')
	})

	it('should reset multiple siblings after return() + next()', () => {

		const Counter: Stateful<{ label: string }> = function* () {

			let count = 0

			for (const { label } of this) {
				yield <span>{label}:{count}</span>
				count++
			}
		}

		let app: ThisParameterType<typeof App> | null = null

		const App: Stateful = function* () {
			while (true) yield (
				<>
					<Counter label="a" />
					<Counter label="b" />
				</>
			)
		}

		render(<App ref={e => app = e} />, document.body)

		expect(document.body.textContent).toBe('a:0b:0')

		// advance both counters
		const [a, b] = Array.from(document.body.querySelectorAll('div > div')) as ThisParameterType<typeof Counter>[]
		a.next()
		b.next()
		b.next()

		expect(document.body.textContent).toBe('a:1b:2')

		app!.return()
		app!.next()

		expect(document.body.textContent).toBe('a:0b:0')
	})

	it('should reset deeply nested tree with mixed static and stateful nodes', () => {

		const leafRefs: ThisParameterType<typeof Leaf>[] = []

		const Leaf: Stateful<{ id: string }> = function* () {

			let n = 0

			for (const { id } of this) {
				yield <em>{id}={n}</em>
				n++
			}
		}

		let app: ThisParameterType<typeof App> | null = null

		const App: Stateful = function* () {
			while (true) yield (
				<div>
					<header><Leaf ref={e => e && leafRefs.push(e)} id="h" /></header>
					<main>
						<section>
							<Leaf ref={e => e && leafRefs.push(e)} id="s" />
						</section>
					</main>
					<footer><Leaf ref={e => e && leafRefs.push(e)} id="f" /></footer>
				</div>
			)
		}

		render(<App ref={e => app = e} />, document.body)

		expect(document.body.textContent).toBe('h=0s=0f=0')

		// advance each leaf
		leafRefs.forEach(l => { l.next(); l.next() })

		expect(document.body.textContent).toBe('h=2s=2f=2')

		app!.return()
		app!.next()

		expect(document.body.textContent).toBe('h=0s=0f=0')
	})

	it('should preserve DOM structure after return() + next()', () => {

		const Child: Stateful = function* () {
			while (true) yield <p>child content</p>
		}

		let app: ThisParameterType<typeof App> | null = null

		const App: Stateful = function* () {
			while (true) yield (
				<>
					<h1>title</h1>
					<Child />
					<span>footer</span>
				</>
			)
		}

		render(<App ref={e => app = e} />, document.body)

		const htmlBefore = document.body.innerHTML

		app!.return()
		app!.next()

		expect(document.body.innerHTML).toBe(htmlBefore)
	})

	it('should reset context values after return() + next()', () => {

		const theme = context<string>('light')

		const Reader: Stateful = function* () {
			while (true) {
				yield <span>{theme()}</span>
			}
		}

		let app: ThisParameterType<typeof App> | null = null

		const App: Stateful = function* () {

			let current = 'dark'

			while (true) {

				theme(current)

				yield (
					<>
						<button set:onclick={() => this.next(() => current = 'blue')} />
						<Reader />
					</>
				)
			}
		}

		render(<App ref={e => app = e} />, document.body)

		expect(document.body.textContent).toBe('dark')

		// change theme
		document.querySelector('button')!.click()

		expect(document.body.textContent).toBe('blue')

		// return + next resets App's state, current goes back to 'dark'
		app!.return()
		app!.next()

		expect(document.body.textContent).toBe('dark')
	})
})
