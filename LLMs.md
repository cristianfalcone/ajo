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

Counter.is = 'section'                    // wrapper element (default: div)
Counter.attrs = { class: 'counter-wrap' } // default wrapper attributes
Counter.args = { step: 1 }                // default args

// Or use stateful() to avoid duplicating 'section':
// const Counter = stateful(function* ({ initial }: Args) { ... }, 'section')
// Counter.attrs = { class: 'counter-wrap' }
// Counter.args = { step: 1 }

// Example usage - special attrs apply to wrapper, rest goes to args:

let ref: ThisParameterType<typeof Counter> | null = null

<Counter
  initial={0} step={5}                    // → args
  attr:id="main" attr:class="my-counter"  // → wrapper attributes (HTML attrs)
  set:onclick={fn}                        // → wrapper properties (DOM props)
  key={id}                                // → wrapper key
  memo={[id]}                             // → wrapper memo (array)
  memo={id}                               // → wrapper memo (single value)
  memo                                    // → wrapper memo (render once)
  ref={el => ref = el}                    // → wrapper ref (el is <section> + .next()/.throw()/.return())
/>

ref?.next()  // trigger re-render from outside
```

## Rules

| Topic | Rule |
|-------|------|
| **Elements** | Everything becomes HTML attributes. `set:prop` assigns DOM properties instead (`node[prop] = value`) |
| **Stateless** | Everything goes to `args`. Special attrs like `memo` must be applied to elements inside |
| **Stateful** | `key`, `memo`, `skip`, `ref`, `set:*` apply to implicit wrapper element. `attr:*` sets wrapper attributes. Rest goes to `args` |
| **Events** | `set:onclick`, `set:oninput`, etc. Never `onClick` |
| **Classes** | `class`, never `className`. Must be string, no object/array syntax. Use `clsx()` or template literals |
| **Styles** | `style` must be string (`style="color: red"`), not object. No special handling |
| **Args** | Destructure in parameter for init code. Render loops: `for (const { prop } of this)` for fresh args each cycle (new bindings), or `for ({ prop } of this)` without `const` to reassign variables from the outer scope. `while (true)` when you don't need fresh args |
| **Generators** | Stateful components are JS generators with a main render loop (`while`/`for...of`). Since they're generators, yields can also appear outside the loop — sequential phases, conditional blocks, etc. are all valid |
| **Root JSX** | Use `<>...</>` in stateful to avoid double wrapper |
| **Re-render** | `this.next(fn?)` — returns `fn`'s result. Safe after unmount (no-op). Use `this.throw(e)` for explicit error routing |
| **Context** | `context<T>(fallback)` creates context. Stateless: read only. Stateful: read/write. Reads go inside loop (fresh each render). Constant writes can go before loop; dynamic writes go inside loop |
| **Lists** | Always provide unique `key` on elements |
| **SVG** | Set `xmlns="http://www.w3.org/2000/svg"` on the root `<svg>` element — children inherit the namespace |
| **Refs** | `ref={el => ...}` on elements. Receives `null` on unmount. Stateful ref type: `ThisParameterType<typeof Component>` |
| **Memo** | `memo={[deps]}` array, `memo={value}` single, or just `memo` (never re-render). Skips subtree if unchanged |
| **Skip** | `skip` excludes children from reconciliation; it does not sanitize `set:innerHTML` |
| **Custom wrapper** | `stateful(fn, 'tagname')` sets `.is` and infers `this` type. Or manually: `Stateful<Args, 'tagname'>` + `.is = 'tagname'`. Default is `div` (no need to set) |
| **Default attrs** | `.attrs = { class: '...' }` on stateful component generator function |
| **Default args** | `.args = { prop: value }` on stateful component generator function |
| **Cleanup** | `this.signal` aborts on lifecycle end (unmount, `this.return()`, generator done). Use for fetch, addEventListener, etc. `try/finally` for the rest |
| **Error recovery** | `try { ... } catch { yield error UI }` inside loop |
| **this** | Stateful wrapper element with `.signal`, `.next(fn?)` (returns `fn`'s result), `.throw()`, `.return(deep?)`. Iterable: `for...of this` yields args. Type: `ThisParameterType<typeof Component>` |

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
    .then(d => this.next(() => data = d))   // no-op if unmounted
    .catch(e => this.next(() => error = e)) // no-op if unmounted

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
