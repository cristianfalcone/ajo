// The shell over every authenticated screen: a sidebar with the sections the
// person may enter (a drawer below md), and a frosted top bar with the trail,
// the command search, the stream's health and the theme. The page below owns
// its <main>. Nothing here anchors a floating layer: the sidebar drawer and
// the search are modal dialogs, so no positioner enters the bundle. The
// search's dialog loads on its first use.

import type { Stateful } from 'ajo'
import type { LayoutArgs } from 'ajo-kit'
import { navigate } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { can } from 'ajo-kit-auth/ability'
import { Breadcrumb, BreadcrumbItem, BreadcrumbLink, BreadcrumbList, BreadcrumbPage, BreadcrumbSeparator } from 'ajo-ui-playa/breadcrumb'
import { Button } from 'ajo-ui-playa/button'
import { Chip } from 'ajo-ui-playa/chip'
import { Kbd } from 'ajo-ui-playa/kbd'
import {
	Sidebar,
	SidebarContent,
	SidebarFooter,
	SidebarGroup,
	SidebarGroupContent,
	SidebarGroupLabel,
	SidebarMenu,
	SidebarMenuButton,
	SidebarMenuItem,
	SidebarProvider,
	SidebarTrigger,
} from 'ajo-ui-playa/sidebar'
import type { Shell } from './handler'

type Link = { href: string; label: string; icon: string; prefix?: string; needs?: string }

// What does not correspond does not exist: a section the role cannot enter
// never renders as a disabled item, it is simply not in the list.
const GROUPS: { label: string; links: Link[] }[] = [
	{ label: 'Host', links: [
		{ href: '/', label: 'Overview', icon: 'i-lucide-activity', prefix: '/apps' },
		{ href: '/people', label: 'People', icon: 'i-lucide-users', needs: 'people:manage' },
		{ href: '/config', label: 'Server settings', icon: 'i-lucide-settings', needs: 'config:manage' },
	] },
	{ label: 'Account', links: [
		{ href: '/account/profile', label: 'Profile', icon: 'i-lucide-circle-user' },
		{ href: '/account/tokens', label: 'Access tokens', icon: 'i-lucide-key-round' },
	] },
]

// The command search's tasks: each one is the page that does it.
const TASKS: Link[] = [
	{ href: '/people', label: 'Invite someone', icon: 'i-lucide-user-plus', needs: 'people:manage' },
	{ href: '/account/tokens', label: 'Create a token', icon: 'i-lucide-key-round' },
]

const current = (path: string, link: Link) => path === link.href || path.startsWith(`${link.prefix ?? link.href}/`)

/** The trail to the current page: its section, then the App and its settings. */
const trail = (path: string): { label: string; href?: string }[] => {
	const app = /^\/apps\/([^/]+)(\/settings)?/.exec(path)
	if (app) return [{ label: 'Overview', href: '/' }, { label: app[1]!, href: app[2] && `/apps/${app[1]}` }, ...app[2] ? [{ label: 'Settings' }] : []]
	const link = GROUPS.flatMap(group => group.links).find(item => current(path, item))
	return [{ label: link?.label ?? 'Overview' }]
}

// A link inside the phone's drawer closes it: the drawer is a native dialog,
// and its close event returns the sidebar state and the focus.
const leave = (event: Event) => (event.currentTarget as Element).closest('dialog')?.close()

