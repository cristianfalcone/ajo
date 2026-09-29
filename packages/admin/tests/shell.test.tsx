// Verify navigation, identity rendering and session teardown.

import { render } from 'ajo/html'
import { expect, test } from 'vitest'
import { setup } from './helpers'

// Park the sampler tick beyond the suite: importing the handler starts it,
// and a live tick would make emits unattributable (same rule as live.test).
process.env.AJO_TICK_MS = '3600000'

const db = await setup()
const auth = await import('ajo-kit-auth')
const handler = await import('../src/(app)/handler')
const { default: Shell } = await import('../src/(app)/layout')
const { default: Frame } = await import('../src/layout')

const owner = async () => {
	const existing = await db().selectFrom('users').select('id').where('email', '=', 'shell@example.dev').executeTakeFirst()
	if (existing) return existing.id

	const created = await db()
		.insertInto('users')
		.values({ email: 'shell@example.dev', name: 'Cris', password: null, verified: null })
		.returning('id')
		.executeTakeFirstOrThrow()
	const role = await db().selectFrom('roles').select('id').where('name', '=', 'owner').executeTakeFirstOrThrow()
	await db().insertInto('members').values({ user: created.id, role: role.id }).execute()
	return created.id
}

// The layout loader reads what the session ware already resolved — roles and
// abilities merged onto req.user — and touches no database of its own.
test('the layout loader names the person and the role they are on', async () => {
	const tracked: string[] = []
	const shell = await handler.layout({
		path: '/people',
		track: (topic: string) => tracked.push(topic),
		user: { id: 1, name: 'Cris', email: 'shell@example.dev', roles: ['owner'], abilities: ['*'] },
	} as never)

	expect(shell.user).toEqual({ name: 'Cris', role: 'owner', abilities: ['*'] })
	expect(shell.path).toBe('/people')
	expect(shell.step).toBeGreaterThan(0)
	expect(shell.beat).toBeTypeOf('number')
	// The shell's beat rides the host topic on EVERY screen: without this,
	// a screen whose own topics are quiet freezes the beat and the chip
	// cries stale over a healthy stream.
	expect(tracked).toContain('host')
})

test('a member of nothing gets no role, not a guessed one', async () => {
	const shell = await handler.layout({
		path: '/',
		user: { id: 2, name: '', email: 'roleless@example.dev', roles: [], abilities: [] },
	} as never)

	// The email stands in for an empty name; the role is honestly absent.
	expect(shell.user).toEqual({ name: 'roleless@example.dev', role: undefined, abilities: [] })
})

test('the shell wears the person, the sections, the trail, and the stream health', () => {
	const html = render(
		<Shell
			params={{}}
			loading={false}
			data={{ user: { name: 'Cris', role: 'owner', abilities: ['*'] }, path: '/', beat: 1, step: 5 }}
		>
			SCREEN-CONTENT
		</Shell>,
	)

	// The wordmark left the topbar on review: the sections are the identity.
	expect(html).not.toContain('ajo-server</span>')
	expect(html).toMatch(/href="\/"[^>]*aria-current="page"/)
	expect(html).toContain('>Overview<')
	expect(html).toContain('href="/people"')
	expect(html).toContain('href="/account/tokens"')
	expect(html).not.toContain('href="/domains"')
	expect(html).not.toContain('href="/tokens"')
	expect(html).toContain('href="/account/profile"')
	expect(html).toContain('Cris')
	// The role stays in the payload for whoever needs it, but the topbar wears
	// only the person: the sections already tell an owner from a developer.
	expect(html).not.toContain('>owner<')
	expect(html).toContain('>Live')
	expect(html).toContain('aria-label="Sign out"')
	expect(html).toContain('aria-label="Theme: system"')
	expect(html).toContain('aria-label="Search"')
	// The search's dialog is imported on its first use, not rendered with every page.
	expect(html).not.toContain('data-slot="command-dialog"')
	expect(html).toContain('SCREEN-CONTENT')
	// SSR must not leave a timer running (the freshness ticker is client-only);
	// reaching this line without a hang is half the assertion, the guard in
	// the component is the other half.
})

// Dark mode's first review found the components token-painted and the page
// around them browser-white: nothing applied the background tokens at the
// root. The frame is that paint, and it must wrap every route.
test('the root frame paints the token background under everything', () => {
	const html = render(<Frame params={{}} loading={false}>INNER</Frame>)

	expect(html).toContain('bg-background')
	expect(html).toContain('text-foreground')
	expect(html).toContain('INNER')
})

test('sign-out destroys the session row, not merely the cookie', async () => {
	const user = await owner()
	const plain = await auth.session.create(user, false, '10.0.0.1', 'vitest')

	const written: Record<string, string> = {}
	const sink = { setHeader: (name: string, value: string) => { written[name.toLowerCase()] = String(value) } }
	auth.cookie.write(sink as never, plain)
	const cookie = written['set-cookie'].split(';')[0]

	const cleared: Record<string, string> = {}
	const result = await handler.actions.signout(
		{ headers: { cookie } } as never,
		{ setHeader: (name: string, value: string) => { cleared[name.toLowerCase()] = String(value) } } as never,
	)

	expect(result).toEqual({ redirect: '/login' })
	const rows = await db().selectFrom('sessions').select('id').where('user', '=', user).execute()
	expect(rows).toEqual([])
	expect(cleared['set-cookie']).toBeTruthy()
})

test('token management remains reachable without current App grants', () => {
	const html = render(
		<Shell params={{}} loading={false}
			data={{ user: { name: 'Dev', abilities: [] }, path: '/account/tokens', beat: 1, step: 5 }}>
			TOKENS
		</Shell>,
	)

	expect(html).toMatch(/href="\/account\/tokens"[^>]*aria-current="page"/)
	expect(html).toContain('>Dev<')
	expect(html).not.toContain('href="/people"')
	expect(html).not.toContain('href="/config"')
	expect(html).not.toContain('href="/domains"')
})

test('the trail follows an App into its settings', () => {
	const html = render(
		<Shell params={{}} loading={false}
			data={{ user: { name: 'Cris', abilities: ['*'] }, path: '/apps/notes/settings/domains', beat: 1, step: 5 }}>
			SETTINGS
		</Shell>,
	)
	const trail = html.slice(html.indexOf('data-slot="breadcrumb"'), html.indexOf('</nav>', html.indexOf('data-slot="breadcrumb"')))

	expect(trail).toMatch(/href="\/"[^>]*>Overview</)
	expect(trail).toMatch(/href="\/apps\/notes"[^>]*>notes</)
	expect(trail).toMatch(/aria-current="page"[^>]*>Settings</)
})
