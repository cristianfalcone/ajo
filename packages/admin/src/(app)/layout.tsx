// The shell: one glass topbar over every authenticated screen. Three client
// behaviors live here and nowhere else — the theme cycle, the freshness chip,
// and sign-out — and none of them may use a clove or an anchored surface: the
// budget bans both, so each is its own small generator over what the platform
// gives away free.

import type { Stateful } from 'ajo'
import type { LayoutArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { can } from 'ajo-kit-auth/ability'
import Button from 'ajo-ui-playa/button'
import Chip from 'ajo-ui-playa/chip'
import type { Shell } from './handler'

// What does not correspond does not exist: a section the role cannot enter
// never renders as a disabled item — it simply is not in the list.
const SECTIONS: { href: string; label: string; icon: string; needs?: string }[] = [
	{ href: '/', label: 'Apps', icon: 'i-lucide-box size-4' },
	{ href: '/people', label: 'People', icon: 'i-lucide-users size-4', needs: 'people:manage' },
	{ href: '/config', label: 'Server settings', icon: 'i-lucide-settings size-4', needs: 'config:manage' },
]

const Shell: Stateful<LayoutArgs<Shell>> = function* (args) {

	const signout = action<{ redirect?: string }>('signout')

	// The kit yields one loading frame per navigation, with no data aboard.
	// The shell renders the last known identity straight through it: a topbar
	// that blinks away its sections and its person on every click would be
	// the frame claiming, for a moment, that nobody is signed in — and the
	// person did not go anywhere.
	let known = args.data

	for (args of this) {
		if (args.data) known = args.data
		const data = args.data ?? known

		yield (
		<>
			<header class="sticky top-0 z-30 border-b bg-card/60 backdrop-blur-md">
				{/* Wraps on narrow screens instead of overflowing: a topbar wider
				    than the viewport is how the phone got its white strip. Desktop
				    keeps the single 14-high row. The container classes are the
				    same mx-auto max-w-6xl px-6 every <main> uses — one string,
				    so header and content edges cannot drift apart. */}
				<div class="mx-auto flex min-h-14 max-w-6xl flex-wrap items-center gap-x-3 gap-y-1 px-6 py-1.5 sm:flex-nowrap sm:py-0">
				<nav class="flex flex-wrap items-center gap-1" aria-label="Sections">
						{SECTIONS
							.filter(section => !section.needs || can(data?.user?.abilities ?? [], section.needs))
							.map(section => {
								// The client's own location wins: it already points at the
								// target the moment a link is clicked, while data.path only
								// catches up when the payload lands — the lag the review saw.
								// SSR has no location and uses the loader's truth.
								const here = globalThis.location?.pathname ?? data?.path ?? '/'
								const active = here === section.href || section.href === '/' && here.startsWith('/apps/')
								return (
									<a
										key={section.href}
										href={section.href}
										aria-current={active ? 'page' : undefined}
										class={`flex h-9 items-center gap-2 rounded-md px-3 text-sm font-medium ${active ? 'bg-accent text-accent-foreground' : 'text-muted-foreground hover:bg-accent hover:text-accent-foreground'}`}
									>
										<span class={section.icon} aria-hidden="true" />
										{section.label}
									</a>
								)
							})}
					</nav>
					<div class="flex-1" />
					{/* One cluster, same gap-1 rhythm as the section nav: the
					    container's own gap only separates the major groups. */}
					<div class="flex min-w-0 flex-wrap items-center gap-1">
						<Fresh beat={data?.beat} step={data?.step} />
						<div class="mx-1 hidden h-5 w-px bg-border sm:block" aria-hidden="true" />
						<Theme />
						{data?.user && (
							<a href="/account/profile" aria-current={(globalThis.location?.pathname ?? data.path).startsWith('/account/') ? 'page' : undefined} class="flex h-9 min-w-0 items-center gap-2 rounded-md px-3 text-sm font-medium text-muted-foreground hover:bg-accent hover:text-accent-foreground">
								<span class="i-lucide-user size-4 flex-none" aria-hidden="true" />
								<span class="max-w-28 truncate sm:max-w-none">{data.user.name}</span>
							</a>
						)}
						<form set:onsubmit={signout.submit} class="inline">
							<Button type="submit" variant="ghost" size="icon" aria-label="Sign out" disabled={signout.loading}>
								<span class="i-lucide-log-out size-4" aria-hidden="true" />
							</Button>
						</form>
					</div>
				</div>
			</header>
			{args.children}
		</>
		)
	}
}

export default Shell

// live | stale, decided client-side: a fresh beat means a push landed, and a
// beat that has not moved for 2.5 ticks means the stream is not delivering —
// whatever the socket believes. The values on screen are the last known ones
// either way; the chip is the health of the stream, which is why no screen
// has a refresh button.
const Fresh: Stateful<{ beat?: number; step?: number }> = function* ({ beat, step }) {

	// (attrs below) The generator's host element is a block div: left alone it
	// grows a text line box taller than the chip and the chip rides high in
	// the row. A flex host hugs the chip and centers clean.

	let seen = beat
	let landed = Date.now()

	// The timer only exists in a browser: an SSR render iterates this
	// generator once and must leave nothing running behind.
	if (globalThis.document) {
		const timer = setInterval(() => this.next(), 1_000)
		this.signal.addEventListener('abort', () => clearInterval(timer))
	}

	for ({ beat, step } of this) {
		if (beat !== seen) {
			seen = beat
			landed = Date.now()
		}

		const age = Math.max(0, Math.round((Date.now() - landed) / 1000))
		const live = age <= (step ?? 5) * 2.5

		yield (
			<Chip variant={live ? 'success' : 'warning'} title={`Updated ${age}s ago`}>
				<span class={`size-1.5 rounded-full bg-current ${live ? 'animate-pulse' : ''}`} aria-hidden="true" />
				{live ? 'Live' : 'Connection delayed'}
			</Chip>
		)
	}
}

Fresh.attrs = { class: 'flex items-center' }

// system → light → dark, the same rule the pre-paint script in index.html
// applies before first paint. No clove: one key, one class, one listener-free
// cycle.
const Theme: Stateful = function* () {

	let mode = globalThis.localStorage?.getItem('theme.v1') ?? 'system'

	const apply = () => {
		document.documentElement.classList.toggle(
			'dark',
			mode === 'dark' || (mode !== 'light' && matchMedia('(prefers-color-scheme: dark)').matches),
		)
	}

	const cycle = () => {
		mode = mode === 'system' ? 'light' : mode === 'light' ? 'dark' : 'system'
		localStorage.setItem('theme.v1', mode)
		apply()
		this.next()
	}

	while (true) yield (
		<Button type="button" variant="ghost" size="icon" aria-label="Theme" set:onclick={cycle}>
			<span
				class={mode === 'system' ? 'i-lucide-monitor size-4' : mode === 'light' ? 'i-lucide-sun size-4' : 'i-lucide-moon size-4'}
				aria-hidden="true"
			/>
		</Button>
	)
}