const Shell: Stateful<LayoutArgs<Shell>> = function* (args) {

	const signout = action<{ redirect?: string }>('signout')

	// An error frame (a 404 inside the group, a failed load) carries no layout
	// data. The shell keeps the last known identity through it: a sidebar that
	// loses its sections and its person would claim nobody is signed in.
	let known = args.data

	for (args of this) {
		if (args.data) known = args.data
		const data = args.data ?? known
		const abilities = data?.user?.abilities ?? []
		const allowed = (link: Link) => !link.needs || can(abilities, link.needs)
		// The client's location marks the current section the moment a link is
		// clicked; the trail follows the loaded page.
		const here = globalThis.location?.pathname ?? data?.path ?? '/'
		const crumbs = trail(data?.path ?? here)
		const phone = (step: number) => step < crumbs.length - 2 ? 'max-sm:hidden' : undefined

		yield (
			<SidebarProvider class="min-h-dvh">
				{/* Below md the sidebar is a drawer whose host is a div, like the
				    page column beside it: in its own box, the swap (and a phone
				    hydrating the server's desktop markup) never takes over that
				    column, so the page and its state survive the breakpoint. */}
				<div class="contents">
					<Sidebar class="max-md:hidden">
						<SidebarContent class="pt-2">
							<nav aria-label="Sections" class="contents">
								{GROUPS.map(group => (
									<SidebarGroup key={group.label}>
										<SidebarGroupLabel>{group.label}</SidebarGroupLabel>
										<SidebarGroupContent>
											<SidebarMenu>
												{group.links.filter(allowed).map(link => (
													<SidebarMenuItem key={link.href}>
														<SidebarMenuButton as="a" href={link.href} isActive={current(here, link)} set:onclick={leave}>
															<span aria-hidden="true" class={link.icon} />
															<span>{link.label}</span>
														</SidebarMenuButton>
													</SidebarMenuItem>
												))}
											</SidebarMenu>
										</SidebarGroupContent>
									</SidebarGroup>
								))}
							</nav>
						</SidebarContent>
						{data?.user && (
							<SidebarFooter>
								<div class="flex items-center gap-2 ps-2">
									<span aria-hidden="true" class="i-lucide-user size-4 flex-none text-muted-foreground" />
									<span class="min-w-0 flex-1 truncate text-sm font-medium">{data.user.name}</span>
									<form set:onsubmit={signout.submit}>
										<Button type="submit" variant="ghost" size="icon" aria-label="Sign out" disabled={signout.loading}>
											<span aria-hidden="true" class="i-lucide-log-out rtl:-scale-x-100" />
										</Button>
									</form>
								</div>
							</SidebarFooter>
						)}
					</Sidebar>
				</div>
				{/* A block, not a flex column: a page's mx-auto main would shrink to
				    its widest table in a column and scroll the whole page sideways. */}
				<div class="min-w-0 flex-1">
					<header class="sticky top-0 z-30 flex h-14 items-center gap-2 border-b glass-chrome px-4 sm:px-6">
						<SidebarTrigger aria-label="Sections" />
						{/* One line: a phone keeps the last two steps, and a long App
						    name ends in an ellipsis instead of wrapping the bar. */}
						<Breadcrumb class="min-w-0 flex-1">
							<BreadcrumbList class="truncate">
								{crumbs.flatMap((crumb, index) => [
									// A separator goes with the step before it.
									...index > 0 ? [<BreadcrumbSeparator key={`separator-${index}`} class={phone(index - 1)} />] : [],
									<BreadcrumbItem key={crumb.label} class={phone(index)}>
										{crumb.href
											? <BreadcrumbLink href={crumb.href}>{crumb.label}</BreadcrumbLink>
											: <BreadcrumbPage>{crumb.label}</BreadcrumbPage>}
									</BreadcrumbItem>,
								])}
							</BreadcrumbList>
						</Breadcrumb>
						<div class="flex flex-none items-center gap-2">
							<Search links={GROUPS.flatMap(group => group.links).filter(allowed)} tasks={TASKS.filter(allowed)} />
							<Fresh beat={data?.beat} step={data?.step} />
							<Theme />
						</div>
					</header>
					{args.children}
				</div>
			</SidebarProvider>
		)
	}
}

export default Shell

/**
 * Command search over the pages and tasks, from its button or with Ctrl K
 * (Cmd K on a Mac) anywhere. Its dialog is imported the first time it opens.
 */
