import { Cards, Code, H2, H3, Source, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      In Ajo Kit, there is no router config file to maintain. Every folder under <code>src/</code> is a URL: drop a{' '}
      <code>page.tsx</code> inside to serve a page, add a <code>layout.tsx</code> to wrap everything beneath it, and
      Kit serves the exact same route tree on the first server load and every click after.
    </p>

    <H2 id="files">Folders become URLs</H2>
    <p>
      Kit scans <code>{'src/**/{layout,page}.{js,ts,jsx,tsx}'}</code> and turns each folder path into a route:
    </p>
    <Table
      head={['File', 'URL', 'Param on server']}
      rows={[
        [<code>src/page.tsx</code>, <code>/</code>, ''],
        [<code>src/notes/page.tsx</code>, <code>/notes</code>, ''],
        [<code>src/notes/[id]/page.tsx</code>, <code>/notes/:id</code>, <code>req.params.id</code>],
        [<code>src/help/[...]/page.tsx</code>, <code>/help/*</code>, <code>req.params['*']</code>],
        [<code>src/(account)/login/page.tsx</code>, <code>/login</code>, ''],
      ]}
    />
    <p>
      Any file literally named <code>page</code> or <code>layout</code> registers as a route, so name helper components
      something else (like <code>header.tsx</code> or <code>card.tsx</code>) and place them wherever you want under{' '}
      <code>src/</code>.
    </p>

    <H2 id="segments">Dynamic params, catch-alls, and route groups</H2>
    <ul>
      <li>
        <strong>Dynamic segments (<code>[id]</code>):</strong> match one URL segment and arrive already URL-decoded in{' '}
        <code>req.params</code> (server) and <code>params</code> (page/layout).
      </li>
      <li>
        <strong>Catch-alls (<code>[...]</code>):</strong> match any remaining path segments under{' '}
        <code>req.params['*']</code> (for example, <code>/help/kit/cli</code>). They do not match the parent path{' '}
        <code>/help</code> itself, so give that its own <code>page.tsx</code> if needed.
      </li>
      <li>
        <strong>Route groups (<code>(account)</code>):</strong> folders wrapped in parentheses stay out of the URL, but
        still share a <code>layout.tsx</code>, <code>handler.ts</code>, or <code>wares.ts</code>. Great for giving
        login and signup pages a shared shell or guest guard without adding <code>/account</code> to their URLs.
      </li>
      <li>
        <strong>Priority:</strong> the most specific route always wins segment by segment: static folder, then{' '}
        <code>[param]</code>, then <code>[...]</code>. So <code>notes/new</code> and <code>notes/[id]</code> live side
        by side cleanly.
      </li>
    </ul>

    <H2 id="layouts">Nested layouts</H2>
    <p>
      Every folder from <code>src/</code> down to a page can include a <code>layout.tsx</code>. For{' '}
      <code>/notes/42</code>, Kit nests <code>src/layout.tsx</code> around <code>src/notes/layout.tsx</code> around{' '}
      <code>src/notes/[id]/page.tsx</code>, passing each inner layer as <code>children</code>.
    </p>
    <Code lang="tsx" title="src/notes/layout.tsx" code={`import type { LayoutArgs } from 'ajo-kit'

type Data = { notes: { id: number; title: string }[] }

export default ({ data, children }: LayoutArgs<Data>) => (
  <div class="notebook">
    <nav aria-label="Notes">
      <ul>
        {data?.notes.map(note => (
          <li key={note.id}><a href={'/notes/' + note.id}>{note.title}</a></li>
        ))}
      </ul>
    </nav>
    <section>{children}</section>
  </div>
)`} />
    <p>
      Each layout gets its own server data from <code>layout()</code> in its folder’s <code>handler.ts</code>, while
      the page gets what <code>page()</code> returned. See <a href="/technology/kit/loaders">Loaders</a> for details.
    </p>

    <H2 id="args">What every page and layout receives</H2>
    <p>
      Type pages with <code>PageArgs&lt;T&gt;</code> and layouts with <code>LayoutArgs&lt;T&gt;</code> from{' '}
      <code>ajo-kit</code>:
    </p>
    <Table
      head={['Arg', 'Type', 'What it holds']}
      rows={[
        [<code>params</code>, <code>Record&lt;string, string&gt;</code>, <>Decoded route parameters (catch-all as <code>*</code>) on both server and client.</>],
        [<code>data</code>, <code>T | undefined</code>, <>This level’s loader output (<code>{'{}'}</code> if no loader, <code>undefined</code> while pending or on error).</>],
        [<code>loading</code>, <code>boolean</code>, <>True only on the active <a href="#pending">pending boundary</a> while navigation fetches data.</>],
        [<code>error</code>, <code>Issue | undefined</code>, <>Set when the route failed. See <a href="#errors">Errors</a>.</>],
        [<code>children</code>, <code>Children</code>, 'Layouts only: the nested layout or page component.'],
      ]}
    />

    <H2 id="navigation">Fast client navigation</H2>
    <p>
      Once the first page loads, clicking any normal same-origin link stays inside the app: Kit fetches only the new
      route’s JSON data and updates the DOM in place instead of reloading the browser.
    </p>
    <p>
      Kit automatically lets the browser handle clicks on links with a <code>target</code> attribute, external hosts,{' '}
      <code>#fragment</code> links, modified/middle clicks, links whose listener called <code>preventDefault()</code>,
      or paths that match no page (like static files or <code>/api</code> routes).
    </p>
    <p>To navigate from code, call <code>navigate()</code>:</p>
    <Code lang="ts" code={`import { navigate } from 'ajo-kit'

navigate('/notes/42')`} />
    <p>
      Back/forward buttons, <code>history.pushState()</code>, <code>history.replaceState()</code>, and query strings
      (like <code>/notes?tag=work</code>) all re-run the matching route’s loaders automatically.
    </p>

    <H3 id="scroll">Scroll and focus</H3>
    <p>
      After navigation, Kit scrolls smoothly to any matching <code>#fragment</code> element (or back to the top,
      respecting reduced-motion preferences), while back/forward leaves scroll restoration to the browser. Kit does not
      force keyboard focus automatically; if you want screen readers to land on the new page title, focus{' '}
      <code>main h1</code> in your root layout after navigation settles.
    </p>

    <H2 id="pending">Smooth loading states with pending</H2>
    <p>
      Between a click and the server’s JSON response, Kit can show a loading indicator without tearing down the screen.
      Export <code>pending = true</code> from the page or layout that should receive <code>loading: true</code> (the
      innermost exporter wins):
    </p>
    <Code lang="tsx" code={`export const pending = true`} />
    <p>
      During that pending render, <code>data</code> is <code>undefined</code>, so guard accesses with <code>data?.</code>.
    </p>

    <H3 id="keep-previous">Pattern: keep the current page visible while loading</H3>
    <p>
      A stateful root layout can hold onto the previous page while showing a subtle progress indicator, then swap in
      the new page the instant its data arrives (this is how <code>ajo.dev</code> itself works):
    </p>
    <Code lang="tsx" title="src/layout.tsx" code={`import type { Children, Stateful } from 'ajo'
import type { LayoutArgs } from 'ajo-kit'
import Problem from './problem'

export const pending = true

const Root: Stateful<LayoutArgs> = function* (args) {

  let previous: Children = args.children

  for (args of this) {
    if (args.loading) yield (
      <>
        <p class="loading" role="status">Loading…</p>
        <main key="main" aria-busy="true">{previous}</main>
      </>
    )
    else if (args.error) yield <main key="main"><Problem error={args.error} /></main>
    else {
      previous = args.children
      yield <main key="main">{args.children}</main>
    }
  }
}

export default Root`} />

    <H2 id="errors">Handling errors and 404s</H2>
    <p>
      Whenever a loader, <code>head()</code>, or middleware throws (<a href="/technology/kit/loaders#errors">Loaders</a>{' '}
      lists every error class), or no route matches (<code>404</code>), your root layout receives an <code>error</code>{' '}
      object (<code>{'{ status, message, fields? }'}</code>) instead of <code>data</code>. Render an error screen and
      skip <code>children</code> when <code>error</code> is present:
    </p>
    <Code lang="tsx" title="src/problem.tsx" code={`import type { Stateless } from 'ajo'

type Args = { error: { status: number; message: string } }

const Problem: Stateless<Args> = ({ error }) => (
  <section class="problem">
    <h1>{error.status === 404 ? 'Page not found' : 'Something went wrong'}</h1>
    {error.status < 500 && <p>{error.message}</p>}
    <p><a href="/">Back to your notes</a></p>
  </section>
)

export default Problem`} />
    <p>
      Because <code>error</code> is a plain JSON-safe <code>Issue</code> object (not a class instance), check{' '}
      <code>error.status</code> rather than <code>instanceof</code>. In production, any 500+ error message is always
      replaced with <code>Internal Server Error</code> for visitors while the full error logs on the server.
    </p>

    <H2 id="reconciliation">What stays alive between navigations</H2>
    <p>
      Because Ajo reconciles the DOM in place instead of reloading the page:
    </p>
    <ul>
      <li><strong>Shared layouts stay mounted:</strong> sidebar scroll position, open menus, and local layout state survive every route change.</li>
      <li><strong>Same-route params reuse the page:</strong> moving from <code>/notes/1</code> to <code>/notes/2</code> feeds new args into the same stateful page. Pass <code>{'key={data.note.id}'}</code> on a stateful child if you want fresh state per record.</li>
      <li><strong>Live updates and action refreshes</strong> flow through the exact same reconciliation path without flickering.</li>
    </ul>

    <Cards items={[
      ['/technology/kit/loaders', 'Loaders', 'Fetch server data for every layout and page.'],
      ['/technology/kit/actions', 'Actions', 'Handle form writes with validation and live updates.'],
      ['/technology/kit/api', 'API routes and middleware', 'Protect route subtrees with wares.ts.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-kit/README.md" />
  </>
)
