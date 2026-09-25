import { Cards, Code, H2, H3, Note, Source, Table } from '../../ui'

export default () => (
  <>
    <p>
      <code>ajo-kit-mail</code> gives an Ajo Kit application one careful path for email. Every message is validated and
      frozen before a transport sees it, delivery makes a single attempt under a hard deadline, and failures come back as
      a small set of codes with a retry verdict instead of provider text. It is meant for the mail an application sends on
      its own behalf: verification links, password resets, invitations, a copy of someone’s notes.
    </p>

    <H2 id="install">Install</H2>
    <Code lang="sh" code={`pnpm add ajo-kit-mail@0.3.0`} />
    <p>
      <code>ajo-kit</code> is a peer dependency. <code>nodemailer</code> (<code>^7.0.0</code>) is an optional peer used
      only by the SMTP transport; applications that use the HTTP or capture transports do not install it.
    </p>
    <Code lang="sh" code={`pnpm add nodemailer # only when using smtp()`} />

    <H2 id="setup">Configure a transport</H2>
    <p>
      Call <code>configure()</code> once while the server boots. The official starter keeps this in{' '}
      <code>src/mail.ts</code> and imports it from the root <code>wares.ts</code>. It captures mail in memory during
      development and posts to an HTTP provider in production:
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
      <code>configure()</code> is plain assignment: it opens no socket and starts no timer, so it is safe to run again on
      every development reload. It throws a <code>Refused</code> error with code <code>invalid-config</code> for a missing
      transport or an invalid <code>concurrency</code>, <code>label</code> or <code>observe</code>, and for a development
      transport such as <code>capture()</code> when <code>NODE_ENV</code> is <code>production</code>. <code>timeout</code>{' '}
      and <code>limit</code> are checked each time a message is sealed.
    </p>
    <Table
      head={['Option', 'Default', 'Meaning']}
      rows={[
        [<code>transport</code>, 'required', 'The delivery function.'],
        [<code>from</code>, 'required', <>Default sender: a bare address, or <code>{'{ address, name }'}</code>.</>],
        [<code>replyTo</code>, '—', 'Default reply address.'],
        [<code>timeout</code>, '10,000', 'Milliseconds allowed for one attempt.'],
        [<code>limit</code>, '262,144', 'Maximum bytes of text plus HTML. This is also the hard maximum.'],
        [<code>concurrency</code>, '4', 'Maximum sends in flight. It is backpressure, not throughput.'],
        [<code>label</code>, <>transport label</>, <>Name reported in delivery events; falls back to <code>mail</code>.</>],
        [<code>observe</code>, '—', 'Synchronous observer for delivery events.'],
      ]}
    />
    <Note kind="caution" title="Senders with a name">
      <p>
        A string is always a bare address. <code>'Ajo Notes &lt;notes@example.com&gt;'</code> is refused with{' '}
        <code>invalid-sender</code> when the first message is sealed; write{' '}
        <code>{"{ address: 'notes@example.com', name: 'Ajo Notes' }"}</code> instead.
      </p>
    </Note>
    <p>
      <code>configure()</code> also installs itself into <code>ajo-kit</code>’s mail seam. Code that already imports{' '}
      <code>send</code> from <code>ajo-kit/mail</code> now goes through the same validation, deadline and transport
      without being edited. Without any configuration, that seam throws in production and, in development, logs only the
      recipient and subject.
    </p>
    <Code lang="ts" code={`import { send } from 'ajo-kit/mail'

await send({ to: 'ana@example.com', subject: 'Welcome', text: 'Welcome to Ajo Notes.' })`} />
    <p>
      The package is marked server-only, so Kit blocks importing it from client code. Keep your own{' '}
      <code>src/mail.ts</code> on the server too, for example by adding it to the <code>guard</code> patterns of{' '}
      <code>kit()</code> in <code>vite.config.ts</code>.
    </p>

    <H2 id="sending">Send or deliver</H2>
    <p>Two functions send one message. They differ only in how they report failure.</p>
    <Code lang="ts" code={`import { deliver, send } from 'ajo-kit-mail'

// Resolves to the message id, or throws Refused or Undelivered.
const id = await send({ to: 'ana@example.com', subject: 'Your notes', text: summary })

// Never throws. Returns an Outcome to branch on.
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
  | { ok: true; id: string; transport: string }
  | { ok: false; kind: 'refused'; code: RefusalCode; error: Refused }
  | { ok: false; kind: 'undelivered'; code: DeliveryCode; retryable: boolean; error: Undelivered }`} />
    <p>
      The <code>id</code> is the provider’s id when the transport returns one, otherwise the envelope’s own UUID. There
      are no automatic retries; the package makes one attempt and tells you whether another one makes sense. In a route
      action, turn a failed outcome into a message the person can act on:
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

    <H2 id="messages">Messages</H2>
    <Table
      head={['Field', 'Type', 'Rules']}
      rows={[
        [<code>to</code>, 'address', 'Exactly one recipient. Credential mail must not fan out.'],
        [<code>subject</code>, 'string', 'Required, at most 255 bytes.'],
        [<code>text</code>, 'string', <>Plain-text body. <code>text</code> or <code>html</code> must be non-empty.</>],
        [<code>html</code>, 'string', 'Optional HTML body.'],
        [<><code>from</code>, <code>replyTo</code></>, 'address', 'Override the configured values for this message.'],
        [<code>kind</code>, 'string', <>Label for events such as <code>reset</code>, <code>verify</code> or <code>invite</code>. Default <code>mail</code>; a lowercase letter followed by up to 31 lowercase letters, digits or hyphens.</>],
        [<code>key</code>, 'string', <>Idempotency key forwarded to providers that accept one; up to 128 characters from <code>A–Z a–z 0–9 . _ : -</code>. It is never deduplicated locally.</>],
        [<code>expires</code>, <><code>Date</code> or number</>, 'Hard deadline. Pass the expiry of the credential the message carries.'],
      ]}
    />
    <ul>
      <li>
        An address is a single mailbox of 3 to 254 characters, as a string or <code>{'{ address, name }'}</code>. Names
        are at most 128 bytes and cannot contain <code>" &lt; &gt; , ; : \</code>.
      </li>
      <li>
        Control characters are rejected in addresses, names, subject, kind and key. That is the boundary that stops header
        injection. Bodies may contain line breaks.
      </li>
      <li>
        Text and HTML together may not exceed <code>limit</code>: 256 KiB by default, which is also the maximum.
      </li>
      <li>
        The deadline is the earlier of <code>timeout</code> from now and <code>expires</code>. A message whose deadline
        has already passed is refused as <code>expired</code>; otherwise the transport receives an{' '}
        <code>AbortSignal</code> that fires at the deadline. Sends waiting for a concurrency slot fail as{' '}
        <code>busy</code> when their deadline arrives.
      </li>
    </ul>

    <H2 id="transports">Transports</H2>

    <H3 id="http">http()</H3>
    <p>
      A JSON provider over the global <code>fetch</code>, available on Node and on Ajo Engine. The body mapping is the
      only provider-specific code you write.
    </p>
    <Code lang="ts" code={`import { http } from 'ajo-kit-mail/http'
import { env } from 'ajo-kit/platform'

const transport = http({
  url: 'https://api.provider.example/send',
  headers: () => ({ Authorization: \`Bearer \${env('MAIL_TOKEN')}\` }), // read on every send
  body: mail => ({ from: mail.from.address, to: mail.to.address, subject: mail.subject, text: mail.text }),
  id: payload => (payload as { id?: string }).id,
})`} />
    <ul>
      <li>
        It sends a <code>POST</code> with <code>Content-Type: application/json</code> unless you set another. A header
        factory lets a rotated token be read per send instead of captured at boot.
      </li>
      <li>The message <code>key</code> becomes the <code>Idempotency-Key</code> header.</li>
      <li>
        Success bodies are parsed as JSON up to 64 KiB; a larger body fails as a retryable <code>connection</code> error.
        Failure bodies are cancelled unread, and only the status is classified: 429 is <code>throttled</code>, 5xx is{' '}
        <code>unavailable</code>, 401 and 403 are <code>auth</code>, 408 is <code>timeout</code>, other 4xx are{' '}
        <code>rejected</code>.
      </li>
    </ul>
    <p>
      The starter reads the endpoint, token and sender from the environment and declares them in{' '}
      <code>kit.engine.env.required</code>, so a production build states what it needs. See{' '}
      <a href="/docs/kit/build">Build and configuration</a>.
    </p>

    <H3 id="smtp">smtp()</H3>
    <Code lang="ts" code={`import { smtp } from 'ajo-kit-mail/smtp'

const transport = smtp({ host: 'smtp.example.com', user: 'apikey', pass: process.env.SMTP_PASS })`} />
    <p>
      One connection per message through nodemailer, with mandatory verified TLS. STARTTLS is required on the default
      port 587; use <code>port: 465</code> with <code>implicit: true</code> for TLS from the first byte. The certificate
      is verified and TLS 1.2 is the floor. None of that is configurable, and there is no URL form: the connection takes
      discrete <code>host</code>, <code>user</code> and <code>pass</code> fields, with <code>user</code> and{' '}
      <code>pass</code> given together. <code>name</code> sets the EHLO name and defaults to the sender’s domain.
    </p>
    <Note kind="caution" title="Node hosts only">
      <p>
        <code>ajo-kit-mail/smtp</code> imports Node built-ins and nodemailer, and its export is blocked under the engine’s{' '}
        <code>ajo</code> condition. It cannot be part of an Ajo Engine production graph; engine deployments use{' '}
        <code>http()</code>. Local development uses <code>capture()</code> rather than an insecure SMTP setting.
      </p>
    </Note>

    <H3 id="capture">capture()</H3>
    <p>
      A bounded in-memory transport for development and tests. It keeps the newest 50 envelopes unless you pass{' '}
      <code>keep</code>, and with <code>log: true</code> it prints only the id, kind and recipient domain.{' '}
      <code>configure()</code> refuses it in production.
    </p>
    <Code lang="ts" title="tests/mail.test.ts" code={`import { configure, deliver, send } from 'ajo-kit-mail'
import { capture } from 'ajo-kit-mail/capture'

const mailbox = capture()
configure({ transport: mailbox, from: 'notes@example.com' })

await send({ to: 'ana@example.com', subject: 'Reset', text: 'Open https://notes.example.com/reset/abc' })
mailbox.link(/\\/reset\\//) // first matching URL in the last text body

mailbox.fail('throttled', 2) // the next two deliveries fail
const outcome = await deliver({ to: 'ana@example.com', subject: 'Reset', text: 'Again' })
// outcome: { ok: false, kind: 'undelivered', code: 'throttled', retryable: true, … }`} />
    <p>
      The capture also exposes <code>messages</code>, <code>last()</code> and <code>clear()</code>.
    </p>

    <H2 id="custom">Custom transports</H2>
    <p>
      A transport is an async function that receives a <code>Sealed</code> envelope and may return{' '}
      <code>{'{ id }'}</code>. Only <code>seal()</code> constructs a <code>Sealed</code> value, so a transport can never
      receive unvalidated input. Honour <code>mail.signal</code>, and pass failures through <code>classify()</code> so
      they keep the same sanitization:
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
    throw classify(error) // reads shape only: name, code and status fields
  }
}`} />
    <p>
      A transport may also carry a <code>label</code> for events, <code>dev: true</code> to be refused in production, and{' '}
      <code>verify(signal)</code> for <code>probe()</code>. The package exports <code>seal</code>, <code>domain</code> and{' '}
      <code>encode</code> (RFC 2047 encoded words) for transports that build their own headers.
    </p>

    <H2 id="errors">Errors</H2>
    <p>
      Both error classes extend Kit’s <code>Failure</code>, so a <code>send()</code> that throws inside an action becomes
      an HTTP error. Neither ever echoes an address, a subject, a body or provider prose.
    </p>
    <Table
      head={['Error', 'Status', 'Codes']}
      rows={[
        [<code>Refused</code>, '500', <><code>no-transport</code>, <code>invalid-config</code>, <code>invalid-sender</code>. These are configuration mistakes and are also logged as <code>[mail] refused: code</code>.</>],
        [<code>Refused</code>, '422', <><code>invalid-recipient</code>, <code>invalid-subject</code>, <code>invalid-name</code>, <code>invalid-kind</code>, <code>invalid-key</code>, <code>empty-body</code>, <code>too-large</code>, <code>expired</code></>],
        [<code>Undelivered</code>, '502', <>Retryable: <code>timeout</code>, <code>busy</code>, <code>connection</code>, <code>throttled</code>, <code>unavailable</code>. Final: <code>tls</code>, <code>auth</code>, <code>rejected</code>, <code>unknown</code>.</>],
      ]}
    />
    <p>
      A refusal means nothing was sent and no provider was contacted. <code>Undelivered</code> means the transport
      accepted the envelope and the attempt failed; it may carry a protocol status <code>hint</code> such as{' '}
      <code>smtp 451</code> or <code>status 429</code>.
    </p>

    <H2 id="observability">Observability</H2>
    <Code lang="ts" code={`configure({
  transport,
  from: 'notes@example.com',
  observe: delivery => console.log('[mail]', delivery.kind, delivery.outcome, delivery.code ?? '', \`\${delivery.ms}ms\`),
})`} />
    <p>
      Each delivery produces one event: <code>id</code>, <code>kind</code>, <code>transport</code>, <code>outcome</code>{' '}
      (<code>sent</code>, <code>refused</code> or <code>undelivered</code>), optional <code>code</code> and{' '}
      <code>retryable</code>, the recipient’s <code>domain</code> once the message validated, and the elapsed <code>ms</code>. Events are body-free by
      construction, and an observer that throws never changes delivery.
    </p>
    <p>
      <code>probe(timeout?)</code> runs the transport’s credential check without sending and resolves to{' '}
      <code>{'{ ok: true }'}</code> or <code>{'{ ok: false, error }'}</code>. Of the shipped transports only{' '}
      <code>smtp()</code> has a check; the others report <code>ok</code>.
    </p>

    <Cards items={[
      ['/docs/packages/auth', 'Authentication', 'Create the reset and verification links these messages carry.'],
      ['/docs/kit/actions', 'Actions', 'Send mail from a route action and report the result.'],
      ['/docs/kit/build', 'Build and configuration', 'Declare the environment a production build requires.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit-mail/README.md" label="ajo-kit-mail README" />
  </>
)
