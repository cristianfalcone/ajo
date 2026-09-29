import type { LayoutArgs } from 'ajo-kit'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { PageHeader } from '../../../../header'
import { NavPills } from '../../../../parts'
import type { SettingsData } from './handler'

// The Settings screen: the page title, one sentence, the sections, then the
// section's content in a reading column. The trail in the bar leads back to the App.
export default ({ data, children }: LayoutArgs<SettingsData>) => (
	<main class="mx-auto flex w-full max-w-6xl flex-col gap-6 px-4 py-8 sm:px-8 sm:py-10">
		{data ? <>
			<PageHeader title="Settings" lead={<>Domains and secrets of <span class="font-medium text-foreground">{data.name}</span>.</>} />
			<NavPills label="App settings" path={data.path}
				items={['Domains', 'Secrets'].map(label => ({ href: `/apps/${data.name}/settings/${label.toLowerCase()}`, label }))} />
		</> : <div aria-busy="true" class="flex flex-col gap-3"><Skeleton class="h-9 w-40" /><Skeleton class="h-9 w-52" /></div>}
		<div class="flex w-full max-w-3xl flex-col">{children}</div>
	</main>
)
