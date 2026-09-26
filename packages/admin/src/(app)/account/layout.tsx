import type { LayoutArgs } from 'ajo-kit'
import { TypographyH2, TypographyMuted } from 'ajo-ui-playa/typography'
import { NavPills } from '../../parts'

const sections = [
	{ href: '/account/profile', label: 'Profile' },
	{ href: '/account/tokens', label: 'Tokens' },
]

export default ({ data, children }: LayoutArgs<{ path?: string }>) => (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
		<header>
			<TypographyH2 class="border-b-0">Profile</TypographyH2>
			<TypographyMuted>Your account and deployment tokens.</TypographyMuted>
		</header>
		<NavPills label="Profile sections" path={data?.path ?? '/account/profile'} items={sections} />
		{children}
	</main>
)
