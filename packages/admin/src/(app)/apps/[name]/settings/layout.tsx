import type { LayoutArgs } from 'ajo-kit'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { PageHeader } from '../../../../header'
import { NavPills } from '../../../../parts'
import type { SettingsData } from './handler'

// The way back to the App is the trail in the shell's bar.
export default ({ data, children }: LayoutArgs<SettingsData>) => (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
		{data ? <>
			<PageHeader title="Settings" lead={`Domains and secrets for ${data.name}.`} />
			<NavPills label="App settings" path={data.path}
				items={['Domains', 'Secrets'].map(label => ({ href: `/apps/${data.name}/settings/${label.toLowerCase()}`, label }))} />
		</> : <div aria-busy="true" class="flex flex-col gap-3"><Skeleton class="h-8 w-48" /><Skeleton class="h-9 w-52" /></div>}
		{children}
	</main>
)
