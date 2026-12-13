import { Cards, Code, H2, H3, Note, Source } from '../../../../docs/ui'

export default () => (
  <>
    <p>
      <code>ajo-kit-mail</code> gives your app one clean, safe path for transactional email (verification links,
      password resets, invites, or summaries). Every message is validated and frozen before hitting the network, each
      send makes one bounded attempt, and errors come back as predictable codes instead of messy provider prose.
    </p>

    <H2 id="install">Install</H2>
    <Code lang="sh" code={`pnpm add ajo-kit-mail@0.4.1`} />
    <p>
      Requires <code>ajo-kit</code> as a peer. Only install <code>nodemailer</code> (<code>^10.0.10</code>) if you use
      the Node-only SMTP transport (HTTP and local capture need nothing extra):
    </p>
    <Code lang="sh" code={`pnpm add nodemailer # only if using smtp()`} />

    <H2 id="setup">Configure once on startup</H2>
    <p>
      Put your mail setup in <code>src/mail.ts</code> and import it from root <code>src/wares.ts</code>. Here is the
      starter pattern: capture messages in memory during dev, and send via an HTTP email provider in production:
    </p>
    <Code lang="ts" title="src/mail.ts" code={`import { configure } from 'ajo-kit-mail'
import { capture } from 'ajo-kit-mail/capture'
import { http } from 'ajo-kit-mail/http'
import { env } from 'ajo-kit/platform'

export const mailbox = env('NODE_ENV') === 'production' ? null : capture({ keep: 20 })

configure({
  from: { address: 'notes@example.com', name: 'Ajo Notes' },
  transport: mailbox ?? http({
    url: 'https://api.provider.example/send',
    headers: () => ({ Authorization: \`Bearer \${env('MAIL_TOKEN')}\` }),
    body: mail => ({
      from: mail.from.address,
      to: mail.to.address,
      subject: mail.subject,
      text: mail.text,
    }),
  }),
})`} />
    <Code lang="ts" title="src/wares.ts" code={`import './mail'`} />
    <p>
      <code>configure()</code> is pure assignment (safe on hot reloads) and accepts an optional default{' '}
      <code>replyTo</code> and per-attempt <code>timeout</code> in milliseconds (10,000 by default). Using a dev
      transport like <code>capture()</code> when <code>NODE_ENV=production</code> immediately throws{' '}
      <code>Refused</code> (<code>invalid-config</code>). Add <code>src/mail.ts</code> to your Kit Vite{' '}
      <code>guard</code> list so browser code can never import it.
    </p>
    <Note kind="caution" title="Pass named senders as an object">
      <p>
        Strings must be bare email addresses. Passing <code>'Ajo Notes &lt;notes@example.com&gt;'</code> fails with{' '}
        <code>invalid-sender</code>; write <code>{"{ address: 'notes@example.com', name: 'Ajo Notes' }"}</code> instead.
      </p>
    </Note>

    <H2 id="sending">Send with deliver()</H2>
    <p>
      <code>deliver()</code> never throws: it always returns an <code>Outcome</code> object telling you whether it
      succeeded, failed locally, or failed at the provider (and whether retrying makes sense). Without a configured
      transport, it returns <code>no-transport</code>.
    </p>
    <Code lang="ts" code={`import { deliver } from 'ajo-kit-mail'

const outcome = await deliver({
  to: { address: 'ana@example.com', name: 'Ana' },
  subject: 'Reset your password',
  text: \`Choose a new password: \${link}\`,
  kind: 'reset',
  key: resetId,
  expires: Date.now() + 60 * 60 * 1000,
})

if (!outcome.ok && outcome.kind === 'undelivered' && outcome.retryable) scheduleRetry()`} />
    <Code lang="ts" title="Outcome" code={`type Outcome =
  | { ok: true; id: string }
  | { ok: false; kind: 'refused'; code: RefusalCode; error: Refused }
  | { ok: false; kind: 'undelivered'; code: DeliveryCode; retryable: boolean; error: Undelivered }`} />
    <p>
      In a route action, either turn failures into a calm message for the user or simply{' '}
      <code>if (!outcome.ok) throw outcome.error</code>:
    </p>
    <Code lang="ts" title="src/notes/handler.ts" code={`import { Failure, type Request } from 'ajo-kit'
import { authorize } from 'ajo-kit-auth'
import { deliver } from 'ajo-kit-mail'

export const actions = {
  email: async (req: Request) => {
    authorize(req)
    const outcome = await deliver({
      to: req.user!.email,
      subject: 'Your notes',
      text: await summary(req.user!.id),
    })
    if (!outcome.ok) throw new Failure(503, 'The message could not be delivered. Try again later.')
    return { message: 'Your notes were sent.' }
  },
}`} />

    <H2 id="messages">Message limits and safety rules</H2>
    <p>
      To prevent header injection and accidental fan-out of private credentials, every envelope is sealed strictly:
    </p>
    <ul>
      <li><strong>Single recipient:</strong> one mailbox of 3 to 254 characters (string or <code>{'{ address, name }'}</code>; optional display name is at most 128 bytes without <code>" &lt; &gt; , ; : \</code>).</li>
      <li><strong>Optional metadata:</strong> <code>kind</code> labels logs (a lowercase letter plus up to 31 lowercase letters, digits, or hyphens; default <code>mail</code>); <code>key</code> forwards an idempotency key (up to 128 characters from <code>A-Z a-z 0-9 . _ : -</code>); <code>expires</code> cancels expired credential mail before sending.</li>
      <li><strong>Header safety:</strong> control characters are rejected everywhere except message bodies; <code>from</code> and <code>replyTo</code> can be overridden per message; transports receive an <code>AbortSignal</code> firing at the earlier of <code>timeout</code> and <code>expires</code>.</li>
    </ul>

    <H2 id="transports">Built-in transports</H2>

    <H3 id="http">http() for production (Node and Ajo Engine)</H3>
    <p>
      Works with any HTTP email API over global <code>fetch</code>, with zero provider SDK bloat. Installing{' '}
      <code>ajo-kit-mail</code> automatically declares <code>kit.engine.net</code> for your build (see{' '}
      <a href="/technology/kit/build#engine-config">Build and configuration</a>):
    </p>
    <Code lang="ts" code={`import { http } from 'ajo-kit-mail/http'
import { env } from 'ajo-kit/platform'

const transport = http({
  url: 'https://api.provider.example/send',
  headers: () => ({ Authorization: \`Bearer \${env('MAIL_TOKEN')}\` }), // fresh per send
  body: mail => ({ from: mail.from.address, to: mail.to.address, subject: mail.subject, text: mail.text }),
  id: payload => (payload as { id?: string }).id,
})`} />
    <ul>
      <li>Sends <code>POST</code> as <code>application/json</code> by default and maps <code>key</code> to <code>Idempotency-Key</code>.</li>
      <li>Reads success JSON up to 64 KiB on Ajo Engine when <code>id</code> is provided; drops error bodies unread and maps status codes cleanly (429 to <code>throttled</code>, 5xx to <code>unavailable</code>, 401/403 to <code>auth</code>, 408 to <code>timeout</code>, other 4xx to <code>rejected</code>).</li>
    </ul>

    <H3 id="capture">capture() for local dev and tests</H3>
    <p>
      Keeps the latest 50 envelopes (or <code>keep</code>) in memory, prints safe summary logs with <code>log: true</code>,
      and exposes <code>messages</code>, <code>last()</code>, <code>clear()</code>, and <code>link(regex)</code> for
      super-clean tests:
    </p>
    <Code lang="ts" title="tests/mail.test.ts" code={`import { configure, deliver } from 'ajo-kit-mail'
import { capture } from 'ajo-kit-mail/capture'

const mailbox = capture()
configure({ transport: mailbox, from: 'notes@example.com' })

await deliver({ to: 'ana@example.com', subject: 'Reset', text: 'Open https://notes.example.com/reset/abc' })
mailbox.link(/\\/reset\\//) // extracts the reset link in one line`} />

    <H3 id="smtp">smtp() for Node-only environments</H3>
    <Code lang="ts" code={`import { smtp } from 'ajo-kit-mail/smtp'

const transport = smtp({ host: 'smtp.example.com', user: 'apikey', pass: process.env.SMTP_PASS })`} />
    <p>
      Opens one verified TLS 1.2+ connection per message through <code>nodemailer</code> (STARTTLS on 587, or{' '}
      <code>port: 465</code> + <code>implicit: true</code>). Takes explicit <code>host</code>, <code>user</code>,{' '}
      <code>pass</code>, and optional EHLO <code>name</code>.
    </p>
    <Note kind="caution" title="Not supported on Ajo Engine">
      <p>
        <code>ajo-kit-mail/smtp</code> depends on Node built-ins and is blocked from Ajo Engine builds. Use{' '}
        <code>http()</code> in production on Ajo Engine and <code>capture()</code> locally.
      </p>
    </Note>

    <H2 id="custom">Writing a custom transport</H2>
    <p>
      A transport is any async function accepting a <code>Sealed</code> envelope and returning <code>{'{ id }'}</code>.
      Respect <code>mail.signal</code>, wrap errors with <code>classify(error)</code>, and optionally set{' '}
      <code>dev: true</code> if it should be blocked in production:
    </p>
    <Code lang="ts" code={`import { classify, type Transport } from 'ajo-kit-mail'

const transport: Transport = async mail => {
  try {
    const result = await provider.send(
      { to: mail.to.address, subject: mail.subject, text: mail.text },
      { signal: mail.signal },
    )
    return { id: result.id }
  } catch (error) {
    throw classify(error) // sanitizes errors by shape only
  }
}`} />

    <H2 id="errors">Error codes and HTTP statuses</H2>
    <p>
      Both <code>Refused</code> (rejected locally before sending) and <code>Undelivered</code> (transport failed, with{' '}
      <code>retryable</code> and an optional protocol <code>hint</code>) extend Kit’s <code>Failure</code> and never
      leak recipient addresses, subjects, bodies, or raw provider text. Throwing <code>outcome.error</code> maps
      straight to HTTP: 500 for the configuration refusals (<code>no-transport</code>, <code>invalid-config</code>,{' '}
      <code>invalid-sender</code>, logged as <code>[mail] refused: code</code>), 422 for every other refusal, and 502
      for <code>Undelivered</code>.
    </p>

    <Cards items={[
      ['/technology/kit/packages/auth', 'Authentication', 'Mint the verification and reset links you email here.'],
      ['/technology/kit/actions', 'Actions', 'Trigger email sends cleanly from route actions.'],
      ['/technology/kit/build', 'Build and configuration', 'Declare required MAIL_* environment variables.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-kit-mail/README.md" />
  </>
)