const Search: Stateful<{ links: Link[]; tasks: Link[] }> = function* (args) {

	let open = false
	let Dialog: typeof import('./search').SearchDialog | undefined
	let loading: Promise<void> | undefined

	const set = (next: boolean) => {
		if (!next || Dialog) return void this.next(() => open = next)
		// A second Ctrl K while the dialog loads waits for the same import.
		loading ??= import('./search').then(
			module => void this.next(() => {
				Dialog = module.SearchDialog
				open = true
			}),
			error => this.throw(error),
		)
	}
	const go = (href: string) => {
		set(false)
		navigate(href)
	}

	if (globalThis.document) document.addEventListener('keydown', event => {
		if (event.key.toLowerCase() !== 'k' || !(event.ctrlKey || event.metaKey) || event.altKey || event.shiftKey) return
		event.preventDefault()
		set(true)
	}, { signal: this.signal })

	for (args of this) yield (
		<>
			<Button variant="outline" class="gap-2 text-muted-foreground max-sm:w-control max-sm:px-0 sm:w-52 sm:justify-start" aria-label="Search" aria-keyshortcuts="Control+K Meta+K" set:onclick={() => set(true)}>
				<span aria-hidden="true" class="i-lucide-search" />
				<span class="max-sm:hidden">Search</span>
				{/* The key hint in the interface face: the data face loads only
				    on pages that show data. */}
				<Kbd class="ms-auto font-sans max-sm:hidden">Ctrl K</Kbd>
			</Button>
			{Dialog && <Dialog open={open} onOpenChange={set} links={args.links} tasks={args.tasks} go={go} />}
		</>
	)
}

Search.attrs = { class: 'contents' }

// live | stale, decided client-side: a fresh beat means a push landed, and a
// beat that has not moved for 2.5 ticks means the stream is not delivering,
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
			<Chip variant={live ? 'success' : 'warning'} title={`Updated ${age}s ago`}>
				<span class={`size-1.5 rounded-full bg-current ${live ? 'animate-pulse motion-reduce:animate-none' : ''}`} aria-hidden="true" />
				{live ? 'Live' : 'Delayed'}
			</Chip>
		)
	}
}

// A flex host hugs the chip, so it centres in the bar instead of riding a
// taller text line box.
Fresh.attrs = { class: 'flex items-center' }

type Mode = 'system' | 'light' | 'dark'

const MODES: Record<Mode, { next: Mode; icon: string; label: string }> = {
	system: { next: 'light', icon: 'i-lucide-monitor', label: 'Theme: system' },
	light: { next: 'dark', icon: 'i-lucide-sun', label: 'Theme: light' },
	dark: { next: 'system', icon: 'i-lucide-moon', label: 'Theme: dark' },
}

// system, light, dark: Playa follows the system preference by itself, and a
// `light` or `dark` class on the root forces a choice. The pre-paint script in
// index.html restores a saved choice the same way before the first paint.
const Theme: Stateful = function* () {

	let mode: Mode = 'system'
	try {
		const saved = globalThis.localStorage?.getItem('theme.v1')
		if (saved === 'light' || saved === 'dark') mode = saved
	} catch {
		// Storage blocked: the system preference stands.
	}

	const cycle = () => this.next(() => {
		mode = MODES[mode].next
		const root = document.documentElement
		root.classList.remove('light', 'dark')
		if (mode !== 'system') root.classList.add(mode)
		try {
			if (mode === 'system') localStorage.removeItem('theme.v1')
			else localStorage.setItem('theme.v1', mode)
		} catch {
			// Storage blocked: the choice holds for this page only.
		}
	})

	while (true) yield (
		<Button type="button" variant="ghost" size="icon" aria-label={MODES[mode].label} set:onclick={cycle}>
			<span aria-hidden="true" class={MODES[mode].icon} />
		</Button>
	)
}

Theme.attrs = { class: 'contents' }
