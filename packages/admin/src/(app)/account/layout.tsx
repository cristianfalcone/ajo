import type { LayoutArgs } from 'ajo-kit'
import { PageHeader } from '../../header'
import { NavPills } from '../../parts'

const sections = [
	{ href: '/account/profile', label: 'Profile', title: 'Profile', lead: 'Your account on this panel.' },
	{ href: '/account/tokens', label: 'Tokens', title: 'Access tokens', lead: 'Manage your own deployment credentials.' },
]

// The header names the section being shown, from the client's location as
// the pills do, so both change the moment a pill is clicked.
export default ({ data, children }: LayoutArgs<{ path?: string }>) => {
	const path = data?.path ?? '/account/profile'
	const here = globalThis.location?.pathname ?? path
	const section = sections.find(item => here === item.href || here.startsWith(`${item.href}/`)) ?? sections[0]!
	return (
		<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
			<PageHeader title={section.title} lead={section.lead} />
			<NavPills label="Profile sections" path={path} items={sections} />
			{children}
		</main>
	)
}
