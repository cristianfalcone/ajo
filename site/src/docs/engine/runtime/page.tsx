import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      Inside the engine, an application sees two things: a handful of native <code>runtime:*</code> modules and a
      prelude of web-style globals. Both are small on purpose. This page lists what exists, the limits of each piece,
      and how the process behaves around it.
    </p>
    <Note title="Kit applications rarely import these">
      <p>
        Kit maps its HTTP server, database, live updates and platform helpers onto these modules in its engine build.
        A Kit application normally never imports a <code>runtime:*</code> module directly; use Kit’s own APIs, and read
        this page to understand the ground they stand on.
      </p>
    </Note>

    <H2 id="modules">Runtime modules</H2>
    <p>
      The export registry lives in the engine’s <code>src/modules.h</code>, and this table follows it. Kit declares
      types only for the exports it imports itself. An import succeeds only when the module appears in the
      artifact’s <code>capabilities</code>. Otherwise it fails with an undeclared-capability error.
    </p>
    <Table
      head={['Module', 'Exports', 'Use']}
      rows={[
        [
          <code>runtime:http</code>,
          <><code>serve</code>, <code>files</code></>,
          'Serve HTTP/1.1 requests, stream server-sent events and serve static files.',
        ],
        [
          <code>runtime:net</code>,
          <code>request</code>,
          'One bounded HTTP(S) request. The global fetch is built on it.',
        ],
        [
          <code>runtime:sqlite</code>,
          <>default (<code>open</code>), <code>backup</code></>,
          'Database connections, prepared statements and online backup.',
        ],
        [
          <code>runtime:crypto</code>,
          <>
            <code>randomBytes</code>, <code>randomUUID</code>, <code>sha256</code>, <code>hmacSha256</code>,
            {' '}<code>createHash</code>, <code>timingSafeEqual</code>,
            {' '}<code>argon2Hash</code>, <code>argon2Verify</code>, <code>generateKeyPair</code>, <code>sign</code>,
            {' '}<code>verify</code>, <code>validatePublicKey</code>, <code>ageEncryptFile</code>
          </>,
          'Hashing, HMAC, Argon2id, Ed25519 keys and signatures, ES256 and RS256 verification, and age encryption.',
        ],
        [
          <code>runtime:app</code>,
          'default',
          'App root and data root, arguments, environment, host name, memory and uptime, shutdown hooks.',
        ],
        [
          <code>runtime:fs</code>,
          <>
            <code>readText</code>, <code>readBytes</code>, <code>sha256File</code>, <code>stat</code>,
            {' '}<code>statfs</code>, <code>listDirectory</code>, <code>makeDirectory</code>, <code>removeFile</code>,
            {' '}<code>watchDirectory</code>, <code>writeAtomic</code>, <code>writeBytesCreate</code>,
            {' '}<code>diffPages</code>, <code>applyPages</code>
          </>,
          'Confined file operations, directory watches and SQLite page deltas.',
        ],
        [
          <code>runtime:ipc</code>,
          <code>writePipe</code>,
          'Atomic, nonblocking writes to exact declared FIFOs. Never process execution.',
        ],
      ]}
    />

    <H3 id="authority">Declared authority</H3>
    <p>
      Importing a module is only the first check. Paths and pipes are authorized separately, from the
      artifact’s <code>fs.roots</code> and <code>ipc.pipes</code>:
    </p>
    <ul>
      <li>
        <code>runtime:fs</code> fails at load when the artifact declares no roots. Every path must be absolute,
        normalized and inside a declared root.
      </li>
      <li>
        <code>runtime:sqlite</code> opens databases only under declared roots. <code>backup</code> writes a
        create-only copy inside a declared root.
      </li>
      <li>
        <code>writePipe</code> opens only an exact declared FIFO and writes one line of at most <code>PIPE_BUF</code>{' '}
        bytes. A missing pipe, a pipe without a reader and a full pipe are distinct, retryable errors.
      </li>
      <li>
        Static file serving may also read the App’s own artifact directory. That does not make the directory a
        general filesystem or SQLite root.
      </li>
    </ul>

    <H3 id="bounds">Bounds worth knowing</H3>
    <Table
      head={['Operation', 'Limit']}
      rows={[
        [<code>readText</code>, '1 MiB by default, 8 MiB at most.'],
        [<code>readBytes</code>, 'At most 8 MiB per call.'],
        [<code>listDirectory</code>, 'Throws past 4096 entries.'],
        [<code>writeAtomic</code>, 'A string or Uint8Array of at most 8 MiB. Temporary file and rename in the same directory; mode 0600.'],
        [<code>writeBytesCreate</code>, 'Fails if the destination exists.'],
        [<code>makeDirectory</code>, 'One directory, mode 0700; the parent must exist.'],
        [<code>sign</code>, 'Messages up to 8 MiB.'],
        [<code>request</code>, 'Engine-owned framing headers; global-unicast destinations only; the whole response is buffered.'],
      ]}
    />

    <H3 id="direct-use">When you need a runtime module</H3>
    <p>
      Node has no <code>runtime:*</code> modules, so code that imports them needs a separate implementation for{' '}
      <code>kit dev</code> and tests. Kit’s engine build resolves package exports with the <code>ajo</code>{' '}
      condition, which lets a small private package choose its implementation at build time. Ajo Server’s
      administration App reaches the engine this way:
    </p>
    <Code lang="json" title="packages/notes-host/package.json" code={`{
  "name": "notes-host",
  "private": true,
  "type": "module",
  "exports": {
    ".": {
      "types": "./src/index.d.ts",
      "ajo": "./src/ajo.js",
      "default": "./src/node.js"
    }
  }
}`} />
    <Code lang="js" title="packages/notes-host/src/ajo.js" code={`import app from 'runtime:app'

export const uptimeSeconds = app.uptimeSeconds
export const rssBytes = app.rssBytes
export const onShutdown = callback => app.onShutdown(callback)`} />
    <p>
      Production never falls back to the Node implementation. Keep both sides aligned where they share a contract;
      the declaration file alone does not prove that they do.
    </p>

    <H2 id="globals">Web-style globals</H2>
    <p>
      The prelude is plain JavaScript compiled into the runtime. It provides a deliberate subset of web APIs, not
      browser or Node parity. Beyond the language built-ins and this list, nothing is defined: there is
      no <code>process</code>, <code>Buffer</code>, <code>Blob</code>, <code>FormData</code>, stream API or
      global <code>crypto</code>.
    </p>
    <Table
      head={['Global', 'Notes']}
      rows={[
        [<code>fetch</code>, 'Buffers bounded request and response bodies. Not a streaming Fetch implementation.'],
        [<><code>Headers</code>, <code>Response</code></>, <>Responses come from <code>fetch</code>, with <code>text()</code>, <code>json()</code> and <code>arrayBuffer()</code>.</>],
        [<><code>AbortController</code>, <code>AbortSignal</code></>, <>Including <code>AbortSignal.timeout()</code>.</>],
        [<><code>URL</code>, <code>URLSearchParams</code></>, 'URL parsing and query strings.'],
        [<><code>TextEncoder</code>, <code>TextDecoder</code></>, <>UTF-8 only. <code>{"new TextDecoder('utf-8', { fatal: true })"}</code> throws on malformed input instead of replacing it; there is no streaming decode.</>],
        [<code>Intl</code>, <>A frozen en-US and UTC subset: <code>DateTimeFormat</code> and <code>RelativeTimeFormat</code>.</>],
        [<>Timers</>, <><code>setTimeout</code>, <code>setInterval</code>, <code>clearTimeout</code>, <code>clearInterval</code>.</>],
        [<code>performance</code>, <><code>performance.now()</code>, a monotonic clock.</>],
        [<code>console</code>, <><code>log</code>, <code>info</code> and <code>debug</code> to standard output; <code>warn</code> and <code>error</code> to standard error.</>],
      ]}
    />
    <H3 id="fetch">fetch</H3>
    <p>
      Request bodies are strings or <code>Uint8Array</code>; the whole response body is buffered up to a bounded
      size before <code>fetch</code> resolves. Every connection and every redirect hop is checked after name
      resolution: destinations that are not global, such as loopback or private addresses, are refused. TLS peers are
      verified against the configured CA store, so an image that makes outbound HTTPS requests needs a CA bundle.
    </p>
    <H3 id="intl">Intl</H3>
    <p>
      <code>Intl</code> is not ECMA-402. <code>DateTimeFormat</code> and <code>RelativeTimeFormat</code> format in
      en-US and UTC only, alongside the <code>Date</code> locale methods. An unsupported locale, option, time zone or
      unit throws instead of approximating; even a <code>timeZone</code> option is rejected, and relative units stop at
      days. <code>Intl</code> has no other formatters and there is no <code>navigator</code> global, so server code that
      reaches for either fails when it runs on the engine; Kit’s build does not check for it. A journal App formats its
      dates within those bounds:
    </p>
    <Code lang="ts" code={`const format = new Intl.DateTimeFormat('en-US', { month: 'short', day: 'numeric', year: 'numeric' })
format.format(Date.UTC(2026, 8, 25)) // 'Sep 25, 2026'`} />
    <H3 id="console">console</H3>
    <p>
      Each argument is converted to a string and separated by a space; objects are not inspected. Log
      with <code>JSON.stringify(value)</code> when you need structure.
    </p>

    <H2 id="process">The process</H2>
    <p>
      <strong>One JavaScript thread.</strong> JavaScript runs on a single thread, driven by an epoll reactor that dispatches I/O, timers and worker
      completions. DNS resolution and Argon2 run on a native worker pool, and worker jobs never touch JavaScript
      values. Ordinary SQLite work and signature verification stay synchronous on the JavaScript thread, so a slow
      query delays every request.
    </p>
    <p>
      <strong>Unhandled rejections are fatal.</strong> A promise rejection that nothing handles ends the process. Await or catch every promise you start, including
      fire-and-forget work.
    </p>
    <p>
      <strong>Shutdown is bounded.</strong> <code>SIGTERM</code> or <code>SIGINT</code> starts a drain: the engine stops accepting new work, runs the
      registered shutdown hooks and waits for outstanding work under a deadline. If the deadline passes, the process
      exits with an error. Native deadlines and quotas use the reactor’s own timers, not writable JavaScript globals.
    </p>

    <H2 id="language">The language profile</H2>
    <p>
      The runtime is parserless: <code>eval</code> and the <code>Function</code> constructor are never admitted,
      and <code>WeakRef</code> and <code>FinalizationRegistry</code> are outside the current profile. The compiler
      records these uses in the artifact’s <a href="/docs/engine/artifact#features">feature scan</a>, and the
      runtime refuses an artifact that requires them. The profile is not all of ECMAScript plus browser APIs;
      unsupported surfaces stay explicit rather than approximated.
    </p>

    <Cards items={[
      ['/docs/engine/artifact', 'The artifact', 'Capabilities, roots and the feature scan in the manifest.'],
      ['/docs/engine/security', 'Security model', 'What each interface enforces, and its residuals.'],
      ['/docs/kit/database', 'Database', 'Kit’s SQLite layer on top of runtime:sqlite.'],
    ]} />

    <Source href={[
      'https://github.com/cristianfalcone/ajo-js/blob/main/docs/architecture.md',
      'https://github.com/cristianfalcone/ajo-js/blob/main/src/modules.h',
    ]} />
  </>
)
