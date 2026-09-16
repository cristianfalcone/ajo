import type { LayoutArgs } from 'ajo-kit'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { TypographyH2, TypographyMuted } from 'ajo-ui-playa/typography'
import type { SettingsData } from './handler'

export default ({ data, children }: LayoutArgs<SettingsData>) => (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
		{data ? <>
			<header class="flex flex-col gap-2">
				<a href={`/apps/${data.name}`} class="self-start text-sm text-muted-foreground underline-offset-4 hover:underline">← {data.name}</a>
				<TypographyH2 class="border-b-0">{data.name} · Settings</TypographyH2>
				<TypographyMuted>Domains and secrets for this App.</TypographyMuted>
			</header>
			<nav aria-label="App settings" class="flex flex-wrap gap-1.5">
				{['Domains', 'Secrets'].map(label => {
					const href = `/apps/${data.name}/settings/${label.toLowerCase()}`
					const active = (globalThis.location?.pathname ?? data.path) === href
					return <a key={href} href={href} aria-current={active ? 'page' : undefined}
						class={`inline-flex h-9 items-center rounded-md px-3 text-sm font-medium ${active ? 'bg-accent text-accent-foreground' : 'text-muted-foreground hover:bg-accent hover:text-accent-foreground'}`}>{label}</a>
				})}
			</nav>
		</> : <div aria-busy="true" class="flex flex-col gap-3"><Skeleton class="h-8 w-48" /><Skeleton class="h-9 w-52" /></div>}
		{children}
	</main>
)
