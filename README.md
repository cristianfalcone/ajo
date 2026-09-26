# Ajo

<div align="center">
  <img src="https://github.com/cristianfalcone/ajo/raw/main/ajo.png" alt="ajo" width="372" />
</div>

<div align="center">
  <a href="https://npmjs.org/package/ajo">
    <img src="https://badgen.now.sh/npm/v/ajo" alt="version" />
  </a>
  <a href="https://npmjs.org/package/ajo">
    <img src="https://badgen.now.sh/npm/dm/ajo" alt="downloads" />
  </a>
</div>

A modern JavaScript library for building user interfaces with generator-based state management and efficient DOM updates.

- **Generator-Based Components**: Use `function*` for stateful components with built-in lifecycle
- **Efficient DOM Updates**: In-place reconciliation minimizes DOM manipulation

## Quick Start

```bash
npm install ajo
```

```javascript
import { render } from 'ajo'

function* Counter() {

  let count = 0

  while (true) yield (
    <button set:onclick={() => this.next(() => count++)}>
      Count: {count}
    </button>
  )
}

render(<Counter />, document.body)
```

### JSX Setup

JSX compiles through Ajo's automatic runtime, `ajo/jsx-runtime`, so components never import it. Configure it in `tsconfig.json`; the editor reads it, and Vite reads it for `.ts` and `.tsx` files:

```json
{
  "compilerOptions": {
    "jsx": "react-jsx",
    "jsxImportSource": "ajo"
  }
}
```

For `.jsx` files, or Vite projects without a tsconfig, set `oxc: { jsx: { importSource: 'ajo' } }` in `vite.config.ts`. Other build tools need their automatic JSX runtime with the import source `ajo`.

## Core Concepts

### Stateless Components

Pure functions that receive args and return JSX:

```javascript
const Greeting = ({ name }) => <p>Hello, {name}!</p>
```

### Stateful Components

Generator functions with an automatic **host** — a wrapper DOM element Ajo creates for each stateful component and uses to store its state and lifecycle. The structure provides a natural mental model:

- **Before the loop**: Persistent state and handlers (survives re-renders)
- **Inside the loop**: Derived values (computed fresh each render)

```javascript
function* TodoList() {

  let todos = []
  let text = ''

  const add = () => this.next(() => {
    if (text.trim()) {
      todos.push({ id: Date.now(), text })
      text = ''
    }
  })

  while (true) {

    const count = todos.length

    yield (
      <>
        <input
          set:value={text}
          set:oninput={e => text = e.target.value}
          set:onkeydown={e => e.key === 'Enter' && add()}
        />
        <button set:onclick={add}>Add ({count})</button>
        <ul>
          {todos.map(t => <li key={t.id}>{t.text}</li>)}
        </ul>
      </>
    )
  }
}
```

### Re-rendering with `this.next()`

Call `this.next()` to trigger a re-render. The optional callback receives current args and its return value is passed through:

```javascript
function* Stepper() {

  let count = 0

  // Access current args in callback
  const inc = () => this.next(({ step = 1 }) => count += step)

  for (const { step = 1 } of this) yield (
    <button set:onclick={inc}>Count: {count} (+{step})</button>
  )
}
```

### Args in the Render Loop

Use `for...of this` to receive fresh args each render cycle. Destructure in the parameter for values needed in init code:

```javascript
function* Counter({ initial }) {

  let count = initial  // parameter destructuring for init code

  for (const { step = 1 } of this) {  // fresh args each cycle
    yield <button set:onclick={() => this.next(() => count += step)}>+{step}</button>
  }
}
```

Use `while (true)` when you don't need args in the loop:

```javascript
function* Timer() {
  let seconds = 0
  setInterval(() => this.next(() => seconds++), 1000)
  while (true) yield <p>{seconds}s</p>
}
```

### Lifecycle and Cleanup

Every stateful component has a `this.signal` (AbortSignal) that aborts when the component unmounts. Use it with any API that accepts a signal:

```javascript
function* MouseTracker() {

  let pos = { x: 0, y: 0 }

  document.addEventListener('mousemove', e => this.next(() => {
    pos = { x: e.clientX, y: e.clientY }
  }), { signal: this.signal }) // auto-removed on unmount

  while (true) yield <p>{pos.x}, {pos.y}</p>
}
```

For APIs that don't accept a signal, use `try...finally`:

```javascript
function* Clock() {

  let time = new Date()

  const interval = setInterval(() => this.next(() => time = new Date()), 1000)

  try {
    while (true) yield <p>{time.toLocaleTimeString()}</p>
  } finally {
    clearInterval(interval)
  }
}
```

