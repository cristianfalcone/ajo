import { Cards, Code, H2, H3, Note, Table } from '../../../docs/ui'

export default () => (
  <>
    <p>
      Inside Ajo Engine, your app sees a deliberately small, predictable surface: seven native <code>runtime:*</code>{' '}
      modules plus a focused set of web globals. Every API is bounded by design so small apps stay fast and
      predictable.
    </p>
    <Note title="Using Ajo Kit? You rarely import these directly">
      <p>
        Kit wires HTTP, SSE, SQLite, auth crypto, and env vars onto these modules automatically during{' '}
        <code>pnpm kit build</code>. Read this page to understand what powers Kit underneath and which web globals exist
        in production.
      </p>
    </Note>

    <H2 id="modules">The seven runtime:* modules</H2>
    <p>
      An app can only import a <code>runtime:*</code> module listed in its manifest’s <code>capabilities</code>;
      anything else throws an undeclared-capability error.
    </p>
    <Table
      head={['Module', 'Exports', 'Purpose']}
      rows={[
        [<code>runtime:http</code>, <><code>serve</code>, <code>files</code></>, 'HTTP/1.1 server, SSE live streams, and static files.'],
        [<code>runtime:net</code>, <code>request</code>, 'Bounded outbound HTTP(S) client backing global fetch.'],
        [<code>runtime:sqlite</code>, <>default (<code>open</code>), <code>backup</code></>, 'SQLite connections, prepared statements, and online backups.'],
        [
          <code>runtime:crypto</code>,
          <><code>randomBytes</code>, <code>randomUUID</code>, <code>sha256</code>, <code>hmacSha256</code>, <code>createHash</code>, <code>timingSafeEqual</code>, <code>argon2Hash</code>, <code>argon2Verify</code>, <code>generateKeyPair</code>, <code>sign</code>, <code>verify</code>, <code>validatePublicKey</code>, <code>ageEncryptFile</code></>,
          'Hashing, HMAC, Argon2id, Ed25519 signing, ES256/RS256 verification, and age encryption.',
        ],
        [<code>runtime:app</code>, 'default', 'App/data roots, args, env, hostname, memory/uptime stats, and shutdown hooks.'],
        [
          <code>runtime:fs</code>,
          <><code>readText</code>, <code>readBytes</code>, <code>sha256File</code>, <code>stat</code>, <code>statfs</code>, <code>listDirectory</code>, <code>makeDirectory</code>, <code>removeFile</code>, <code>watchDirectory</code>, <code>writeAtomic</code>, <code>writeBytesCreate</code>, <code>diffPages</code>, <code>applyPages</code></>,
          'Confined file operations, directory watches, and SQLite page deltas.',
        ],
        [<code>runtime:ipc</code>, <code>writePipe</code>, 'Atomic nonblocking writes to exact declared FIFOs (never spawns processes).'],
      ]}
    />

    <H3 id="authority">Path and pipe confinement</H3>
    <ul>
      <li><strong><code>runtime:fs</code> &amp; <code>runtime:sqlite</code>:</strong> every path must be absolute, normalized, and inside a declared <code>fs.roots</code> directory (static files can also serve from the artifact directory itself, without exposing it to general fs/SQLite calls).</li>
      <li><strong><code>runtime:ipc</code>:</strong> opens only exact declared <code>ipc.pipes</code> FIFOs and writes at most <code>PIPE_BUF</code> bytes atomically, returning clear retryable errors if missing, full, or unread.</li>
    </ul>

    <H3 id="bounds">Built-in size limits</H3>
    <Table
      head={['Operation', 'Limit']}
      rows={[
        [<code>readText</code>, '1 MiB default, 8 MiB max.'],
        [<code>readBytes</code> / <code>writeAtomic</code> / <code>sign</code>, 'Up to 8 MiB (writeAtomic writes a temp file + rename in mode 0600).'],
        [<code>listDirectory</code>, 'Throws above 4096 entries.'],
        [<code>writeBytesCreate</code>, 'Refuses to overwrite an existing file.'],
        [<code>makeDirectory</code>, 'Single directory, mode 0700 (parent must already exist).'],
        [<code>request</code>, 'Global-unicast destinations and engine-owned framing headers. Both response modes enforce a total decoded body limit of 8 MiB by default.'],
      ]}
    />

    <H3 id="direct-use">Bridging Node dev and Engine prod</H3>
    <p>
      If you write a package that calls a <code>runtime:*</code> module directly, use the <code>ajo</code> export
      condition in <code>package.json</code> so Vite uses your Node adapter in dev/tests and Kit bundles the engine
      implementation for production:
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

    <H2 id="globals">Available web globals</H2>
    <p>
      Beyond standard JavaScript built-ins, the engine exposes only the focused web globals below. There is no{' '}
      <code>process</code>, <code>Buffer</code>, <code>Blob</code>, <code>FormData</code>, <code>navigator</code>,
      Web Streams API, or global <code>crypto</code>:
    </p>
    <Table
      head={['Global', 'What works (and key limits)']}
      rows={[
        [<code>fetch</code>, <>Accepts string or <code>Uint8Array</code> request bodies and buffers the response by default. With <code>{'{ stream: true }'}</code>, headers arrive first. Use <code>for await</code> on <code>response.body</code> for byte chunks. In both modes, if <code>Content-Length</code> declares a response body larger than <code>maxBody</code>, <code>fetch()</code> rejects with <code>EBODYLIMIT</code> at the headers. Breaking closes the connection. An abandoned response closes at its deadline. Every hop checks the destination and HTTPS verifies the peer against the CA store.</>],
        [<><code>Headers</code>, <code>Response</code></>, <>Returned by <code>fetch</code> with <code>text()</code>, <code>json()</code>, and <code>arrayBuffer()</code>.</>],
        [<><code>AbortController</code>, <code>AbortSignal</code></>, <>Includes <code>AbortSignal.timeout()</code>.</>],
        [<><code>URL</code>, <code>URLSearchParams</code></>, 'Standard URL and query parsing.'],
        [<><code>TextEncoder</code>, <code>TextDecoder</code></>, <>UTF-8 only (supports <code>{'{ fatal: true }'}</code>; no streaming mode).</>],
        [<code>Intl</code>, <>Minimal <code>en-US</code> + UTC subset: <code>DateTimeFormat</code> and <code>RelativeTimeFormat</code> (up to days; unsupported locales or <code>timeZone</code> throw instead of guessing).</>],
        ['Timers & clock', <><code>setTimeout</code>, <code>setInterval</code>, <code>clearTimeout</code>, <code>clearInterval</code>, and <code>performance.now()</code>.</>],
        [<code>console</code>, <><code>log/info/debug</code> to stdout, <code>warn/error</code> to stderr. Converts args to strings without deep inspection; use <code>JSON.stringify()</code> for objects.</>],
      ]}
    />
    <Code lang="ts" title="Safe date formatting on Ajo Engine" code={`const format = new Intl.DateTimeFormat('en-US', { month: 'short', day: 'numeric', year: 'numeric' })
format.format(Date.UTC(2026, 8, 25)) // 'Sep 25, 2026'`} />

    <H2 id="process">Process behavior</H2>
    <ul>
      <li><strong>Single JS thread + native worker pool:</strong> JavaScript stays single-threaded on an epoll loop while DNS and Argon2 offload to native workers. Keep SQLite queries fast and indexed, since queries run synchronously on the JS thread.</li>
      <li><strong>Unhandled rejections exit immediately:</strong> always await or catch every promise, including background tasks.</li>
      <li><strong>Graceful, bounded shutdown:</strong> <code>SIGTERM</code> / <code>SIGINT</code> stops new requests, runs registered <code>onShutdown</code> hooks, and exits with an error if draining misses the native deadline.</li>
    </ul>

    <H2 id="language">Language profile</H2>
    <p>
      Because the production binary has no parser, <code>eval</code> and <code>new Function</code> are permanently
      disabled, and <code>WeakRef</code> / <code>FinalizationRegistry</code> are outside the current profile (flagged
      in the <a href="/technology/engine/artifact#features">feature scan</a>).
    </p>

    <Cards items={[
      ['/technology/engine/artifact', 'The artifact', 'Capabilities, roots, and feature checks in manifest.json.'],
      ['/technology/engine/security', 'Security model', 'What every interface enforces and its honest limits.'],
      ['/technology/kit/database', 'Database', 'How Kit builds Kysely and migrations on runtime:sqlite.'],
    ]} />
  </>
)
