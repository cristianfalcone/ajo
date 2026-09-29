// The App screen: what the host reports about one App or environment, its
// versions, its log and its data. Every absence renders as the words for that
// absence; the log is the App's own output, shown verbatim.

import type { Children, Stateful } from 'ajo'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { Card, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { Chip } from 'ajo-ui-playa/chip'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { Tabs, TabsContent, TabsList, TabsTrigger } from 'ajo-ui-playa/tabs'
import { TypographyMuted } from 'ajo-ui-playa/typography'
import type { PageArgs } from 'ajo-kit'
import { Lifecycle, Removal, operation } from '../../../operation'
import { ProjectionAlert } from '../../../parts'
import { Dot, Status } from '../../../status'
import { baseOf, groupApps, type Track } from '../../../group'
import { PageHeader } from '../../../header'
import { bytesApprox, duration, tagOf } from '../../../host'
import type { Receipt } from '../../../hostops'
import { linkStateOf, urlOf } from '../../../ports'
import type { UsageRow } from '../../../usage'
import type { Detail } from './handler'
import { Logs } from './logs'
import { Deploy, Versions } from './versions'

/** The page frame, the overview's: the shell owns the sidebar and the bar, the page its main. */
const frame = 'mx-auto flex w-full max-w-6xl flex-col gap-6 px-4 py-8 sm:px-8 sm:py-10'

const kib = (bytes: number) => `${Math.max(1, Math.round(bytes / 1024))} KiB`

const stamp = (epoch: number) => `${new Date(epoch * 1000).toISOString().slice(0, 16).replace('T', ' ')} UTC`

// What the inventory has to say about this one name, reduced to a row or the
// reason there is none. A missing row is not an error page: the log file can
// outlive the container (that is the point of the pinned path), so a removed
// App's post-mortem still renders below.
const rowOf = (data: Detail) =>
	data.apps.kind === 'ok' ? data.apps.record.rows.find(app => app.name === data.name) : undefined

const inventoryNote = (data: Detail) => {
	if (data.apps.kind === 'missing') return 'App status is not available yet. This page updates automatically.'
	if (data.apps.kind === 'invalid') return 'The server returned an App status this page could not read.'
	if (data.apps.record.result === 'degraded') return `The server could not update the App list: ${data.apps.record.reason || 'no reason given'}.`
	if (!rowOf(data)) return 'This App is not currently deployed. Its previous logs may still be available.'
	return undefined
}

/** The page header: the App's name, one sentence of state and its actions, the primary one last. */
const Header = ({ data, children }: { data: Detail; children?: Children }) => {
	const row = rowOf(data)
	const base = baseOf(data.name)
	return (
		<PageHeader
			title={<span class="break-all">{data.name}</span>}
			lead={(base !== data.name || row) && <>
				{base !== data.name && <>An environment of <a href={`/apps/${base}`} class="text-link underline underline-offset-4">{base}</a>. </>}
				{row && (
					<span class="inline-flex items-center gap-2">
						<Dot state={row.state} />
						<span>{row.status}, on <bdi class="font-mono">{tagOf(row.image)}</bdi>.</span>
					</span>
				)}
			</>}
			action={<div class="flex flex-wrap items-center gap-2">{children}</div>}
		/>
	)
}

const Overview = ({ data }: { data: Detail }) => {
	const row = rowOf(data)
	const port = data.ports.kind === 'ok' ? data.ports.record.rows.find(claim => claim.app === data.name)?.port : undefined
	const url = urlOf(data.name, port, data.site)
	const link = port !== undefined && data.site ? linkStateOf(data.name, port, data.site, data.certs) : 'unknown'
	const backup = data.backups.kind === 'ok' ? data.backups.record.rows.find(entry => entry.app === data.name) : undefined
	const facts: [string, string][] = [
		['Image', row?.image || 'Not reported'],
		['Port', port === undefined ? 'None claimed' : String(port)],
		['Created', row?.created || 'Not reported'],
		['CPU time', row?.cpu === undefined ? 'Not reported' : duration(row.cpu / 100)],
		...backup && backup.status !== 'ok' ? [['Backup failure', stamp(backup.taken)] as [string, string]] : [],
	]
	return (
		<div class="flex flex-col gap-6">
			<div class="grid gap-4 sm:grid-cols-3">
				<Card size="sm">
					<CardHeader>
						<CardDescription>Status</CardDescription>
						<CardTitle class="text-base">{row ? <Status state={row.state} /> : 'Not in inventory'}</CardTitle>
						<TypographyMuted class="text-xs">{row?.status ?? 'No current server report'}</TypographyMuted>
					</CardHeader>
				</Card>
				<Card size="sm">
					<CardHeader>
						<CardDescription>Memory</CardDescription>
						<CardTitle class="text-base tabular-nums">{row?.rss === undefined ? 'Not reported' : bytesApprox(row.rss * 1024)}</CardTitle>
					</CardHeader>
				</Card>
				<Card size="sm">
					<CardHeader>
						<CardDescription>Latest local backup</CardDescription>
						<CardTitle class="text-base">{backup ? backup.status === 'ok' ? stamp(backup.taken) : 'Failed' : 'Not available'}</CardTitle>
						{backup?.status === 'ok' && <TypographyMuted class="text-xs">{kib(backup.bytes)}</TypographyMuted>}
					</CardHeader>
				</Card>
			</div>
			<dl class="grid gap-x-8 gap-y-4 rounded-lg panel p-4 text-sm sm:grid-cols-2">
				<div class="sm:col-span-2">
					<dt class="text-muted-foreground">Address</dt>
					<dd class="mt-1 flex flex-wrap items-center gap-x-3 gap-y-1">
						<span class="break-all font-mono">{url ?? 'Not available yet'}</span>
						{link === 'ready'
							? (
								<a href={url} target="_blank" rel="noopener noreferrer" class="inline-flex items-center gap-1 text-link underline underline-offset-4">
									Open app<span aria-hidden="true" class="i-lucide-external-link size-3.5" />
								</a>
							)
							: url && <span class="text-muted-foreground">{link === 'arriving' ? 'Setting up HTTPS' : 'HTTPS status unavailable'}</span>}
					</dd>
					<dd class="mt-1 text-xs text-muted-foreground">Custom domains are under Domains.</dd>
				</div>
				{facts.map(([term, value]) => (
					<div key={term}>
						<dt class="text-muted-foreground">{term}</dt>
						<dd class="mt-1 break-all font-mono text-xs">{value}</dd>
					</div>
				))}
			</dl>
		</div>
	)
}

// Every deployment under this App's name, from the same projections the rest
// of the screen reads: production is the bare name, staging keeps its port
// for life, previews carry the appointment the sweep gave them. The overview
// shows one row per App, so this table is where an environment is operated.
const TRACK_CHIP: Record<Track, 'success' | 'secondary' | 'outline'> = {
	production: 'success',
	staging: 'secondary',
	preview: 'outline',
}

const Environments = ({ data, busy, run, remove }: {
	data: Detail
	busy: boolean
	run: (verb: string, app: string) => void
	remove: (app: string) => void
}) => {
	const rows = data.apps.kind === 'ok' ? data.apps.record.rows : []
	const environments = groupApps(rows).find(candidate => candidate.app === data.name)?.environments ?? []
	const claims = data.ports.kind === 'ok' ? new Map(data.ports.record.rows.map(claim => [claim.app, claim.port])) : undefined
	const expiries = data.previews.kind === 'ok' ? new Map(data.previews.record.rows.map(preview => [preview.name, preview.expires])) : undefined

	if (environments.length === 0) return <TypographyMuted>No deployment of this name is in the host inventory right now.</TypographyMuted>

	return (
		<div class="flex flex-col gap-4">
			<TypographyMuted>
				Production is the bare name, staging keeps its port for life and previews expire on their own. Each has its own data, log and address.
			</TypographyMuted>
			<Table aria-label={`Environments of ${data.name}`}>
				<TableHeader>
					<TableRow>
						<TableHead>Environment</TableHead>
						<TableHead class="max-sm:hidden">State</TableHead>
						<TableHead class="max-sm:hidden">Up</TableHead>
						<TableHead class="text-end max-sm:hidden">Memory</TableHead>
						<TableHead class="max-sm:hidden">Expires</TableHead>
						{data.operable && <TableHead><span class="sr-only">Actions</span></TableHead>}
					</TableRow>
				</TableHeader>
				<TableBody>
					{environments.map(environment => {
						const port = claims?.get(environment.name)
						const url = urlOf(environment.name, port, data.site)
						const expires = expiries?.get(environment.name)
						return (
							<TableRow key={environment.name}>
								{/* On a phone the state goes under the name, so the actions stay in view. */}
								<TableCell>
									<div>
										{environment.name === data.name
											? <bdi class="font-medium">{environment.name}</bdi>
											: <a href={`/apps/${environment.name}`} class="font-medium underline-offset-4 hover:underline">{environment.name}</a>}
										<Chip variant={TRACK_CHIP[environment.track]} class="ms-2 align-middle">{environment.track}</Chip>
									</div>
									{url !== undefined && port !== undefined && data.site !== undefined && (
										<div class="text-xs text-muted-foreground">
											{linkStateOf(environment.name, port, data.site, data.certs) === 'arriving'
												? `${url} (setting up HTTPS)`
												: <a href={url} class="underline-offset-4 hover:underline">{url}</a>}
										</div>
									)}
									<div class="sm:hidden"><Status state={environment.row.state} /></div>
								</TableCell>
								<TableCell class="max-sm:hidden"><Status state={environment.row.state} /></TableCell>
								<TableCell class="text-muted-foreground max-sm:hidden">{environment.row.status}</TableCell>
								<TableCell class="text-end tabular-nums max-sm:hidden">
									{environment.row.rss === undefined ? 'Not reported' : bytesApprox(environment.row.rss * 1024)}
								</TableCell>
								{/* Only a preview has an appointment: the sweep retires it at this epoch. */}
								<TableCell class="text-muted-foreground max-sm:hidden">{expires === undefined ? 'Never' : stamp(expires)}</TableCell>
								{data.operable && (
									<TableCell class="text-end">
										{/* Stacked on a phone, so every action stays in view. */}
										<span class="inline-flex gap-2 max-sm:flex-col">
											<Lifecycle name={environment.name} state={environment.row.state} busy={busy} run={run} remove={remove} />
										</span>
									</TableCell>
								)}
							</TableRow>
						)
					})}
				</TableBody>
			</Table>
		</div>
	)
}

// What is eating the disk, for this one App: the host's du projection,
// rewritten every five minutes. Read-only on purpose: data leaves this host by
// backup, never through the browser.
const Data = ({ data }: { data: Detail }) => {
	if (data.usage.kind !== 'ok' || data.usage.record.result === 'degraded') return (
		<ProjectionAlert record={data.usage} noun="data" path="/ajo/state/data/data.tsv" schema="ajo.data.state/v1" every="every five minutes" />
	)

	const rows = data.usage.record.rows.filter(row => row.app === data.name)
	const total = rows.find(row => row.path === '.')
	const entries = rows.filter(row => row.path !== '.')

	return (
		<div class="flex flex-col gap-4">
			<TypographyMuted>
				The host measures this App's data folder every five minutes. It is read-only here: data leaves the host by backup.
			</TypographyMuted>
			{rows.length === 0 ? (
				<TypographyMuted>No measurement for this App: its data folder was absent at the last walk.</TypographyMuted>
			) : (
				<Table aria-label={`Data of ${data.name}`}>
					<TableHeader>
						<TableRow>
							<TableHead>Path</TableHead>
							<TableHead class="text-end">On disk</TableHead>
							<TableHead class="text-end max-sm:hidden">Items</TableHead>
							<TableHead class="max-sm:hidden">Modified</TableHead>
							<TableHead>Coverage</TableHead>
						</TableRow>
					</TableHeader>
					<TableBody>
						{total && <Usage row={total} label="everything" />}
						{entries.map(row => <Usage row={row} />)}
					</TableBody>
				</Table>
			)}
		</div>
	)
}

const Usage = ({ row, label }: { row: UsageRow; label?: string }) => (
	<TableRow>
		<TableCell><bdi class="font-mono">{label ?? row.path}</bdi></TableCell>
		<TableCell class="text-end tabular-nums">{row.bytes === undefined ? 'Unknown' : bytesApprox(row.bytes)}</TableCell>
		<TableCell class="text-end tabular-nums max-sm:hidden">{row.items === undefined ? 'Unknown' : row.items}</TableCell>
		<TableCell class="text-muted-foreground max-sm:hidden">{row.modified === undefined ? 'Unknown' : stamp(row.modified)}</TableCell>
		{/* Partial is a fact worth a chip: something went uncounted (an
		    unreadable subtree, a name TSV cannot carry, or a breakdown past
		    the cap); the totals row stays true regardless. */}
		<TableCell>{row.coverage === 'partial' ? <Chip variant="outline">partial</Chip> : <Chip variant="secondary">complete</Chip>}</TableCell>
	</TableRow>
)

const PAST: Record<string, string> = { start: 'Started', stop: 'Stopped', restart: 'Restarted', remove: 'Removed' }

/** The host's answer to one operation, in the words of the button that asked for it. */
const Outcome = ({ done, version, dismiss }: { done: Receipt; version?: string; dismiss: () => void }) => {
	const verb = done.operation ?? done.kind
	const ok = done.state === 'succeeded'
	const title = ok
		? verb === 'activate' ? `Activated ${version ?? done.detail}` : `${PAST[verb] ?? verb} ${done.target}`
		: `Could not ${verb} ${done.target}`
	return (
		<Alert variant={ok ? 'success' : 'danger'}>
			<span data-slot="alert-icon" aria-hidden="true" class={ok ? 'i-lucide-circle-check' : 'i-lucide-triangle-alert'} />
			<AlertTitle>{title}</AlertTitle>
			<AlertDescription>
				<span>
					{ok
						? verb === 'activate' ? `${done.target} runs ${version ?? done.detail}.` : 'The host confirmed the change.'
						: `The host answered ${done.detail || 'without a reason'}. Nothing was retried; check the log before trying again.`}
				</span>
				<span class="mt-2 block">
					<Button type="button" size="sm" variant="outline" set:onclick={dismiss}>Dismiss</Button>
				</span>
			</AlertDescription>
		</Alert>
	)
}

// Tabs, operations and the typed removal: all client state in one generator.
// Operations print where the click happened, correlated by id, and nothing
// retries itself.
const Screen: Stateful<{ data: Detail }, 'main'> = function* (args) {

	const ops = operation(this)

	let tab = 'overview'
	// The version the last activation asked for: an ops receipt names none.
	let version: string | undefined
	// remove is the one verb behind a typed confirmation: `confirming` names
	// the environment whose strip is open, `typed` is what the operator
	// entered, and the server enforces the match.
	let confirming: string | undefined
	let typed = ''

	const run = (verb: string, app: string, arg?: string) => {
		version = verb === 'activate' ? arg : undefined
		void ops.submit(arg === undefined ? { verb, app } : { verb, app, arg })
	}

	const removeRun = async (app: string, confirm: string) => {
		if (await ops.submit({ verb: 'remove', app, confirm })) this.next(() => {
			confirming = undefined
			typed = ''
		})
	}

	const askRemove = (app: string) => this.next(() => {
		confirming = app
		typed = ''
		ops.done = undefined
	})

	const cancelRemove = () => this.next(() => {
		confirming = undefined
		typed = ''
	})

	for (args of this) {
		const { data } = args
		const row = rowOf(data)
		const note = inventoryNote(data)
		// A per-render const, so the strip's closures hold a string the type
		// system trusts and the click removes the environment it was opened for.
		const removing = confirming
		// The Environments tab exists on the App page, not on an environment's
		// own page: the group lives under the bare name.
		const grouped = baseOf(data.name) === data.name
		if (!grouped && tab === 'environments') tab = 'overview'
		ops.settle(data.ops)
		const { busy, done } = ops

		yield (
			<>
				<Header data={data}>
					{data.operable && row && <Lifecycle name={data.name} state={row.state} busy={busy} run={run} size="default" />}
					{/* A phone keeps the header's actions on one line. */}
					{data.manageSettings && [{ label: 'Domains', icon: 'i-lucide-globe' }, { label: 'Secrets', icon: 'i-lucide-lock' }].map(({ label, icon }) => (
						<Button key={label} as="a" href={`/apps/${data.name}/settings/${label.toLowerCase()}`} variant="outline">
							<span aria-hidden="true" class={icon} />
							<span class="max-sm:sr-only">{label}</span>
						</Button>
					))}
					<Deploy name={data.name} site={data.site} />
				</Header>
				{note && (
					<Alert variant="warning">
						<span data-slot="alert-icon" aria-hidden="true" class="i-lucide-file-question" />
						<AlertTitle>Inventory</AlertTitle>
						<AlertDescription>{note}</AlertDescription>
					</Alert>
				)}
				{ops.error && (
					<Alert variant="danger">
						<span data-slot="alert-icon" aria-hidden="true" class="i-lucide-triangle-alert" />
						<AlertTitle>Not sent</AlertTitle>
						<AlertDescription>{ops.error}</AlertDescription>
					</Alert>
				)}
				{ops.pending && (
					<Alert variant="info">
						<span data-slot="alert-icon" aria-hidden="true" class="i-lucide-loader-circle animate-spin motion-reduce:animate-none" />
						<AlertTitle>Operation in flight</AlertTitle>
						<AlertDescription>Waiting for the server to confirm the change.</AlertDescription>
					</Alert>
				)}
				{done && <Outcome done={done} version={version} dismiss={ops.dismiss} />}
				{removing && (
					<Removal
						name={removing} disabled={busy || typed !== removing}
						message="The container is deleted from this host. Its data directory stays, and a later deploy under the same name finds it again. Type the environment name to confirm."
						label="Type the environment name to confirm removal"
						input={(event: Event) => this.next(() => { typed = (event.currentTarget as HTMLInputElement).value })}
						remove={() => removeRun(removing, typed)} cancel={cancelRemove}
					/>
				)}

				<Tabs value={tab} onValueChange={(next: string) => this.next(() => { tab = next })} class="gap-6">
					<TabsList aria-label="App sections">
						<TabsTrigger value="overview">Overview</TabsTrigger>
						<TabsTrigger value="versions">Versions</TabsTrigger>
						<TabsTrigger value="logs">Logs</TabsTrigger>
						{grouped && <TabsTrigger value="environments">Environments</TabsTrigger>}
						<TabsTrigger value="data">Data</TabsTrigger>
					</TabsList>
					<TabsContent value="overview"><Overview data={data} /></TabsContent>
					<TabsContent value="versions"><Versions data={data} row={row} busy={busy} run={run} /></TabsContent>
					<TabsContent value="logs"><Logs name={data.name} log={data.log} /></TabsContent>
					{grouped && <TabsContent value="environments"><Environments data={data} busy={busy} run={run} remove={askRemove} /></TabsContent>}
					<TabsContent value="data"><Data data={data} /></TabsContent>
				</Tabs>
			</>
		)
	}
}

Screen.is = 'main'
Screen.attrs = { class: frame }

// `!data` alone: an absent payload is a loading frame (hydration and
// navigation both pass them with loading already false), never a report of
// absence. The skeleton holds the header, the tabs and a panel.
export default ({ data }: PageArgs<Detail>) => !data ? (
	<main class={frame} aria-busy="true">
		<div class="flex flex-wrap items-end justify-between gap-4">
			<div class="flex flex-col gap-1">
				<Skeleton class="h-9 w-40" />
				<Skeleton class="h-5 w-72 max-w-full" />
			</div>
			<Skeleton class="h-control w-28" />
		</div>
		<Skeleton class="h-control w-80 max-w-full" />
		<Skeleton class="h-72" />
	</main>
) : <Screen data={data} />
