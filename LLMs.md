# Ajo LLM Instructions

Ajo is a micro UI library using JSX and generators. **No React imports**: JSX compiles to Ajo via build config.

## Stateless Component

```tsx
import type { Stateless, WithChildren } from 'ajo'
import clsx from 'clsx' // optional, for conditional classes

type Args = WithChildren<{ title: string; active?: boolean }>

const Card: Stateless<Args> = ({ title, active, children }) => (
  <div class={clsx('card', { active })}>
    <h3>{title}</h3>
    {children}
  </div>
)

// Example usage - everything goes to args:
<Card title="Hello" active>
  <p>This is a card.</p>
</Card>
```

## Stateful Component

```tsx
import type { Stateful } from 'ajo'

type Args = { initial: number; step?: number }

const Counter: Stateful<Args, 'section'> = function* ({ initial }) {

  // before loop: init state & handlers (use parameter for initial args)

  let count = initial
  let inputRef: HTMLInputElement | null = null

  const inc = () => this.next(({ step = 1 }) => count += step)
  const dec = () => this.next(() => count--)

  const handleKeydown = (e: KeyboardEvent) => {
    if (e.key === 'ArrowUp') inc()
    else if (e.key === 'ArrowDown' && count > 0) dec()
  }

  this.addEventListener('keydown', handleKeydown, { signal: this.signal }) // auto-cleanup on lifecycle end

  for (const { step = 1 } of this) { // main render loop — `for...of this` yields fresh args each cycle

    try { // optional: error boundary

      // derived values
      const isEven = count % 2 === 0

      yield (
        <>
          <input
            ref={el => inputRef = el}
            set:value={count}
            set:oninput={e => this.next(() => count = +(e.target as HTMLInputElement).value)}
          />
          <button set:onclick={inc}>+{step}</button>
          <button set:onclick={dec} disabled={count <= 0}>-</button>
          <p memo={isEven}>Even: {isEven ? 'yes' : 'no'}</p>
          <footer memo>Static content - rendered once</footer>
          <div skip>{/* third-party managed DOM here */}</div>
        </>
      )
    } catch (err: unknown) {
      yield <p class="error">{err instanceof Error ? err.message : String(err)}</p>
    }
  }
}

Counter.is = 'section'                    // host element (default: div)
Counter.attrs = { class: 'counter-wrap' } // default host attributes
Counter.args = { step: 1 }                // default args

// Or use stateful() to avoid duplicating 'section':
// const Counter = stateful(function* ({ initial }: Args) { ... }, 'section')
// Counter.attrs = { class: 'counter-wrap' }
// Counter.args = { step: 1 }

// Example usage - special attrs apply to the host, rest goes to args:

let ref: ThisParameterType<typeof Counter> | null = null

<Counter
  initial={0} step={5}                    // → args
  attr:id="main" attr:class="my-counter"  // → host attributes (HTML attrs)
  set:onclick={fn}                        // → host properties (DOM properties)
  key={id}                                // → host key
  memo={[id]}                             // → host memo (array)
  memo={id}                               // → host memo (single value)
  memo                                    // → host memo (render once)
  ref={el => ref = el}                    // → host ref (el is <section> + .next()/.throw()/.return())
/>

ref?.next()  // trigger re-render from outside
```

## Rules

