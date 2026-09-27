import { Cards, Code, H2, Note, Source, Steps, Table } from '../../ui'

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
      passkeys later.
    </p>

    <H2 id="install">Install</H2>
    <Code lang="sh" code={`pnpm add ajo-kit-auth@0.6.1`} />
    <p>
      The package needs <code>ajo-kit</code> <code>^0.3.2</code> as a peer dependency and Node 22.18 or newer for development.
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

    <H2 id="exports">Main exports</H2>
    <p>Everything is exported from the package root. Most exports are namespaces of related functions.</p>
    <Table
      head={['Export', 'Contents']}
      rows={[
        [<code>wares</code>, <><code>session()</code> and <code>csrf</code> middleware.</>],
        [<code>session</code>, <><code>create</code>, <code>validate</code>, <code>remove</code>, <code>prune</code></>],
        [<code>cookie</code>, <><code>read</code>, <code>write</code>, <code>clear</code></>],
        ['Guards', <><code>authorize</code>, <code>admit</code>, <code>ability</code>, <code>protect</code>, <code>guest</code>, <code>confirmed</code>, <code>when</code>, <code>redirect</code></>],
        [<code>password</code>, <>Argon2id <code>hash</code> and <code>verify</code>.</>],
        [<code>token</code>, <><code>create</code>, <code>validate</code>, <code>list</code>, <code>revoke</code>, <code>purge</code></>],
        [<code>account</code>, <><code>grants</code>, <code>abilities</code>, <code>scoped</code></>],
        [<code>team</code>, 'Teams, memberships and subject claims.'],
        [<code>invite</code>, <><code>create</code>, <code>get</code>, <code>accept</code>, <code>revoke</code>, <code>list</code></>],
        [<code>passkey</code>, 'WebAuthn registration and authentication.'],
        [<code>limit</code>, 'In-memory rate limiting.'],
        [<code>confirm</code>, 'In-memory recent password confirmation.'],
        [<code>reset</code>, 'Password reset tokens.'],
        [<code>verify</code>, 'Signed email verification links.'],
        [<><code>can</code>, <code>all</code>, <code>merge</code>, <code>compact</code>, <code>intersect</code></>, <>Ability helpers, also exported by <code>ajo-kit-auth/ability</code> for browser code.</>],
      ]}
    />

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
      <code>cookie.clear(res)</code>.
    </p>
    <Table
      head={['Rule', 'Value']}
      rows={[
        ['Absolute lifetime', <>30 days, or 365 days with <code>remember = true</code> (the second argument of <code>create</code>).</>],
        ['Idle timeout', '30 minutes for every session. Remembering changes only the absolute limit.'],
        ['Activity writes', <><code>last</code> is updated at most once every 5 minutes.</>],
        ['Cookie name', <><code>__Host-session</code> when <code>APP_URL</code> starts with <code>https:</code>; <code>session</code> otherwise.</>],
        ['Cookie attributes', <><code>HttpOnly; SameSite=Lax; Path=/</code>, plus <code>Secure</code> for HTTPS, with a matching <code>Max-Age</code>.</>],
      ]}
    />
    <p>
      The <code>__Host-</code> prefix stops sibling subdomains from shadowing the session. Local HTTP development uses the
      plain name because browsers require <code>Secure</code> on <code>__Host-</code> cookies. <code>cookie.read()</code>{' '}
      rejects a header that carries the session cookie twice.
    </p>
    <p>
      <code>session.validate(id, activity = true)</code> removes expired sessions and returns the row or{' '}
      <code>null</code>. The middleware passes <code>activity = false</code> for <code>text/event-stream</code> requests,
      so a live connection does not keep a session awake. When the cookie no longer resolves, the middleware clears it.{' '}
      <code>session.prune()</code> deletes expired rows; expiry does not depend on it.
    </p>
    <p>
      After <code>wares.session()</code>, <code>req.user</code> holds the account’s <code>id</code>, <code>name</code>,{' '}
      <code>email</code> and <code>verified</code> fields with its role names and merged <code>abilities</code>, and{' '}
      <code>req.session</code> holds the stored (hashed) session id. The user is loaded fresh from the database on every
      request.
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
      handlers. Failures throw Kit errors: <code>Denied</code> is a 401 and <code>Forbidden</code> a 403.
    </p>
    <Table
      head={['Guard', 'Kind', 'Behavior']}
      rows={[
        [<code>protect(to = '/login')</code>, 'middleware', <>Requires a user: 401 for guests under <code>/api/*</code>, a redirect to <code>to</code> elsewhere.</>],
        [<code>guest(to = '/dashboard')</code>, 'middleware', 'Redirects signed-in users away from guest-only pages.'],
        [<code>authorize(req, ...abilities)</code>, 'function', <>Global check. 401 without a user. With abilities, 403 for any subject-scoped token, then 403 <code>Missing ability: …</code> when the account or the token lacks one. Without abilities it checks authentication only.</>],
        [<code>ability(...abilities)</code>, 'middleware', <>The middleware form of <code>authorize()</code>.</>],
        [<code>admit(req, subject, ...abilities)</code>, 'async function', <>Subject check. 401 without a user; 403 when a scoped token names another subject. Global abilities count, plus the user’s team grants for that subject; a token must also carry each ability.</>],
        [<code>confirmed()</code>, 'middleware', <>401 without a user or credential. Redirects to <code>/confirm?redirect=…</code> unless the credential was confirmed in the last three minutes.</>],
        [<code>when(condition, middleware, otherwise?)</code>, 'middleware', <>Runs <code>middleware</code> when <code>condition(req, res)</code> is true, else <code>otherwise</code> or <code>next()</code>.</>],
        [<code>redirect(target)</code>, 'middleware', <>302 with <code>Location</code>; AJAX requests get 200 JSON <code>{'{ redirect }'}</code> with <code>Cache-Control: no-store</code>. <code>target</code> may be a function of the request.</>],
      ]}
    />
    <p>
      A branch-level <code>wares.ts</code> protects every route beneath it, and loaders still call{' '}
      <code>authorize(req)</code> so their data never depends on the redirect alone. <code>confirmed()</code> redirects to{' '}
      <code>/confirm</code>; your application provides that page.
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
        <strong>Issuance.</strong> <code>token.create(user, name, abilities, options?)</code> returns the plaintext token
        once. A global token (no <code>subject</code>) is checked against the account’s current global abilities; a scoped
        token against those plus the user’s team grants for its subject. Requests beyond that authority throw.
      </li>
      <li>
        <strong>Abilities.</strong> <code>*</code> grants everything, <code>notes:*</code> every ability of the{' '}
        <code>notes</code> resource, and anything else matches exactly. Prefer narrow grants such as{' '}
        <code>notes:write</code>.
      </li>
      <li>
        <strong>Subjects.</strong> Exact, nonblank, opaque strings with no wildcard, prefix or environment matching. A scoped
        token can never satisfy <code>authorize()</code> with abilities; use <code>admit()</code>.
      </li>
      <li>
        <strong>Lifetimes.</strong> <code>ttl</code> is in milliseconds and defaults to 90 days. Scoped tokens need a finite
        positive TTL of at most 90 days; global tokens also accept <code>ttl: null</code> for no expiry.
      </li>
      <li>
        <strong>Every request</strong> checks the account’s current authority and the token’s abilities, so a removed role,
        membership or claim takes effect on the next request. <code>req.token</code> holds{' '}
        <code>{'{ id, abilities, subject }'}</code>, with <code>subject: null</code> for global tokens.
      </li>
      <li>
        <strong>Management.</strong> <code>token.list(user)</code> returns full ids, names, subjects, abilities and
        usage and expiry metadata, never secrets. <code>token.revoke(user, id)</code> deletes one of the user’s tokens by its
        full id and returns whether it did. <code>token.purge(user)</code> deletes all of them.{' '}
        <code>token.validate(plain)</code> resolves an identity; it is not an authorization check.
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
      Global authority comes from roles assigned in <code>members</code>. <code>account.grants(user)</code> returns each
      role with its abilities, <code>account.abilities(user)</code> merges them, and{' '}
      <code>account.scoped(user, subject)</code> returns only what team membership grants over one subject.
    </p>
    <p>
      Teams are subject-scoped authorization groups, not tenants: they have no settings, request context, resource
      ownership or data isolation. A teammate holds a role from the same <code>roles</code> catalog. A claim records that a
      team holds a subject, an opaque string your application defines. Global grants apply everywhere; on top, for one
      subject, a user gains the abilities of every role they hold in every team that claims it.
    </p>
    <Code lang="ts" code={`import { admit, team } from 'ajo-kit-auth'

const id = await team.create('Field notes')
await team.join(id, userId, editorRoleId) // a roles.id; joining again changes the role
await team.claim(id, 'notebook:42')       // idempotent

// Later, in a handler for that notebook:
await admit(req, 'notebook:42', 'notes:write')`} />
    <p>
      The <code>team</code> namespace also has <code>remove</code>, <code>get</code>, <code>list</code> (with member and
      claim counts), <code>leave</code>, <code>members</code>, <code>release</code>, <code>claims</code> and{' '}
      <code>subjects(user)</code>, which lists every subject a user reaches and suits scoping list views. Removing a team revokes its pending invitations.
    </p>

    <H2 id="invitations">Invitations</H2>
    <Code lang="ts" code={`import { invite, password } from 'ajo-kit-auth'

const plain = await invite.create({ role: 'editor', team: teamId, email: 'ana@example.com', inviter: userId })
// Send a link that carries plain; it is returned only once.

const pending = await invite.get(plain) // { role, name, email, team, user } or null
const account = await invite.accept(plain, { passwordHash: await password.hash(newPassword) })`} />
    <ul>
      <li>
        <code>create()</code> returns an <code>ajoinv_</code> token and stores its SHA-256 hash. Invitations expire after
        seven days unless you pass <code>ttl</code>. Creating fails when the team does not exist.
      </li>
      <li>
        An <code>email</code> binds acceptance to that normalized address and revokes earlier pending invitations for it.
        Without one, the person accepting supplies the address and invitations are not deduplicated.
      </li>
      <li>
        <code>accept()</code> creates the account atomically and returns its id, or <code>null</code> when the invitation
        is not valid or the email is already registered. The role is looked up by name and fails closed when unknown. A team
        invitation adds a teammate; a global one adds a member.
      </li>
      <li>
        The account is marked verified only when the invitation was email-bound and a password hash was supplied. An
        account without credentials can revisit the invitation to finish a passkey ceremony until it gains a password or a
        passkey.
      </li>
      <li>
        <code>list()</code> returns pending invitations with stored ids; <code>revoke(id)</code> takes one of those ids. It
        also closes an accepted invitation whose account has not finished enrolling a credential.
      </li>
    </ul>

    <H2 id="passkeys">Passkeys</H2>
    <p>
      The package implements WebAuthn itself for <code>attestation: 'none'</code>, the format mainstream passkey providers
      emit. It accepts ES256, EdDSA and RS256. A passkey replaces exactly one step, proving the person is who they claim;
      the caller then creates a session as it would after <code>password.verify</code>.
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
        Challenges are single-use database rows that expire after five minutes. Issuing a challenge deletes the expired
        rows, so unanswered ceremonies do not accumulate.
      </li>
      <li>
        Client data must come from one of the configured <code>origins</code> exactly, and not from a cross-origin frame.
      </li>
      <li>
        Both ceremonies require user verification, such as a PIN, a biometric or a device unlock. A registration or
        assertion that proves only presence is refused, so a key that cannot verify its user never signs in; its owner
        enrolls one that can.
      </li>
      <li>
        An account’s first passkey is stored atomically: when two registrations for an account without credentials race,
        the first to finish wins and the other is refused.
      </li>
      <li>
        Backup eligibility cannot change in either direction. The signature counter is recorded but not enforced,
        because synced passkeys report zero.
      </li>
      <li>
        Failed ceremonies throw <code>passkey.Malformed</code>. Treat every failure the same way, as the example does.
      </li>
      <li><code>passkey.list(user)</code> and <code>passkey.remove(user, id)</code> serve a management screen.</li>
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
      <code>limit.hit(key, max = 5, window = 60_000)</code> records one attempt and returns <code>true</code> while the
      key has made at most <code>max</code> attempts in its window; refused attempts count too. Combine keys with{' '}
      <code>hit(a) && hit(b)</code>, and call <code>limit.clear(key)</code> after a success, such as a sign-in. The
      limiter holds at most 10,000 keys: when every stored key is still inside its window, a new key is refused until
      entries expire, while existing keys keep their counts.
    </p>
    <p>
      <code>confirm</code> records that the current credential re-entered its password: call{' '}
      <code>confirm.stamp(req)</code> after checking it, and <code>confirm.check(req)</code> or the{' '}
      <code>confirmed()</code> guard before a sensitive operation. A stamp lasts three minutes and is scoped to the
      current session or bearer token; <code>clear</code>, <code>clearSession</code>, <code>clearToken</code> and{' '}
      <code>clearUser</code> remove stamps when a credential is revoked, the password changes or the account is deleted.
    </p>
    <Note kind="caution" title="Process-local state">
      <p>
        Rate limit counters and confirmation stamps live in process memory. They reset on restart and are not shared
        between processes; a multi-process deployment needs a shared limiter.
      </p>
    </Note>

    <H2 id="recovery">Password reset and email verification</H2>
    <p>
      <code>reset.create(user)</code> returns a plaintext token, replaces the user’s earlier reset tokens and expires in one
      hour. <code>reset.validate(token)</code> is a read-only preview for the page that shows the form.{' '}
      <code>reset.consume(token, passwordHash)</code> is the atomic boundary: it changes the password, revokes the user’s
      sessions, API tokens and other reset tokens, clears confirmation stamps, and returns the user id or{' '}
      <code>null</code>.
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
      <code>verify.url(user, email, base)</code> builds <code>{'{base}'}/verify/{'{signature}'}</code>: an HMAC-SHA256
      signature bound to the normalized email, valid for 24 hours. <code>verify.validate(signature)</code> sets{' '}
      <code>users.verified</code> and returns the user id, or <code>null</code>. A link can be replayed until it expires but
      only ever affirms the address it was minted for; an already verified account succeeds without another write.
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

    <H2 id="types">Types</H2>
    <Code lang="ts" code={`import type { Ability, Auth, User } from 'ajo-kit-auth'`} />
    <p>
      <code>Auth</code> is the schema fragment the migrations create, <code>User</code> is a selected user row, and{' '}
      <code>Ability</code> is a string. To type the extra fields on <code>req.user</code>, augment Kit’s{' '}
      <code>User</code> interface:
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