Rendering is synchronous, so work queued as a microtask during a render runs once the DOM is updated:

```javascript
function* ChatLog() {

  let list = null

  for (const { messages } of this) {
    queueMicrotask(() => list.scrollTop = list.scrollHeight)
    yield <ul ref={el => list = el}>{messages.map(m => <li key={m.id}>{m.text}</li>)}</ul>
  }
}
```

### Error Boundaries

Use `try...catch` **inside** the loop to catch errors and recover:

```javascript
function* ErrorBoundary() {
  for (const { children } of this) {
    try {
      yield children
    } catch (error) {
      yield (
        <>
          <p>Error: {error.message}</p>
          <button set:onclick={() => this.next()}>Retry</button>
        </>
      )
    }
  }
}
```

## Special Attributes

| Attribute | Description |
|-----------|-------------|
| `key` | Unique identifier for list reconciliation |
| `ref` | Callback receiving DOM element (or `null` on unmount) |
| `memo` | Skip reconciliation: `memo={[deps]}`, `memo={value}`, or `memo` (render once) |
| `skip` | Exclude children from reconciliation; not a sanitizer |
| `set:*` | Set DOM properties instead of HTML attributes |
| `attr:*` | Force HTML attributes on stateful component hosts |

### `set:` - DOM Properties vs HTML Attributes

```javascript
// Events (always use set:)
<button set:onclick={handleClick}>Click</button>

// Dynamic values that need to sync with state
<input set:value={text} />              // DOM property (syncs)
<input value="initial" />                // HTML attribute (initial only)

<input type="checkbox" set:checked={bool} />
<video set:currentTime={0} set:muted />

// Boolean attributes: true renders an empty attribute, false, null or undefined removes it
<input type="checkbox" checked disabled />   // checked="" disabled=""
<button disabled={false} />                  // no disabled attribute

// innerHTML is only for trusted/sanitized HTML; skip preserves assigned children
<div set:innerHTML={trustedHtml} skip />
```

### `ref` - DOM Access

```javascript
function* AutoFocus() {

  let input = null

  while (true) yield (
    <>
      <input ref={el => { input = el; el?.focus() }} />
      <button set:onclick={() => input?.select()}>Select</button>
    </>
  )
}

// Ref to stateful component includes control methods
let timer = null
<Clock ref={el => timer = el} />
timer?.next()  // trigger re-render from outside
```

### `memo` - Performance Optimization

```javascript
<div memo={[user.id]}>...</div>   // re-render when user.id changes
<div memo={count}>...</div>        // re-render when count changes
<footer memo>Static content</footer>  // render once, never update
```

### `skip` - Third-Party DOM

```javascript
function* Chart() {

  let chart = null

  for (const { data } of this) yield (
    <div skip ref={el => el ? (chart ??= new ChartLib(el, data)) : chart?.destroy()} />
  )
}
```

### `attr:` - Host Attributes

```javascript
<Counter
  initial={0}                    // → args
  attr:id="main"                 // → host HTML attribute
  attr:class="widget"            // → host HTML attribute
  set:onclick={fn}               // → host DOM property
/>
```

## Context API

Share data across component trees without passing args down every level:

```javascript
import { context } from 'ajo/context'

const ThemeContext = context('light')
```

**Stateless**: read only.
**Stateful**: read/write. Write inside the loop when the value depends on state, or outside for a constant value.

```javascript
// Stateless - read only
const Card = ({ title }) => {
  const theme = ThemeContext()
  return <div class={`card theme-${theme}`}>{title}</div>
}

// Stateful - write inside loop (value depends on state)
function* ThemeProvider() {

  let theme = 'light'

  for (const { children } of this) {
    ThemeContext(theme)
    yield (
      <>
        <button set:onclick={() => this.next(() => theme = theme === 'light' ? 'dark' : 'light')}>
          {theme}
        </button>
        {children}
      </>
    )
  }
}

// Stateful - write outside loop (constant value)
function* FixedTheme() {
  ThemeContext('dark')  // set once at mount
  for (const { children } of this) yield children
}
```

## Cloves: Sharing Logic

Other frameworks need a dedicated mechanism to share component logic — React has hooks (with ordering rules, because state lives in positional slots), Vue has composables (wired into a reactivity graph). Ajo needs neither: a generator body runs once, so closures are real, and the component instance already exposes everything shared logic needs — `this.signal` for cleanup and `this.next()` for invalidation.

A **clove** (ajo is garlic; a bulb is made of cloves) is that idea as a convention: a plain function that takes the host and returns a live view of one concern.