| Topic | Rule |
|-------|------|
| **Elements** | Everything becomes HTML attributes. `set:property` assigns DOM properties instead (`node[property] = value`) |
| **Stateless** | Everything goes to `args`. Special attrs like `memo` must be applied to elements inside |
| **Stateful** | `key`, `memo`, `skip`, `ref`, `set:*` apply to the host (the implicit wrapper DOM element every stateful component gets). `attr:*` sets host attributes. Rest goes to `args` |
| **Events** | `set:onclick`, `set:oninput`, etc. Never `onClick` |
| **Classes** | `class`, never `className`. Must be string, no object/array syntax. Use `clsx()` or template literals |
| **Styles** | `style` must be string (`style="color: red"`), not object. No special handling |
| **Args** | Destructure in parameter for init code. Render loops: `for (const { step } of this)` for fresh args each cycle (new bindings), or `for ({ step } of this)` without `const` to reassign variables from the outer scope. `while (true)` when you don't need fresh args |
| **Generators** | Stateful components are JS generators with a main render loop (`while`/`for...of`). Since they're generators, yields can also appear outside the loop — sequential phases, conditional blocks, etc. are all valid |
| **Root JSX** | Use `<>...</>` in stateful to avoid an extra element inside the host |
| **Re-render** | `this.next(fn?)` — returns `fn`'s result. Safe after unmount (no-op). Use `this.throw(e)` for explicit error routing |
| **Context** | `context<T>(fallback)` creates context. Stateless: read only. Stateful: read/write. Reads go inside loop (fresh each render). Constant writes can go before loop; dynamic writes go inside loop |
| **Lists** | Always provide unique `key` on elements |
| **SVG** | Set `xmlns="http://www.w3.org/2000/svg"` on the root `<svg>` element — children inherit the namespace |
| **Refs** | `ref={el => ...}` on elements. Receives `null` on unmount. Stateful ref type: `ThisParameterType<typeof Component>` |
| **Memo** | `memo={[deps]}` array, `memo={value}` single, or just `memo` (never re-render). Skips subtree if unchanged |
| **Skip** | `skip` excludes children from reconciliation; it does not sanitize `set:innerHTML` |
| **Custom host** | `stateful(fn, 'tagname')` sets `.is` and infers `this` type. Or manually: `Stateful<Args, 'tagname'>` + `.is = 'tagname'`. Default is `div` (no need to set) |
| **Default attrs** | `.attrs = { class: '...' }` on stateful component generator function |
| **Default args** | `.args = { step: 1 }` on stateful component generator function |
| **Cleanup** | `this.signal` aborts on lifecycle end (unmount, `this.return()`, generator done). Use for fetch, addEventListener, etc. `try/finally` for the rest |
| **Error recovery** | `try { ... } catch { yield error UI }` inside loop |
| **this** | The host element with `.signal`, `.next(fn?)` (returns `fn`'s result), `.throw()`, `.return(deep?)`. Iterable: `for...of this` yields args. Type: `ThisParameterType<typeof Component>` or `Host` |
| **Cloves** | Shared logic = plain function `(host: Host, options?) => live view`. Pass `this` as host. See Cloves section |

## Common Patterns

```tsx
import type { Stateful, Stateless, WithChildren } from 'ajo'
import { stateful } from 'ajo'
import { context } from 'ajo/context'

// Async data loading
type LoaderArgs = { url: string }

const DataLoader: Stateful<LoaderArgs> = function* ({ url }) {

  let data: unknown = null
  let error: Error | null = null

  fetch(url, { signal: this.signal })  // signal auto-aborts on lifecycle end
    .then(r => r.json())
    .then(d => this.next(() => data = d)) // no-op if unmounted
    .catch(e => e.name == 'AbortError' || this.next(() => error = e)) // skip AbortError: the signal already fired because the component ended

  while (true) yield (
    <>
      {error ? <p>Error: {error.message}</p>
       : data ? <div>{JSON.stringify(data)}</div>
       : <p>Loading...</p>}
    </>
  )
}

// List with keys
type Item = { id: string; text: string }

const List: Stateless<{ items: Item[] }> = ({ items }) => (
  <ul>
    {items.map(item => <li key={item.id}>{item.text}</li>)}
  </ul>
)

// Conditional rendering
type ShowArgs = WithChildren<{ when: boolean }>

const Show: Stateless<ShowArgs> = ({ when, children }) => when ? children : null

// Context - create with fallback value
const ThemeContext = context<'light' | 'dark'>('light')
const UserContext = context<{ name: string } | null>(null)

// Stateless - read only (call without args)
const ThemedCard: Stateless<{ title: string }> = ({ title }) => {
  const theme = ThemeContext()  // reads current value
  return <div class={`card theme-${theme}`}>{title}</div>
}

// Stateful - read/write inside render loop
const ThemeProvider: Stateful<WithChildren> = function* () {

  let theme: 'light' | 'dark' = 'light'

  const toggle = () => this.next(() => theme = theme === 'light' ? 'dark' : 'light')

  for (const { children } of this) {

    ThemeContext(theme)  // write: sets value for descendants
    const user = UserContext()  // read: gets value from ancestor

    yield (
      <>
        <button set:onclick={toggle}>Theme: {theme}</button>
        {user && <span>User: {user.name}</span>}
        {children}
      </>
    )
  }
}

// Ref typing for stateful components
let counterRef: ThisParameterType<typeof Counter> | null = null
<Counter ref={el => counterRef = el} initial={0} />
// counterRef is <section> element + .next(), .throw(), .return() methods
counterRef?.next()  // trigger re-render from outside

// memo variations
<div memo={[a, b]}>{/* re-render when a or b changes */}</div>
<div memo={count}>{/* re-render when count changes (single value) */}</div>
<div memo>{/* render once, never update - good for static content */}</div>

// Boolean attributes
<input type="checkbox" checked disabled />  // checked="" disabled=""
<button disabled={false} />                 // removes disabled attr

// Attributes vs Properties (HTML-first)
<input value="text" />                       // HTML attribute: initial value only
<input set:value={text} />                   // DOM property: syncs with state
<input type="checkbox" checked />            // HTML attribute: initial state
<input type="checkbox" set:checked={bool} /> // DOM property: syncs with state
<video set:currentTime={0} set:muted />      // DOM properties
<div set:textContent={str} skip />           // DOM property + skip (required!)
<div set:innerHTML={trustedHtml} skip />     // trusted/sanitized HTML + skip

// Post-render work (DOM is updated by the time the microtask runs)
const ScrollList: Stateful<{ items: Item[] }> = function* () {
  let container: HTMLUListElement | null = null
  for (const { items } of this) {
    queueMicrotask(() => container!.scrollTop = container!.scrollHeight)
    yield (
      <ul ref={el => container = el}>
        {items.map(item => <li key={item.id}>{item.text}</li>)}
      </ul>
    )
  }
}

// Reassign parameter vars in render loop (no const/let — updates outer scope)
const Greeter: Stateful<{ name: string }> = function* ({ name }) {
  // name is available for init code here
  for ({ name } of this) {  // reassigns `name` from parameter each cycle
    yield <p>Hello, {name}!</p>
  }
}

// Third-party managed DOM
let map: MapLibrary | null = null
<div skip ref={el => el ? (map ??= new MapLibrary(el)) : map?.destroy()} />  // skip lets library control children
```

## Cloves — Reusable Logic

A clove is Ajo's unit of shared component logic (what hooks/composables are in other frameworks): a plain function that takes the component host (`this`) and returns a live view of one stateful concern. No runtime, no registry, no ordering rules — generators already provide persistent closures, so the instance protocol (`signal` + `next`) is the whole mechanism.

```tsx
import type { Host } from 'ajo'

/** Tracks the pointer position. */
const pointer = (host: Host) => {

  const pos = { x: 0, y: 0 }

  if (typeof document != 'undefined' && host.nodeType == 1) // SSR guard: inert view on the server
    document.addEventListener('pointermove',
      e => host.next(() => { pos.x = e.clientX; pos.y = e.clientY }),
      { signal: host.signal }) // teardown on unmount AND on reset, automatically

  return pos
}

function* Cursor() {
  const pos = pointer(this) // setup phase: call before the render loop
  while (true) yield <p>{pos.x}, {pos.y}</p>
}
```

**The contract — all six rules are mandatory when writing a clove:**

1. **Signature**: `(host, options?) => view`. Host first. Options in a single object with defaults, never positional flags.
2. **Cleanup goes through `host.signal`, exclusively.** Pass `{ signal: host.signal }` to `addEventListener`; use `host.signal.addEventListener('abort', () => ...)` for timers, observers, sockets. Never return a dispose function. This makes teardown compose with unmount and with explicit reset (`el.return()` + `el.next()` restarts the generator with a fresh signal, so setup re-runs and the clove re-subscribes with zero extra code).
3. **Invalidation goes through `host.next(fn)`**, mutating state inside `fn`. Already safe: no-op after unmount, no reentrant render while rendering.
4. **The view is a stable reference.** Mutate its fields; never reassign or spread it (that breaks liveness — same contract as Ajo's own live `args`). Use getters for derived values. Name state as nouns (`x`, `open`, `data`), methods as verbs (`load`, `start`).
5. **Per-render input is an explicit method call inside the render loop**, internally a no-op when input is unchanged. No hidden dependency tracking.
6. **SSR-inert by shape.** During `ajo/html` SSR the host is protocol-only (`next` is a noop, no DOM). Guard DOM access (`typeof document != 'undefined' && host.nodeType == 1`) and always return the correctly shaped view so universal components can call cloves unconditionally.

Per-render input + async, the canonical shape:

```tsx
/** Keyed async loader: chains host.signal, re-loads only when the key changes. */
const loader = <T,>(host: Host) => {

  let key: string | undefined

  const q = {
    data: null as T | null, error: null as Error | null, loading: false,
    load(url: string) {
      if (url == key) return // per-render no-op: rule 5
      key = url
      q.loading = true
      q.data = q.error = null
      fetch(url, { signal: host.signal })
        .then(r => r.json())
        .then(d => host.next(() => { q.data = d; q.loading = false }))
        .catch(e => e.name == 'AbortError' || host.next(() => { q.error = e; q.loading = false }))
    },
  }

  return q
}

function* User() {
  const q = loader<{ name: string }>(this)
  for (const { id } of this) {
    q.load(`/api/users/${id}`) // reacts to args because it runs every render
    yield q.loading ? <p>Loading...</p> : q.error ? <p>{q.error.message}</p> : <h1>{q.data!.name}</h1>
  }
}
```

Composition is function calls sharing the host — a clove may call other cloves, and conditional calls are legal (there are no hook rules):

```tsx
const idle = (host: Host, ms = 60000) => { /* uses timer(host) + pointer(host) internally */ }

function* App(args: { track?: boolean }) {
  const t = args.track ? idle(this) : { idle: false } // conditional: fine
  while (true) yield <p>{t.idle ? 'away' : 'here'}</p>
}
```

Shared state across components is a clove factory: module-level state + a `Set` of hosts, `next()` on all hosts when mutating, each host auto-unsubscribed via its signal.

```tsx
// ❌ Clove anti-patterns
const bad1 = (host: Host) => { /* ... */ return () => cleanup() }   // dispose fn: use host.signal
const bad2 = (host: Host) => ({ ...state })                         // copy: breaks liveness, return the live object
const useBad3 = (host: Host) => { }                                 // use* prefix: signals React rules that don't exist
setInterval(() => host.next(), 1000)                                // leak: no abort wiring
fetch(url).catch(e => host.next(() => error = e))                   // missing host.signal + AbortError filter
```

## Anti-patterns

```tsx
// ❌ React patterns: NEVER use
import React from 'react'
className="..."
onClick={...}
useState, useEffect, useCallback

// ❌ class/style as object or array: no special handling in Ajo (compile error)
<div class={{ active: isActive }} />        // won't work
<div class={['btn', 'primary']} />          // won't work
<div style={{ color: 'red' }} />            // won't work

// ✅ class/style must be strings
<div class={`btn ${isActive ? 'active' : ''}`} />
<div class={clsx('btn', { active: isActive })} />  // use clsx library
<div style="color: red; font-size: 14px" />
<div style={`color: ${color}`} />

// ❌ memo in args but not applied to element - does nothing
const Bad: Stateless<{ memo: unknown }> = ({ memo }) => (
  <div>content</div>  // memo arg ignored, no memoization
)

// ✅ Pass deps in args, apply to root element  
const Good: Stateless<{ deps?: unknown }> = ({ deps }) => (
  <div memo={deps}>content</div>  // memoized when deps provided
)
// <Good deps={[id]} /> or <Good deps={data} />

// ❌ Context read outside loop - stale values
function* Bad() {
  const theme = ThemeContext()  // frozen at mount, never updated
  while (true) yield ...
}

// ✅ Context read inside loop - fresh each render
function* Good() {
  while (true) {
    const user = UserContext()    // read: fresh value each render
    yield ...
  }
}

// ✅ Constant context write outside loop - value never changes, OK
function* Good() {
  ThemeContext('dark')            // write once: constant value
  while (true) yield ...
}

// ✅ Dynamic context write inside loop - value depends on state
function* Good() {
  let theme = 'light'
  while (true) {
    ThemeContext(theme)           // write: updated each render
    yield ...
  }
}

// ❌ Missing key in lists
{items.map(item => <li>{item}</li>)}

// ❌ Direct state mutation without next()
const inc = () => count++  // won't re-render

// ❌ set:textContent/innerHTML without skip: content gets cleared
<div set:innerHTML={html} />

// ❌ skip is not sanitization
<div set:innerHTML={userHtml} skip />

// ✅ Correct
const inc = () => this.next(() => count++)
<div set:innerHTML={trustedHtml} skip />
```

## Setup

```bash
npm install ajo
pnpm add ajo
yarn add ajo
```

Configure the JSX automatic runtime in the build tool:

```ts
// vite.config.ts (Vite 8+, rolldown/oxc)
export default defineConfig({
  oxc: {
    jsx: { importSource: 'ajo' },
  },
})

// vite.config.ts (Vite 7 and below, esbuild)
export default defineConfig({
  esbuild: {
    jsx: 'automatic',
    jsxImportSource: 'ajo',
  },
})
```

And in tsconfig, so JSX types resolve in the editor:

```jsonc
// tsconfig.json
{
  "compilerOptions": {
    "jsx": "react-jsx",
    "jsxImportSource": "ajo"
  }
}
```

For other build systems: `jsx: 'react-jsx'` (or `'automatic'`), `jsxImportSource: 'ajo'`. No manual imports needed — the build tool auto-imports from `ajo/jsx-runtime`.

Mount and server-render:

```tsx
import { render } from 'ajo'

render(<App />, document.getElementById('root')!)
// render(h, el, child?, ref?) — optional child/ref bound the reconciled
// range to [child, ref) for hydration or partial updates inside el

import { render as toString } from 'ajo/html'

const html = toString(<App />)  // SSR: stateful components run one iteration, then finalize
```
