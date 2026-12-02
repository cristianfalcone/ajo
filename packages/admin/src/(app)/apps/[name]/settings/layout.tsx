import type { LayoutArgs } from 'ajo-kit'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Page } from '../../../../header'
import { NavPills } from '../../../../parts'
import type { SettingsData } from './handler'

// The Settings screen: the page title, one sentence, the sections, then the
// section's content in a reading column, as close under them as the App
// page's panels under its tabs. The trail in the bar leads back to the App.
export default ({ data, children }: LayoutArgs<SettingsData>) => (
	<Page title="Settings" lead={data && <>Domains and secrets of <span class="font-medium text-foreground">{data.name}</span>.</>} busy={!data}>
		<div class="flex flex-col gap-6">
			{data
				? <NavPills label="App settings" path={data.path}
					items={['Domains', 'Secrets'].map(label => ({ href: `/apps/${data.name}/settings/${label.toLowerCase()}`, label }))} />
				: <Skeleton class="h-9 w-52" />}
			<div class="flex w-full max-w-3xl flex-col">{children}</div>
		</div>
	</Page>
)