```javascript
const pointer = host => {

  const pos = { x: 0, y: 0 }

  if (typeof document != 'undefined' && host.nodeType == 1)
    document.addEventListener('pointermove',
      e => host.next(() => { pos.x = e.clientX; pos.y = e.clientY }),
      { signal: host.signal })

  return pos
}

function* Cursor() {
  const pos = pointer(this)
  while (true) yield <p>{pos.x}, {pos.y}</p>
}
```

A clove takes the host first, cleans up only through `host.signal`, invalidates only through `host.next(fn)`, returns a stable view whose fields mutate and guards DOM access so it stays inert during SSR. Input that changes per render is an explicit call inside the render loop. Conditional calls are legal, because cloves are ordinary function calls; don't name them `useX`, a prefix that signals React rules Ajo does not have. [LLMs.md](./LLMs.md#cloves) holds the full contract.

TypeScript ships a `Host` type for authoring cloves: the host's protocol plus its DOM surface, satisfied by any stateful component's `this`.

```typescript
import type { Host } from 'ajo'

const focus = (host: Host) => { /* host.signal, host.next(), host.addEventListener()... */ }
const input = (host: Host<HTMLInputElement>) => host.value // narrow the element when needed
```

### Async Data

Load data with the keyed `loader` clove from [LLMs.md](./LLMs.md#cloves). It loads again only when the URL changes, ignores a response that arrives after a newer request and starts no fetch during SSR:

```javascript
function* User() {
  const q = loader(this)
  for (const { id } of this) {
    q.load(`/api/users/${id}`)
    yield q.loading ? <p>Loading...</p> : q.error ? <p>{q.error.message}</p> : <h1>{q.data.name}</h1>
  }
}
```

## Server-Side Rendering

```javascript
import { render } from 'ajo/html'
const html = render(<App />)
```

Each stateful component runs one iteration of its generator, then finishes: `this.signal` aborts and `this.next()` does nothing. On the client, `render(<App />, el)` from `ajo` reuses the matching server markup inside `el`.

## TypeScript

```typescript
import type { Stateless, Stateful, WithChildren } from 'ajo'

// Stateless
type CardArgs = WithChildren<{ title: string }>
const Card: Stateless<CardArgs> = ({ title, children }) => (
  <div class="card"><h3>{title}</h3>{children}</div>
)

// Stateful with custom host element
type CounterArgs = { initial: number; step?: number }

const Counter: Stateful<CounterArgs, 'section'> = function* ({ initial }) {

  let count = initial

  for (const { step = 1 } of this) {
    yield <button set:onclick={() => this.next(() => count += step)}>+{step}</button>
  }
}

Counter.is = 'section'               // host element (default: 'div')
Counter.attrs = { class: 'counter' } // default host attributes

// Ref typing
let ref: ThisParameterType<typeof Counter> | null = null
<Counter ref={el => ref = el} initial={0} />

// Clove typing: Host is satisfied by any stateful component's `this`
import type { Host } from 'ajo'
const pointer = (host: Host) => { /* ... */ }
```

## API Reference

### `ajo`
| Export | Description |
|--------|-------------|
| `render(h, el, child?, ref?)` | Render `h` into `el`, reconciling the existing children. Optional `child` and `ref` bound the reconciled range to `[child, ref)`. |
| `defaults` | Default host tag (`defaults.tag`) for both DOM and SSR rendering. |

### `ajo/context`
| Export | Description |
|--------|-------------|
| `context<T>(fallback?)` | Create context. Call with value to write, without to read. |
| `current()` | The host of the innermost stateful component rendering now, or `null` outside a render. |

### `ajo/html`
| Export | Description |
|--------|-------------|
| `render(children)` | Render to HTML string. |

### Stateful `this`
| Property | Description |
|----------|-------------|
| `for...of this` | Iterable: yields fresh args each render cycle. |
| `this.signal` | AbortSignal that aborts on unmount. Pass to `fetch()`, `addEventListener()`, etc. |
| `this.next(fn?)` | Re-render. Callback receives current args. Returns callback's result. |
| `this.throw(error)` | Throw into this generator; if it does not catch, the same value reaches the nearest parent boundary. |
| `this.return(deep?)` | Terminate generator. Deep cleanup is the default; pass `false` to skip child generators. |

`this` is also the host element itself (`this.addEventListener()`, etc).

## For AI Assistants

[LLMs.md](./LLMs.md) holds the rules for writing Ajo code, the clove contract and the anti-patterns. It ships with the package.

## License

ISC © [Cristian Falcone](https://cristianfalcone.com)
