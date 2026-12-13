import type { Stateful } from 'ajo'

// Only the four files in this example participate. No navigation or request is made.
const routes = [
  { file: 'notes/new', path: /^\/notes\/new\/?$/i, reason: 'The literal folder new wins over both variable paths.' },
  { file: 'notes/[id]', path: /^\/notes\/([^/]+)\/?$/i, reason: 'One segment fits [id], which takes priority over the catch-all.' },
  { file: 'notes/[...]', path: /^\/notes\/(.*)$/i, reason: 'The catch-all takes the rest of the path, including slashes.' },
  { file: '(account)/login', path: /^\/login\/?$/i, reason: 'The (account) group organizes files without adding a segment.' },
]

const decode = (value: string) => {
  try { return decodeURIComponent(value) }
  catch { return value }
}

const Routes: Stateful = function* () {
  let address = '/notes/42'
  const change = (path: string) => this.next(() => address = path)

  while (true) {
    const path = address.trim().split(/[?#]/, 1)[0]
    const winner = routes.find(route => route.path.test(path))
    const value = winner?.path.exec(path)?.[1]
    yield (
      <figure class="experiment" aria-labelledby="match">
        <label class="sample-label" for="route-input">Path in this example app</label>
        <input id="route-input" class="route-input" type="text" autocomplete="off" spellcheck="false"
          maxlength="180" set:value={address} set:oninput={event => change((event.currentTarget as HTMLInputElement).value)} />
        <div class="experiment-bar">
          {['/notes/new', '/notes/42', '/notes/42/edit', '/login'].map(example => (
            <button type="button" key={example} aria-pressed={example === address ? 'true' : 'false'}
              set:onclick={() => change(example)}>{example}</button>
          ))}
        </div>
        <div class="route-files">
          {routes.map(route => (
            <code key={route.file} data-selected={route === winner}>src/{route.file}/page.tsx</code>
          ))}
        </div>
        <output class="sample-result" aria-live="polite" aria-atomic="true">
          {winner
            ? <>
                <span class="visually-hidden">Selected src/{winner.file}/page.tsx. </span>
                {value !== undefined && <code>req.params{winner.file === 'notes/[id]' ? '.id' : "['*']"} = {JSON.stringify(decode(value))}</code>}
                <span>{winner.reason}</span>
              </>
            : '404. None of these files match. Try /notes/42 or /login.'}
        </output>
      </figure>
    )
  }
}

export default Routes
