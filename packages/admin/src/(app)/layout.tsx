// The shell: one glass topbar over every authenticated screen. Three client
// behaviors live here and nowhere else — the theme cycle, the freshness chip,
// and sign-out — and none of them may use a clove or an anchored surface: the
// budget bans both, so each is its own small generator over what the platform
// gives away free.

import type { Stateful } from 'ajo'
import type { LayoutArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import Button from 'ajo-ui-playa/button'
import Chip from 'ajo-ui-playa/chip'
import type { Shell } from './handler'

const Shell: Stateful<LayoutArgs<Shell>> = function* (args) {

	const signout = action<{ redirect?: string }>('signout')

	for (args of this) yield (
		<>
			<header class="sticky top-0 z-30 border-b bg-card/60 backdrop-blur-md">
				<div class="mx-auto flex h-14 max-w-6xl items-center gap-3 px-6">
					<div class="flex items-center gap-2.5">
						<span class="size-2.5 rounded-sm bg-primary" aria-hidden="true" />
						<span class="text-sm font-semibold tracking-tight">ajo-server</span>
					</div>
					<nav class="flex items-center gap-1" aria-label="Sections">
						<a
							href="/"
							aria-current="page"
							class="flex h-9 items-center gap-2 rounded-md bg-accent px-3 text-sm font-medium text-accent-foreground"
						>
							<span class="i-lucide-server size-4" aria-hidden="true" />
							Host
						</a>
					</nav>
					<div class="flex-1" />
					<Fresh beat={args.data?.beat} step={args.data?.step} />
					<div class="h-5 w-px bg-border" aria-hidden="true" />
					<Theme />
					{args.data?.user && (
						<span class="flex h-9 items-center gap-2 rounded-md bg-accent px-3 text-sm font-medium">
							<span class="i-lucide-user size-4" aria-hidden="true" />
							{args.data.user.name}
							{args.data.user.role && (
								<span class="text-xs font-semibold uppercase tracking-wide text-muted-foreground">
									{args.data.user.role}
								</span>
							)}
						</span>
					)}
					<form set:onsubmit={signout.submit} class="inline">
						<Button type="submit" variant="ghost" size="icon" aria-label="Sign out" disabled={signout.loading}>
							<span class="i-lucide-log-out size-4" aria-hidden="true" />
						</Button>
					</form>
				</div>
			</header>
			{args.children}
		</>
	)
}

export default Shell

// live | stale, decided client-side: a fresh beat means a push landed, and a
// beat that has not moved for 2.5 ticks means the stream is not delivering —
// whatever the socket believes. The values on screen are the last known ones
// either way; the chip is the health of the stream, which is why no screen
// has a refresh button.
const Fresh: Stateful<{ beat?: number; step?: number }> = function* ({ beat, step }) {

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
			<Chip variant={live ? 'success' : 'warning'}>
				<span class={`size-1.5 rounded-full bg-current ${live ? 'animate-pulse' : ''}`} aria-hidden="true" />
				{live ? 'live' : 'stale'}
				<span class="tabular-nums">{age}s</span>
			</Chip>
		)
	}
}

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
