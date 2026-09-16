import type { Stateful } from 'ajo'
import type { LayoutArgs } from 'ajo-kit'
import { TypographyH2, TypographyMuted } from 'ajo-ui-playa/typography'

const sections = [
	{ href: '/account/profile', label: 'Profile' },
	{ href: '/account/tokens', label: 'Tokens' },
]

const Account: Stateful<LayoutArgs<{ path?: string }>> = function* (args) {
	for (args of this) {
		const path = globalThis.location?.pathname ?? args.data?.path ?? '/account/profile'

		yield (
			<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
				<header>
					<TypographyH2 class="border-b-0">Profile</TypographyH2>
					<TypographyMuted>Your account and deployment tokens.</TypographyMuted>
				</header>
				<nav class="flex flex-wrap gap-1.5" aria-label="Profile sections">
					{sections.map(section => {
						const active = path === section.href || path.startsWith(`${section.href}/`)
						return (
							<a key={section.href} href={section.href} aria-current={active ? 'page' : undefined}
								class={`inline-flex h-8 items-center rounded-md px-3 text-sm font-medium ${active ? 'bg-secondary text-secondary-foreground' : 'text-muted-foreground hover:bg-accent hover:text-accent-foreground'}`}>
								{section.label}
							</a>
						)
					})}
				</nav>
				{args.children}
			</main>
		)
	}
}

export default Account
