import type { LayoutArgs } from 'ajo-kit'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { TypographyH2, TypographyMuted } from 'ajo-ui-playa/typography'
import { NavPills } from '../../../../parts'
import type { SettingsData } from './handler'

export default ({ data, children }: LayoutArgs<SettingsData>) => (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
		{data ? <>
			<header class="flex flex-col gap-2">
				<a href={`/apps/${data.name}`} class="self-start text-sm text-muted-foreground underline-offset-4 hover:underline">← {data.name}</a>
				<TypographyH2 class="border-b-0">{data.name} · Settings</TypographyH2>
				<TypographyMuted>Domains and secrets for this App.</TypographyMuted>
			</header>
			<NavPills label="App settings" path={data.path}
				items={['Domains', 'Secrets'].map(label => ({ href: `/apps/${data.name}/settings/${label.toLowerCase()}`, label }))} />
		</> : <div aria-busy="true" class="flex flex-col gap-3"><Skeleton class="h-8 w-48" /><Skeleton class="h-9 w-52" /></div>}
		{children}
	</main>
)
