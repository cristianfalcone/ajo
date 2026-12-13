import { Cards, Code, H2, Note, Source, Steps } from '../../../../docs/ui'

export default () => (
  <>
    <p>
      <code>ajo-kit-auth</code> gives your Kit app production-ready auth stored right in your own SQLite database:
      cookie sessions, automatic CSRF protection, route guards, scoped API tokens, teams, invitations, passkeys,
      password resets, and email verification.
    </p>
    <p>
      Nothing runs magically behind your back. Every feature is a plain function you call when you want it, so you can
      start with basic email/password sessions today and turn on passkeys, teams, or API tokens later.
    </p>

    <H2 id="install">Install</H2>
    <Code lang="sh" code={`pnpm add ajo-kit-auth@0.7.1`} />
    <p>
      Requires <code>ajo-kit</code> <code>^0.5.0</code> and Node 22.18+ for local dev. Because password hashing uses{' '}
      <code>argon2</code>, approve its native build script in <code>pnpm-workspace.yaml</code>:
    </p>
    <Code lang="text" title="pnpm-workspace.yaml" code={`allowBuilds:
  argon2: true
  better-sqlite3: true
  esbuild: true`} />
    <p>
      The package is server-only, so Kit blocks browser imports automatically. Need to check user permissions in browser
      UI? Import from <code>ajo-kit-auth/ability</code> instead.
    </p>

    <H2 id="setup">5-step setup</H2>
    <Steps>
      <li>
        <p>
          <strong>Extend your database type.</strong> Add <code>Auth</code> to <code>src/database.ts</code> so Kysely
          knows about the auth tables (see <a href="/technology/kit/database">Database</a>):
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
          <strong>Register session and CSRF middleware.</strong> Add both to your root <code>src/wares.ts</code>.{' '}
          <code>wares.session()</code> loads <code>req.user</code>; <code>wares.csrf</code> blocks cross-site cookie
          forgeries automatically:
        </p>
        <Code lang="ts" title="src/wares.ts" code={`import type { Middleware } from 'ajo-kit'
import { wares } from 'ajo-kit-auth'

export default [wares.session(), wares.csrf] satisfies Middleware[]`} />
      </li>
      <li>
        <p>
          <strong>Run migrations.</strong> Kit automatically discovers <code>ajo-kit-auth</code>’s migrations alongside
          your own (<a href="/technology/kit/database#sources">sources</a>):
        </p>
        <Code lang="sh" code={`pnpm kit migrate up`} />
      </li>
      <li>
        <p>
          <strong>Seed your roles.</strong> <code>ajo-kit-auth</code> reads abilities from the <code>roles</code> table
          but leaves role names up to you:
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
          <strong>Set <code>APP_SECRET</code>.</strong> Used to sign verification links. Dev works with a built-in
          placeholder; production requires a real random secret of 32+ characters (and an exact <code>APP_URL</code>):
        </p>
        <Code lang="text" title=".env" code={`APP_URL=http://localhost:5173
APP_SECRET=<32+ random characters from your secret manager>`} />
      </li>
    </Steps>
    <p>
      On hosts with managed custom domains, <code>APP_URL</code> must be one of the listed HTTPS origins, and form
      checks use <code>requestOrigin(req)</code> from <code>ajo-kit</code>.
    </p>

    <H2 id="sessions">Sign in, sessions, and cookies</H2>
    <p>
      Here is a complete, timing-safe sign-in action with rate limiting. <code>session.create()</code> returns the
      plaintext cookie value once while storing only its SHA-256 hash in SQLite:
    </p>
    <Code lang="ts" title="src/login/handler.ts" code={`import { Denied, Failure, ip, type Request, type Response } from 'ajo-kit'
import { cookie, limit, password, session } from 'ajo-kit-auth'
import { email, maxLength, object, parse, pipe, string, toLowerCase, trim } from 'ajo-kit/validate'
import { db } from '../database'

const Login = object({
  email: pipe(string(), trim(), toLowerCase(), email(), maxLength(254)),
  password: pipe(string(), maxLength(128)),
})

// Verifying against a real hash when no account matches keeps timing uniform.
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
    <ul>
      <li><strong>Signing out:</strong> pass <code>cookie.read(req)</code> to <code>session.remove()</code> and call <code>cookie.clear(res)</code>.</li>
      <li><strong>Cookie hardening:</strong> sessions expire on idle and absolute limits, use <code>__Host-session</code> over HTTPS to block subdomain shadowing, and <code>cookie.read()</code> rejects any header that carries the session cookie twice.</li>
      <li><strong>Fresh on every request:</strong> after <code>wares.session()</code>, <code>req.user</code> has the live user, role names, and merged <code>abilities</code> (so revoked roles take effect immediately), and <code>req.session</code> holds the stored (hashed) session id.</li>
    </ul>

    <H2 id="csrf">Automatic CSRF protection</H2>
    <p>
      No hidden CSRF tokens needed. <code>wares.csrf</code> uses the browser’s own <code>Origin</code> header (falling
      back to <code>Referer</code> only when <code>Origin</code> is absent):
    </p>
    <ul>
      <li><strong>Allowed without check:</strong> <code>GET</code>, <code>HEAD</code>, <code>OPTIONS</code>, bearer-token requests, and unauthenticated <code>/api/*</code> requests.</li>
      <li><strong>Checked strictly:</strong> every other request (including login and signup actions) must match the current request origin exactly or fail with <code>403 Invalid CSRF token</code>. Missing headers and <code>Origin: null</code> are always refused.</li>
      <li><strong>Multiple origins:</strong> a form on one custom domain cannot post to another alias of the same app.</li>
    </ul>

    <H2 id="guards">Protecting routes with guards</H2>
    <p>
      Use <code>protect('/login')</code> in <code>wares.ts</code> to redirect logged-out visitors, and call{' '}
      <code>authorize()</code> or <code>admit()</code> inside loaders and actions (throwing <code>Denied</code> 401 or{' '}
      <code>Forbidden</code> 403):
    </p>
    <ul>
      <li><strong><code>authorize(req, ...abilities)</code>:</strong> checks global roles (or bearer token abilities). Call with no abilities to just require a signed-in user.</li>
      <li><strong><code>admit(req, subject, ...abilities)</code>:</strong> checks one specific subject (like <code>'notebook:42'</code>), combining global roles with team grants. Scoped tokens only pass for their own subject.</li>
    </ul>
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

    <H2 id="tokens">API bearer tokens</H2>
    <p>
      Mint scoped API tokens for scripts or CI hitting <code>/api/*</code> with <code>Authorization: Bearer</code>{' '}
      (explicit bearer tokens take precedence over cookies; route actions always use cookies):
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
      <li><strong>Abilities:</strong> <code>*</code> grants all, <code>notes:*</code> grants all note actions, and everything else matches literally (prefer narrow grants like <code>notes:write</code>).</li>
      <li><strong>Subjects:</strong> exact opaque strings with no wildcards. A scoped token never passes <code>authorize()</code> with abilities; always check with <code>admit()</code>.</li>
      <li><strong>Live revocation:</strong> every request checks both the token and the account’s current roles, so removing a user’s access cuts off their tokens too.</li>
    </ul>
    <Note kind="caution" title="Minting tokens safely">
      <p>
        Never let a scoped bearer token mint a broader or longer-lived token, and remember that auth alone does not
        filter database rows: always scope your SQL queries to the authorized user or subject.
      </p>
    </Note>

    <H2 id="teams">Roles, teams, and invitations</H2>
    <p>
      Teams are lightweight authorization groups that claim specific subjects (not full multi-tenant workspaces). A
      member gets the combined abilities of their global roles plus any role they hold in teams claiming that subject:
    </p>
    <Code lang="ts" code={`import { admit, team } from 'ajo-kit-auth'

const id = await team.create('Field notes')
await team.join(id, userId, editorRoleId) // roles.id; calling again updates the role
await team.claim(id, 'notebook:42')       // idempotent

// Later, in a handler for that notebook:
await admit(req, 'notebook:42', 'notes:write')`} />
    <p>Deleting a team with <code>team.remove(id)</code> automatically revokes the team’s pending invitations first.</p>

    <H2 id="invitations">Invitations</H2>
    <p>
      Invite teammates with a role and optional team; <code>invite.accept()</code> creates the account atomically
      (binding to <code>email</code> marks the account verified once accepted with a password):
    </p>
    <Code lang="ts" code={`import { invite, password } from 'ajo-kit-auth'

const plain = await invite.create({ role: 'editor', team: teamId, email: 'ana@example.com', inviter: userId })
// Send plain in an invite link; it is only returned once.

const pending = await invite.get(plain) // { role, name, email, team, user } or null
const account = await invite.accept(plain, { passwordHash: await password.hash(newPassword) })`} />

    <H2 id="passkeys">Built-in WebAuthn passkeys</H2>
    <p>
      <code>ajo-kit-auth</code> includes zero-dependency WebAuthn for <code>attestation: 'none'</code> (the standard
      used by mainstream passkey managers). Once verified, create a regular session just like after a password check:
    </p>
    <Code lang="ts" title="src/passkeys/handler.ts" code={`import { Denied, ip, type Request, type Response } from 'ajo-kit'
import { authorize, cookie, passkey, session } from 'ajo-kit-auth'

// Configure once at startup. Never derive from request headers.
passkey.configure({ rpId: 'example.com', origins: ['https://example.com'] })

export const actions = {
  // Registration (signed-in user adds a passkey in 2 steps):
  options: async (req: Request) => {
    authorize(req)
    return passkey.registration({ id: req.user!.id, name: req.user!.email })
  },
  register: async (req: Request) => {
    authorize(req)
    return { id: await passkey.register(req.user!.id, req.body) }
  },

  // Sign-in (ask for challenge, verify response):
  challenge: async () => passkey.authentication(),
  signin: async (req: Request, res: Response) => {
    const user = await passkey.authenticate(req.body).catch(() => null)
    if (user === null) throw new Denied('Passkey sign-in failed')
    cookie.write(res, await session.create(user, false, ip(req), req.headers['user-agent']))
    return { redirect: '/notes' }
  },
}`} />
    <p>
      In the browser, decode the base64url options for <code>navigator.credentials.create()</code> or{' '}
      <code>get()</code> and post back base64url fields: <code>id</code>, <code>clientDataJSON</code>,{' '}
      <code>attestationObject</code> and optional <code>transports</code> for registration; and <code>id</code>,{' '}
      <code>clientDataJSON</code>, <code>authenticatorData</code>, <code>signature</code> and <code>userHandle</code>{' '}
      for sign-in. Because passkeys are discoverable, authentication sends an empty <code>allowCredentials</code> list.
    </p>
    <ul>
      <li><strong>User verification required:</strong> PIN, biometric, or device unlock is mandatory (presence-only keys are refused).</li>
      <li><strong>Strict origin &amp; single-use challenges:</strong> client data must match a configured origin exactly; bad ceremonies throw <code>passkey.Malformed</code>.</li>
    </ul>
    <Note kind="caution" title="Choose rpId once and keep it forever">
      <p>
        Passkeys are permanently bound to <code>rpId</code> with no migration path. In production, use your apex domain
        (<code>example.com</code>, not <code>app.example.com</code>) so any subdomain can verify them later.
      </p>
    </Note>

    <H2 id="limits">Rate limits and password re-confirmation</H2>
    <p>
      Guard sensitive endpoints with <code>limit.hit(key)</code> / <code>limit.clear(key)</code>, or require a fresh
      password check using <code>confirm.stamp(req)</code> and the <code>confirmed()</code> guard (which redirects to
      your <code>/confirm</code> page).
    </p>
    <Note kind="caution" title="In-memory counters">
      <p>
        Rate limiters and confirmation stamps live in process memory and reset on restart. Multi-process setups need a
        shared store.
      </p>
    </Note>

    <H2 id="recovery">Password reset and email verification</H2>
    <p>
      Use <code>reset.create(user)</code> to generate a reset link, <code>reset.validate(token)</code> to check it
      before rendering the form, and <code>reset.consume(token, hash)</code> to update the password and revoke all old
      sessions and API tokens atomically:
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
      For email verification, mint a signed link with <code>verify.url(user, email, base)</code> and validate it with{' '}
      <code>verify.validate(signature)</code>:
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

    <H2 id="types">Adding fields to req.user</H2>
    <p>Augment Kit’s <code>User</code> interface once to get typed extra fields on <code>req.user</code> everywhere:</p>
    <Code lang="ts" title="src/user.d.ts" code={`import type { User as Account } from 'ajo-kit-auth'

declare module 'ajo-kit' {
  interface User extends Pick<Account, 'name' | 'email' | 'verified'> {}
}`} />

    <Cards items={[
      ['/technology/kit/packages/mail', 'Mail', 'Send verification and password-reset emails safely.'],
      ['/technology/kit/api', 'API routes and middleware', 'Wire wares.ts and bearer-token /api handlers.'],
      ['/technology/kit/database', 'Database', 'SQLite queries, migrations, and seeds.'],
    ]} />
    <Source href="https://github.com/cristianfalcone/ajo/blob/main/packages/ajo-kit-auth/README.md" />
  </>
)
