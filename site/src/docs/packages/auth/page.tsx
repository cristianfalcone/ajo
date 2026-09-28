import { Cards, Code, H2, Note, Source, Steps } from '../../ui'

export default () => (
  <>
    <p>
      <code>ajo-kit-auth</code> adds authentication and authorization to an Ajo Kit application: cookie sessions, CSRF
      protection, route guards, bearer tokens with abilities, teams, invitations, passkeys, password reset and email
      verification. It keeps users, sessions, tokens and the rest in the application’s SQLite database through Kysely,
      and ships its own migrations.
    </p>
    <p>
      Each piece is a plain function you call from handlers and <code>wares.ts</code> files. Nothing runs until you
      register the middleware or call an API, so an application can adopt sessions first and add tokens, teams or
      passkeys later. This guide walks through each piece; the package README lists every function and option.
    </p>

    <H2 id="install">Install</H2>
    <Code lang="sh" code={`pnpm add ajo-kit-auth@0.7.0`} />
    <p>
      The package needs <code>ajo-kit</code> <code>^0.4.0</code> as a peer dependency and Node 22.18 or newer for development.
      Password hashing depends on <code>argon2</code>, which has a native build step. The official starter allows it next
      to the two builds from the <a href="/docs/start">quick start</a>:
    </p>
    <Code lang="text" title="pnpm-workspace.yaml" code={`allowBuilds:
  argon2: true
  better-sqlite3: true
  esbuild: true`} />
    <p>
      The package is marked server-only, so Kit’s Vite plugin blocks importing it from client code. Browser code that
      needs ability checks imports them from <code>ajo-kit-auth/ability</code> instead.
    </p>

    <H2 id="setup">Set up</H2>
    <Steps>
      <li>
        <p>
          Include the auth tables in your database type. <code>Auth</code> describes every table the package owns;
          extend it with your own. The rest of this module follows the <a href="/docs/kit/database">Database</a> guide.
        </p>
        <Code lang="ts" title="src/database.ts" code={`import { db as database, type Generated } from 'ajo-kit/database'
import type { Auth } from 'ajo-kit-auth'

interface Notes {
  id: Generated<number>
  user: number
  text: string
  created: Generated<string>
}

export interface Database extends Auth {
  notes: Notes
}

export const db = () => database<Database>()`} />
      </li>
      <li>
        <p>
          Register the two root middlewares. <code>wares.session()</code> resolves <code>req.user</code>;{' '}
          <code>wares.csrf</code> rejects unsafe cookie-authenticated requests from other origins. The package queries the
          application’s shared connection, <code>db()</code> from <code>ajo-kit/database</code>, so there is nothing to
          configure.
        </p>
        <Code lang="ts" title="src/wares.ts" code={`import type { Middleware } from 'ajo-kit'
import { wares } from 'ajo-kit-auth'

export default [wares.session(), wares.csrf] satisfies Middleware[]`} />
      </li>
      <li>
        <p>
          Run the migrations. The package declares <code>kit.migrations</code>, so <code>kit migrate</code> discovers
          them <a href="/docs/kit/database#sources">next to your own</a> and creates the auth, passkey, team and
          invitation tables.
        </p>
        <Code lang="sh" code={`pnpm exec kit migrate up`} />
      </li>
      <li>
        <p>
          Seed the roles your application uses. The package reads the <code>roles</code> table (a name and a JSON array of
          abilities) and the <code>members</code> table that assigns them, but never creates roles itself.
        </p>
        <Code lang="ts" title="db/seeds/roles.ts" code={`import type { Kysely } from 'ajo-kit/database'

export async function seed(db: Kysely<any>) {
  await db.insertInto('roles')
    .values([
      { name: 'admin', abilities: JSON.stringify(['*']) },
      { name: 'editor', abilities: JSON.stringify(['notes:*']) },
    ])
    .onConflict(conflict => conflict.column('name').doNothing())
    .execute()
}`} />
      </li>
      <li>
        <p>
          Set <code>APP_SECRET</code>. It signs email verification links. Development runs without it on a built-in
          placeholder. The package declares it required in <code>kit.engine</code>, so the engine refuses to start
          without it, and in production (<code>NODE_ENV=production</code>) every operation that needs the secret throws
          when it is missing, shorter than 32 characters or a sample placeholder.
        </p>
        <Code lang="text" title=".env" code={`APP_URL=http://localhost:5173
APP_SECRET=<32+ random characters from your secret manager>`} />
      </li>
    </Steps>
    <p>
      For non-local production, set <code>APP_URL</code> to the public origin used in generated links. When the host
      supplies a managed origins manifest, <code>APP_URL</code> must be an exact HTTPS origin listed there, and form
      checks use the current request origin through <code>requestOrigin(req)</code> from <code>ajo-kit</code>.
    </p>

    <H2 id="sessions">Sessions and cookies</H2>
    <p>
      A sign-in action checks the password, creates a session and writes its cookie. <code>session.create()</code> returns
      the plaintext credential for the cookie; the database stores only its SHA-256 hash.
    </p>
    <Code lang="ts" title="src/login/handler.ts" code={`import { Denied, Failure, ip, type Request, type Response } from 'ajo-kit'
import { cookie, limit, password, session } from 'ajo-kit-auth'
import { email, maxLength, object, parse, pipe, string, toLowerCase, trim } from 'ajo-kit/validate'
import { db } from '../database'

const Login = object({
  email: pipe(string(), trim(), toLowerCase(), email(), maxLength(254)),
  password: pipe(string(), maxLength(128)),
})

// Verifying against a real hash when no account matches keeps the timing uniform.
const dummy = await password.hash('not-a-real-password')

export const actions = {
  default: async (req: Request, res: Response) => {
    const input = parse(Login, req.body)
    const key = \`login:\${ip(req)}:\${input.email}\`
    if (!limit.hit(key)) throw new Failure(429, 'Too many attempts. Try again in a minute.')

    const user = await db().selectFrom('users').select(['id', 'password'])
      .where('email', '=', input.email).executeTakeFirst()
    const valid = await password.verify(input.password, user?.password ?? dummy)
    if (!user?.password || !valid) throw new Denied('Email or password is incorrect')

    limit.clear(key)
    const id = await session.create(user.id, false, ip(req), req.headers['user-agent'])
    cookie.write(res, id)
    return { redirect: '/notes' }
  },
}`} />
    <p>
      To sign out, pass the value from <code>cookie.read(req)</code> to <code>session.remove()</code> and call{' '}
      <code>cookie.clear(res)</code>. A session ends at an idle timeout as well as at its absolute lifetime, and over
      HTTPS the cookie is named <code>__Host-session</code>, so a sibling subdomain cannot shadow it.{' '}
      <code>cookie.read()</code> rejects a header that carries the session cookie twice.
    </p>
    <p>
      After <code>wares.session()</code>, <code>req.user</code> holds the account with its role names and merged{' '}
      <code>abilities</code>, and <code>req.session</code> holds the stored (hashed) session id. The user is loaded fresh
      from the database on every request, so a removed role takes effect on the next one.
    </p>

    <H2 id="csrf">CSRF protection</H2>
    <p><code>wares.csrf</code> decides per request:</p>
    <ul>
      <li>Requests authenticated by a bearer token pass. So do <code>GET</code>, <code>HEAD</code> and <code>OPTIONS</code>.</li>
      <li>Unauthenticated requests under <code>/api/*</code> pass.</li>
      <li>
        Every other request, including route actions such as sign-in and registration forms, needs proof or fails with
        403 <code>Invalid CSRF token</code>.
      </li>
    </ul>
    <p>
      The proof is the browser’s own: the <code>Origin</code> header must be exactly the current request origin. When
      it is present it decides alone; <code>Referer</code> is consulted only when <code>Origin</code> is absent. A request
      with neither header is refused, and <code>Origin: null</code> never matches. Browsers send <code>Origin</code> with
      form posts and <code>fetch</code> calls, so forms and <code>action()</code> calls from your own pages pass without
      extra code.
    </p>
    <p>
      On a managed App with several origins, proof must match the origin of the current request. A form on one alias does
      not authorize a request to another alias of the same App.
    </p>

    <H2 id="guards">Guards</H2>
    <p>
      Guards are middleware for <code>wares.ts</code> files, or functions you call inside loaders, actions and API
      handlers. Failures throw Kit errors: <code>Denied</code> is a 401 and <code>Forbidden</code> a 403. Two functions
      check authority, and the difference matters once tokens and teams appear:
    </p>
    <ul>
      <li>
        <code>authorize(req, ...abilities)</code> is the global check: the account’s roles, and the token’s abilities when
        a bearer token authenticated the request. Without abilities it checks only that someone is signed in.
      </li>
      <li>
        <code>admit(req, subject, ...abilities)</code> checks one subject: global abilities plus the user’s team grants
        for that subject. A scoped token passes only for its own subject.
      </li>
    </ul>
    <p>
      A branch-level <code>wares.ts</code> protects every route beneath it with <code>protect()</code>, and loaders still
      call <code>authorize(req)</code> so their data never depends on the redirect alone.
    </p>
    <Code lang="ts" title="src/notes/wares.ts" code={`import { protect } from 'ajo-kit-auth'

export default [protect('/login')]`} />
    <Code lang="ts" title="src/notes/handler.ts" code={`import type { Request } from 'ajo-kit'
import { authorize } from 'ajo-kit-auth'
import { db } from '../database'

export async function page(req: Request) {
  authorize(req)
  const notes = await db().selectFrom('notes').select(['id', 'text'])
    .where('user', '=', req.user!.id).execute()
  return { notes }
}`} />

    <H2 id="tokens">Bearer tokens</H2>
    <p>
      API tokens let scripts and other programs call <code>/api/*</code> routes with an <code>Authorization: Bearer</code>{' '}
      header. On those routes an explicit bearer token takes precedence over a session cookie; when the token is invalid,
      the request stays unauthenticated and the cookie is not consulted. Route actions always use cookie sessions.
    </p>
    <Code lang="ts" title="src/settings/handler.ts" code={`import type { Request } from 'ajo-kit'
import { authorize, token } from 'ajo-kit-auth'

export const actions = {
  token: async (req: Request) => {
    authorize(req)
    const plain = await token.create(req.user!.id, 'Import script', ['notes:write'], {
      subject: 'notebook:42',
      ttl: 30 * 24 * 60 * 60 * 1000,
    })
    return { token: plain } // Shown once; only its hash is stored.
  },
}`} />
    <Code lang="ts" title="src/notebooks/[id]/handler.ts" code={`import type { Request, Response } from 'ajo-kit'
import { send } from 'ajo-kit/server'
import { admit } from 'ajo-kit-auth'

// POST /api/notebooks/:id
export default {
  async post(req: Request, res: Response) {
    await admit(req, \`notebook:\${req.params.id}\`, 'notes:write')
    // Store the imported note…
    send(res, 201, { ok: true })
  },
}`} />
    <ul>
      <li>
        <strong>Abilities.</strong> <code>*</code> grants everything, <code>notes:*</code> every ability of the{' '}
        <code>notes</code> resource, and anything else matches exactly. Prefer narrow grants such as{' '}
        <code>notes:write</code>.
      </li>
      <li>
        <strong>Subjects.</strong> Exact, opaque strings your application defines, with no wildcard or prefix matching. A
        scoped token can never satisfy <code>authorize()</code> with abilities; use <code>admit()</code>.
      </li>
      <li>
        <strong>Every request</strong> checks the account’s current authority as well as the token’s abilities, so
        issuing a token never freezes authority the account later loses.
      </li>
    </ul>
    <Note kind="caution" title="Delegation">
      <p>
        Issuing is a trusted server operation. A route that mints a token on behalf of a bearer must restrict the new token
        to the parent’s subject, abilities and remaining lifetime, and must never let a scoped token mint a global one.
        Authentication alone does not filter data: your queries decide which rows a user or token can see.
      </p>
    </Note>

    <H2 id="teams">Roles and teams</H2>
    <p>
      Global authority comes from roles assigned in <code>members</code>. Teams are subject-scoped authorization groups,
      not tenants: they have no settings, request context, resource ownership or data isolation. A teammate holds a role
      from the same <code>roles</code> catalog. A claim records that a team holds a subject, an opaque string your
      application defines. Global grants apply everywhere; on top, for one subject, a user gains the abilities of every
      role they hold in every team that claims it.
    </p>
    <Code lang="ts" code={`import { admit, team } from 'ajo-kit-auth'

const id = await team.create('Field notes')
await team.join(id, userId, editorRoleId) // a roles.id; joining again changes the role
await team.claim(id, 'notebook:42')       // idempotent

// Later, in a handler for that notebook:
await admit(req, 'notebook:42', 'notes:write')`} />
    <p>
      <code>team.remove(id)</code> revokes the team’s pending invitations before deleting it.
    </p>

    <H2 id="invitations">Invitations</H2>
    <Code lang="ts" code={`import { invite, password } from 'ajo-kit-auth'

const plain = await invite.create({ role: 'editor', team: teamId, email: 'ana@example.com', inviter: userId })
// Send a link that carries plain; it is returned only once.

const pending = await invite.get(plain) // { role, name, email, team, user } or null
const account = await invite.accept(plain, { passwordHash: await password.hash(newPassword) })`} />
    <p>
      An invitation names a role, and optionally a team, and <code>accept()</code> creates the account atomically. An{' '}
      <code>email</code> binds acceptance to that address; only then, with a password, is the new account marked
      verified. Without one, the person accepting supplies the address.
    </p>

    <H2 id="passkeys">Passkeys</H2>
    <p>
      The package implements WebAuthn itself for <code>attestation: 'none'</code>, the format mainstream passkey providers
      emit. A passkey replaces exactly one step, proving the person is who they claim; the caller then creates a session
      as it would after <code>password.verify</code>.
    </p>
    <Code lang="ts" title="src/passkeys/handler.ts" code={`import { Denied, ip, type Request, type Response } from 'ajo-kit'
import { authorize, cookie, passkey, session } from 'ajo-kit-auth'

// Once, at startup. Never derived from request headers.
passkey.configure({ rpId: 'example.com', origins: ['https://example.com'] })

export const actions = {
  // Registration: a signed-in person adds a passkey in two requests.
  options: async (req: Request) => {
    authorize(req)
    return passkey.registration({ id: req.user!.id, name: req.user!.email })
  },
  register: async (req: Request) => {
    authorize(req)
    return { id: await passkey.register(req.user!.id, req.body) }
  },

  // Authentication: ask for a challenge, then answer it.
  challenge: async () => passkey.authentication(),
  signin: async (req: Request, res: Response) => {
    const user = await passkey.authenticate(req.body).catch(() => null)
    if (user === null) throw new Denied('Passkey sign-in failed')
    cookie.write(res, await session.create(user, false, ip(req), req.headers['user-agent']))
    return { redirect: '/notes' }
  },
}`} />
    <p>
      The options carry base64url strings. Browser code converts them for <code>navigator.credentials.create()</code> or{' '}
      <code>get()</code> and posts back base64url fields: <code>id</code>, <code>clientDataJSON</code>,{' '}
      <code>attestationObject</code> and optional <code>transports</code> for registration; <code>id</code>,{' '}
      <code>clientDataJSON</code>, <code>authenticatorData</code>, <code>signature</code> and <code>userHandle</code> for
      authentication. Registration requires a discoverable credential, so authentication sends an empty{' '}
      <code>allowCredentials</code> list and the credential names its own account.
    </p>
    <ul>
      <li>
        Both ceremonies require user verification, such as a PIN, a biometric or a device unlock. A key that proves only
        presence never signs in; its owner enrolls one that can verify.
      </li>
      <li>
        Client data must come from one of the configured <code>origins</code> exactly, and challenges are single-use.
      </li>
      <li>
        Failed ceremonies throw <code>passkey.Malformed</code>. Treat every failure the same way, as the example does.
      </li>
    </ul>
    <Note kind="caution" title="The relying party id is permanent">
      <p>
        Credentials are bound to <code>rpId</code> for life and there is no migration. Passkeys registered against{' '}
        <code>localhost</code> through a tunnel will not be offered when the same App is later served at a real name.
        Register the durable name from the start, and in production use the apex (<code>example.com</code>, not{' '}
        <code>app.example.com</code>): any subdomain can assert against the apex, but not the reverse.
      </p>
    </Note>

    <H2 id="limits">Rate limits and confirmation</H2>
    <p>
      <code>limit.hit(key)</code> records one attempt and returns <code>false</code> once the key has spent its attempts
      in the window, as the sign-in example shows; <code>limit.clear(key)</code> resets it after a success.{' '}
      <code>confirm</code> records that the current credential re-entered its password: call{' '}
      <code>confirm.stamp(req)</code> after checking it, and put the <code>confirmed()</code> guard in front of a
      sensitive operation. Your application provides the <code>/confirm</code> page it redirects to.
    </p>
    <Note kind="caution" title="Process-local state">
      <p>
        Rate limit counters and confirmation stamps live in process memory. They reset on restart and are not shared
        between processes; a multi-process deployment needs a shared limiter.
      </p>
    </Note>

    <H2 id="recovery">Password reset and email verification</H2>
    <p>
      <code>reset.create(user)</code> returns a plaintext token for the email. <code>reset.validate(token)</code> is a
      read-only preview for the page that shows the form, and <code>reset.consume(token, passwordHash)</code> is the
      atomic boundary: it changes the password and revokes the user’s sessions and API tokens.
    </p>
    <Code lang="ts" title="src/reset/[token]/handler.ts" code={`import { Missing, type Request } from 'ajo-kit'
import { password, reset } from 'ajo-kit-auth'
import { minLength, object, parse, pipe, string } from 'ajo-kit/validate'

const Change = object({ password: pipe(string(), minLength(12)) })

export async function page(req: Request) {
  return { valid: (await reset.validate(req.params.token)) !== null }
}

export const actions = {
  default: async (req: Request) => {
    const input = parse(Change, req.body)
    const user = await reset.consume(req.params.token, await password.hash(input.password))
    if (user === null) throw new Missing('This link has expired')
    return { redirect: '/login' }
  },
}`} />
    <p>
      <code>verify.url(user, email, base)</code> builds a signed link bound to the address it was minted for, and{' '}
      <code>verify.validate(signature)</code> marks the account verified.
    </p>
    <Code lang="ts" code={`import { origin } from 'ajo-kit'
import { verify } from 'ajo-kit-auth'
import { deliver } from 'ajo-kit-mail'

// Inside an action, after authorize(req):
const { id, email } = req.user!
const outcome = await deliver({
  to: email,
  kind: 'verify',
  subject: 'Verify your email',
  text: \`Confirm this address: \${verify.url(id, email, origin(req))}\`,
})
if (!outcome.ok) throw outcome.error`} />

    <H2 id="types">Typing req.user</H2>
    <p>
      To type the extra fields on <code>req.user</code>, augment Kit’s <code>User</code> interface with the package’s
      selected user row:
    </p>
    <Code lang="ts" title="src/user.d.ts" code={`import type { User as Account } from 'ajo-kit-auth'

declare module 'ajo-kit' {
  interface User extends Pick<Account, 'name' | 'email' | 'verified'> {}
}`} />

    <Cards items={[
      ['/docs/packages/mail', 'Mail', 'Deliver verification and reset links with validated messages.'],
      ['/docs/kit/api', 'API routes and middleware', 'Where wares.ts files and /api handlers fit.'],
      ['/docs/kit/database', 'Database', 'Migrations, seeds and the SQLite file on disk.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo-kit/blob/main/packages/ajo-kit-auth/README.md" />
  </>
)
