import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      Kit builds its routes from the files under <code>src</code>. A <code>page.tsx</code> is the component for a URL, a
      {' '}<code>layout.tsx</code> wraps every page below its directory, and the directory names make the path. The same
      route table serves the first request on the server and every navigation after it in the browser.
    </p>

    <H2 id="files">From files to URLs</H2>
    <p>
      Kit collects every file that matches <code>{'src/**/{layout,page}.{js,ts,jsx,tsx}'}</code>. The directory that
      holds a <code>page</code> file becomes its path.
    </p>
    <Table
      head={['File', 'URL', 'On the server']}
      rows={[
        [<code>src/page.tsx</code>, <code>/</code>, '—'],
        [<code>src/notes/page.tsx</code>, <code>/notes</code>, '—'],
        [<code>src/notes/[id]/page.tsx</code>, <code>/notes/:id</code>, <code>req.params.id</code>],
        [<code>src/help/[...]/page.tsx</code>, <code>/help/*</code>, <code>req.params['*']</code>],
        [<code>src/(account)/login/page.tsx</code>, <code>/login</code>, '—'],
      ]}
    />
    <p>
      Any file named <code>page</code> or <code>layout</code> is a route file, whatever directory it sits in, so give
      other components different names. Components, helpers and data modules can live anywhere under
      {' '}<code>src</code>.
    </p>

    <H2 id="segments">Dynamic segments and groups</H2>
    <p>
      A directory named in brackets, such as <code>[id]</code>, matches one path segment and exposes it as a parameter.
      Loaders and actions read it from <code>req.params</code>, already URL-decoded.
    </p>
    <p>
      A catch-all is written exactly <code>[...]</code>, with no name. It matches everything after its parent path:
      {' '}<code>src/help/[...]/page.tsx</code> matches <code>/help/install</code> and <code>/help/kit/cli</code>, and the
      remainder is <code>req.params['*']</code>. It does not match <code>/help</code> itself; give that URL its own page.
    </p>
    <p>
      A directory named in parentheses, such as <code>(account)</code>, is a group. It adds nothing to the URL, but it
      can hold a <code>layout.tsx</code>, a <code>handler.ts</code> or a <code>wares.ts</code>. Groups give several
      routes a shared layout or shared middleware without a shared path prefix.
    </p>
    <Note kind="caution" title="Overlapping routes">
      <p>
        Routes are matched in the order Kit discovers them, not ranked by specificity. Avoid a static directory beside a
        dynamic one that matches the same URL, such as <code>notes/new</code> next to <code>notes/[id]</code>.
      </p>
    </Note>
    <Note title="Parameters in components">
      <p>
        In ajo-kit 0.3.2 the <code>params</code> argument of pages and layouts is filled by the client router during
        navigation. The server render, and the first client render that continues from it, receive an empty object, and
        the client names a catch-all parameter <code>wild</code> where the server uses <code>*</code>. Read parameters in
        the loader from <code>req.params</code> and return what the component needs as data.
      </p>
    </Note>

    <H2 id="layouts">Nested layouts</H2>
    <p>
      Every directory on the way to a page can contribute a layout. For <code>/notes/42</code>, Kit composes
      {' '}<code>src/layout.tsx</code>, then <code>src/notes/layout.tsx</code>, then <code>src/notes/[id]/page.tsx</code>,
      passing each level to the one above as <code>children</code>. A directory without a <code>layout.tsx</code> adds
      no level.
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
      Each component receives its own slice of server data: a layout gets what its directory’s <code>layout()</code>{' '}
      loader returned, and the page gets what <code>page()</code> returned. <a href="/docs/kit/loaders">Loaders</a> explains
      how those are produced and how a page can read its layouts’ data.
    </p>

    <H2 id="args">Page and layout arguments</H2>
    <p>
      Pages receive <code>PageArgs</code> and layouts receive <code>LayoutArgs</code>, both exported as types from
      {' '}<code>ajo-kit</code> and generic over the shape of <code>data</code>.
    </p>
    <Table
      head={['Argument', 'Type', 'Meaning']}
      rows={[
        [<code>params</code>, <code>Record&lt;string, string&gt;</code>, <>Route parameters from the client router. See the note in <a href="#segments">Dynamic segments</a>.</>],
        [<code>data</code>, <code>T | undefined</code>, <>This level’s loader result; <code>{'{}'}</code> when it has no loader. <code>undefined</code> while a navigation is pending and after an error.</>],
        [<code>loading</code>, <code>boolean</code>, <>True only for the <a href="#pending">pending boundary</a>, while a navigation waits for data.</>],
        [<code>error</code>, <code>Failure | undefined</code>, <>Set when the route failed. See <a href="#errors">Errors</a>.</>],
        [<code>children</code>, <code>Children</code>, 'Layouts only: the next layout, or the page.'],
      ]}
    />

    <H2 id="navigation">Client navigation</H2>
    <p>
      After the first load, Kit’s client router handles same-origin links. A click pushes a history entry, fetches the
      new route’s data as JSON and renders it into the page already on screen. The browser keeps the click when the link:
    </p>
    <ul>
      <li>has a <code>target</code> attribute, such as <code>target="_blank"</code> or <code>target="_self"</code>;</li>
      <li>points to another host, or its <code>href</code> starts with <code>#</code>;</li>
      <li>is clicked with a modifier key or a button other than the primary one;</li>
      <li>was already handled by a listener that called <code>preventDefault()</code>.</li>
    </ul>
    <p>
      Every other same-origin link becomes a client navigation, including links to static files or <code>/api</code>{' '}
      endpoints. Give those <code>target="_self"</code> so the browser loads them itself.
    </p>
    <p>
      To navigate from code, call <code>navigate()</code>. It pushes a history entry and runs the router; it has no
      replace option.
    </p>
    <Code lang="ts" code={`import { navigate } from 'ajo-kit'

navigate('/notes/42')`} />
    <p>
      The router also runs on back and forward, and whenever code calls <code>history.pushState()</code> or
      {' '}<code>history.replaceState()</code>, so changing the URL through the History API loads that route again, loaders
      included. The query string is part of the request: <code>/notes?tag=work</code> runs the <code>/notes</code> loaders
      with <code>req.query.tag</code> set. Route patterns match the path only.
    </p>

    <H3 id="scroll">Scroll, fragments and focus</H3>
    <p>
      When a navigation finishes, Kit scrolls to the element whose <code>id</code> matches the URL’s fragment, or to the
      top when there is no fragment or no such element. The scroll is smooth unless the user prefers reduced motion. It
      happens after every navigation, back and forward included; earlier scroll positions are not restored. A link to
      another route with a fragment, such as <code>/docs/kit/loaders#head</code>, loads the route and then scrolls to the
      heading. A fragment-only link stays with the browser and loads nothing.
    </p>
    <p>
      Kit does not move keyboard focus. If you want screen reader and keyboard users to land on the new content, a
      layout can focus the page’s main heading once a navigation settles.
    </p>

    <H2 id="pending">Pending navigation</H2>
    <p>
      Between a click and the arrival of the new route’s data, Kit renders the new route once without data. The
      {' '}<code>pending</code> export chooses which single component receives <code>loading</code> during that render:
    </p>
    <Code lang="tsx" code={`export const pending = true`} />
    <ul>
      <li>If the page module exports it, the page receives <code>loading</code>.</li>
      <li>Otherwise the innermost layout that exports it does.</li>
      <li>If none does, every component renders with <code>loading</code> false.</li>
    </ul>
    <p>
      <code>pending</code> only decides who draws the loading state. It does not change when loaders run or when data is
      fetched. During that render <code>data</code> is <code>undefined</code> for every layout and for the page, so each
      of them must tolerate it.
    </p>

    <H3 id="keep-previous">Keep the previous page while loading</H3>
    <p>
      A root layout can hold on to the page it last showed and keep rendering it until the new route is ready. The demo
      application in the <code>ajo-kit</code> repository uses this pattern:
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
    <p>
      While <code>loading</code> is true the layout renders its previous children again, which are the previous route’s
      layouts and page with their previous data, and adds an indicator. When the route settles it swaps in the new
      children. This works as long as no deeper layout or page also exports <code>pending</code>, because only the
      innermost boundary receives <code>loading</code>. Delaying the indicator with a CSS animation keeps fast
      navigations from flashing it.
    </p>

    <H2 id="errors">Errors and missing pages</H2>
    <p>
      When a route fails, components receive <code>error</code> in place of <code>data</code>. It carries a
      {' '}<code>status</code> and a <code>message</code>.
    </p>
    <Table
      head={['Cause', 'Status']}
      rows={[
        [<>A loader, <code>head()</code> or middleware throws <code>Missing</code>, <code>Forbidden</code>, <code>Denied</code>, <code>Invalid</code> or <code>Failure</code></>, <>404, 403, 401, 400, or the status given to <code>Failure</code></>],
        ['Any other thrown error', <>Its <code>status</code> or <code>statusCode</code> when that is between 400 and 599; otherwise 500</>],
        ['No page matches the URL', '404'],
        ['The navigation request fails in the browser', '500'],
      ]}
    />
    <p>
      On a document request the server renders the root layout with <code>error</code>, leaves the page empty, and
      responds with the error’s status. On a client navigation the matched route’s layouts and page all receive
      {' '}<code>error</code>; for a URL that matches nothing, only the root layout does. The root layout sees the error in
      every case, so give the application a <code>src/layout.tsx</code> that handles it, as in the layout above, and
      don’t render <code>children</code> while it is set.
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
      After a server-rendered error, the client continues with <code>error</code> as a plain object holding
      {' '}<code>status</code> and <code>message</code>, not a <code>Failure</code> instance. Compare <code>error.status</code>{' '}
      rather than using <code>instanceof</code>.
    </p>
    <Note kind="caution" title="Server errors">
      <p>
        Show a fixed message for statuses of 500 and above. In production Kit replaces those messages with
        “Internal Server Error” in JSON responses and in the page state, but the server render passes the original error
        to your layout.
      </p>
    </Note>

    <H2 id="reconciliation">What persists between routes</H2>
    <p>
      Kit does not reload the document between routes. Each navigation builds a new component tree, and Ajo reconciles
      it with the DOM already on screen:
    </p>
    <ul>
      <li>
        Layouts are keyed by their directory. A layout that wraps both the old and the new route keeps its element, and
        a stateful layout also keeps its generator, local variables and listeners, receiving the new arguments in its
        render loop.
      </li>
      <li>
        A stateful page keeps its instance when the next URL resolves to the same page under the same layouts, as from
        {' '}<code>/notes/1</code> to <code>/notes/2</code>. It gets new arguments, not a fresh start. Reset per-note state
        yourself, or give a stateful child a key such as <code>{'key={data.note.id}'}</code> so it starts over for each
        note.
      </li>
      <li>
        Stateless pages and layouts render in place. Elements that line up by position and tag are updated rather than
        recreated.
      </li>
    </ul>
    <p>
      That is why a sidebar’s scroll position, an open menu or a playing animation in a shared layout survives a
      navigation. <a href="/docs/kit/live">Live updates</a> and refreshes after <a href="/docs/kit/actions">actions</a>{' '}
      take the same path: they render the active route again with new data, without navigating.
    </p>

    <Cards items={[
      ['/docs/kit/loaders', 'Loaders', 'Produce the data each layout and page receives.'],
      ['/docs/kit/actions', 'Actions', 'Handle forms and writes on the server.'],
      ['/docs/kit/api', 'API routes and middleware', 'Guard a branch of routes with wares.ts.'],
    ]} />

    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit/README.md" label="ajo-kit README" />
  </>
)
