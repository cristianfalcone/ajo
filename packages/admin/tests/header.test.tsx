// Every admin page names itself once: one h1, its title, from the shared page header.

import { render } from 'ajo/html'
import { expect, test } from 'vitest'
import Settings from '../src/(app)/apps/[name]/settings/layout'
import Config from '../src/(app)/config/page'
import People from '../src/(app)/people/page'
import Claim from '../src/(public)/claim/[token]/page'
import Login from '../src/(public)/login/page'

const titles = (html: string) => [...html.matchAll(/<h1[^>]*>([^<]*)<\/h1>/g)].map(([, title]) => title)

// The overview, the App page and the account sections assert theirs beside
// the rest of their screens (screen, detail and profile-screen tests).
test('each page has exactly one h1, its title', () => {
	const pages: [string, string][] = [
		[render(<Settings params={{ name: 'notes' }} loading={false} data={{ name: 'notes', path: '/apps/notes/settings/domains' }}>PAGE</Settings>), 'Settings'],
		[render(<Settings params={{ name: 'notes' }} loading>PAGE</Settings>), 'Settings'],
		[render(<Config params={{}} loading={false} data={{ panel: [], mounts: [], mail: { label: 'unconfigured' } }} />), 'Server settings'],
		[render(<People params={{}} loading={false} data={{ accounts: [], invitations: [], teams: [] }} />), 'People'],
		[render(<Login />), 'Sign in'],
		[render(<Claim params={{ token: 'x' }} loading={false} data={{ invite: { role: 'developer', name: '' } }} />), 'Claim your invitation'],
		[render(<Claim params={{ token: 'x' }} loading={false} data={{ invite: null }} />), 'Invitation not available'],
	]
	for (const [html, title] of pages) expect(titles(html)).toEqual([title])
})
