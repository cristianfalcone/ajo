// The overview: the host's health on arrival, its Apps, the versions it
// received lately and what it did, then the boot record for troubleshooting.
// Operator requests correlate with the host's results here too (the security
// fixes of the Alerts panel).

import type { Children, Stateful } from 'ajo'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { Chip } from 'ajo-ui-playa/chip'
import { Input } from 'ajo-ui-playa/input'
import { Item, ItemContent, ItemDescription, ItemGroup, ItemTitle } from 'ajo-ui-playa/item'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCaption, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyH2, TypographyInlineCode, TypographyMuted, TypographySmall } from 'ajo-ui-playa/typography'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { groupApps, type Group } from '../group'
import { PageHeader } from '../header'
import { bytesApprox, created, duration, FIELDS, tagOf, type Data, type HostRecord, type HostState } from '../host'
import { sparkPath } from '../metrics'
import { linkStateOf, urlOf } from '../ports'
import { operation } from '../operation'
import { Status } from '../status'

const DASH = '—'

const cell = 'font-mono text-xs'

/** The page frame: the shell owns the sidebar and the bar, the page its main. */
const frame = 'mx-auto flex w-full max-w-6xl flex-col gap-6 px-4 py-8 sm:px-8 sm:py-10'

const field = (host: HostRecord, key: keyof HostState) => host.kind === 'ok' ? host.record[key] : DASH

const Section = ({ title, lead, children }: { title: string; lead?: string; children?: Children }) => (
	<section class="flex min-w-0 flex-col gap-4">
		<div class="flex flex-col gap-1">
			<TypographyH2>{title}</TypographyH2>
			{lead && <TypographyMuted>{lead}</TypographyMuted>}
		</div>
		{children}
	</section>
)

const Banner = ({ host }: { host: HostRecord }) => {
	if (host.kind === 'missing') return (
		<Alert variant="warning">
			<span data-slot="alert-icon" class="i-lucide-file-question" />
			<AlertTitle>Server status unavailable</AlertTitle>
			{/* One child per row: the description slot is a grid, so a sentence
			    mixing text and inline code must travel as a single span or the
			    grid splits it into stacked lines. */}
			<AlertDescription>
				<span>
The panel cannot read the server status. App information may still be available below.
				</span>
			</AlertDescription>
		</Alert>
	)

	if (host.kind === 'invalid') return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>Server status unavailable</AlertTitle>
			<AlertDescription>
				<span>
The server returned a status this panel could not read. Check the server diagnostics.
				</span>
			</AlertDescription>
		</Alert>
	)

	// A ready host gets no banner. An alert congratulating a host on being normal
	// is noise, and prose composed from the record would be wrong on a legal
	// growth_occurred=no host, which tests/smoke.sh explicitly exercises.
	if (host.record.result !== 'degraded') return null

	// The receipt describes THE BOOT, not the present: a host recovered in
	// place keeps this banner until its next boot re-judges it. Say that,
	// instead of guessing about SSH on a host the reader is logged into.
	return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>Server needs attention</AlertTitle>
			<AlertDescription>
				<span>
The last startup did not complete successfully. <TypographyInlineCode>{host.record.reason || DASH}</TypographyInlineCode>
				</span>
			</AlertDescription>
		</Alert>
	)
}

/** The App groups when the host listed them, or nothing when it has not. */
const listed = (data: Data): Group[] | undefined =>
	data.apps.kind === 'ok' && data.apps.record.result === 'ready' ? groupApps(data.apps.record.rows) : undefined

const running = (groups: Group[]) => groups.filter(group => group.production?.state === 'running').length

/**
 * The Apps whose production exists and does not run, each with what it is.
 * The watchdog opens an incident for an App that stops without the
 * operator's stop or remove, and holds it until the App runs again, so one
 * without an incident was stopped on purpose (or was never seen running).
 * Without the watchdog's view there is no telling.
 */
const idle = (data: Data, groups: Group[]) => groups.flatMap(({ app, production }) => {
	if (!production || production.state === 'running') return []
	const incidents = data.alerts?.incidents
	const word = !incidents ? 'not running' : incidents.some(incident => incident.key === `app:${production.name}`) ? 'down' : 'stopped'
	return [`${app} ${word}`]
})

/**
 * One line that says whether all is well, so health needs no click. What
 * counts against it is what the host or the watchdog reports; an App the
 * operator stopped is named, not counted.
 */
const Health = ({ data }: { data: Data }) => {
	const groups = listed(data)
	const incidents = data.alerts?.incidents.length
	const degraded = data.host !== undefined && (data.host.kind !== 'ok' || data.host.record.result === 'degraded')
	const well = groups !== undefined && !degraded && incidents === 0
	const stopped = groups ? idle(data, groups) : []
	const apps = groups === undefined
		? 'App status unavailable'
		: `${running(groups)} of ${groups.length} ${groups.length === 1 ? 'App' : 'Apps'} running${stopped.length ? ` (${stopped.join(', ')})` : ''}`
	const alerts = incidents === undefined ? 'alerts unavailable' : incidents === 0 ? 'no alerts' : `${incidents} ${incidents === 1 ? 'alert needs' : 'alerts need'} attention`
	const name = data.host?.kind === 'ok' ? `${data.host.record.hostname}${data.uptime === undefined ? '' : `, up ${duration(data.uptime)}`}. ` : ''
	return (
		<div class="flex flex-wrap items-center gap-x-3 gap-y-2">
			<Chip variant={well ? 'success' : 'warning'}>{well ? 'Healthy' : 'Needs attention'}</Chip>
			<TypographyMuted>{`${name}${apps}, ${alerts}.`}</TypographyMuted>
		</div>
	)
}

/** One row per App: its production's state, version and memory, and its address. */
const Apps = ({ data }: { data: Data }) => {
	const groups = listed(data)
	if (!groups) return (
		<Card><CardHeader><CardTitle>Apps unavailable</CardTitle><CardDescription>The server has not provided a current App list. It will update automatically.</CardDescription></CardHeader></Card>
	)
	if (groups.length === 0) return (
		<Card><CardHeader><CardTitle>No Apps yet</CardTitle><CardDescription>Deploy your first App with the Ajo CLI. It will appear here automatically.</CardDescription></CardHeader></Card>
	)
	const site = data.site
	const claims = data.ports?.kind === 'ok' ? new Map(data.ports.record.rows.map(row => [row.app, row.port])) : undefined
	return (
		<Table aria-label="Apps">
			<TableHeader>
				<TableRow>
					<TableHead>App</TableHead>
					<TableHead>State</TableHead>
					<TableHead class="max-sm:hidden">Version</TableHead>
					<TableHead class="text-end max-sm:hidden">Memory</TableHead>
					<TableHead><span class="sr-only">Open</span></TableHead>
				</TableRow>
			</TableHeader>
			<TableBody>
				{groups.map(group => {
					const production = group.production
					const port = claims?.get(group.app)
					const url = urlOf(group.app, port, site)
					const serving = port !== undefined && site && linkStateOf(group.app, port, site, data.certs ?? { kind: 'missing' }) === 'ready'
					return (
						<TableRow key={group.app}>
							<TableCell>
								<a href={`/apps/${group.app}`} class="font-medium underline-offset-4 hover:underline">{group.app}</a>
								<span class="block text-xs text-muted-foreground">{url ?? 'Address not available yet'}</span>
								{group.environments.length > 1 && <span class="block text-xs text-muted-foreground">{group.environments.length} environments</span>}
							</TableCell>
							<TableCell>{production ? <Status state={production.state} /> : <span class="text-muted-foreground">No production</span>}</TableCell>
							<TableCell class="max-sm:hidden"><bdi class="font-mono text-xs">{production ? tagOf(production.image) : ''}</bdi></TableCell>
							<TableCell class="text-end tabular-nums max-sm:hidden">{production?.rss === undefined ? '' : bytesApprox(production.rss * 1024)}</TableCell>
							<TableCell class="text-end">
								{serving && (
									<Button as="a" href={url} target="_blank" rel="noopener noreferrer" variant="ghost" size="icon-sm" aria-label={`Open ${group.app}`}>
										<span aria-hidden="true" class="i-lucide-external-link" />
									</Button>
								)}
							</TableCell>
						</TableRow>
					)
				})}
			</TableBody>
		</Table>
	)
}

/** The versions the host received lately: its App images, newest first. */
const Deploys = ({ data }: { data: Data }) => {
	const images = data.images
	if (!images || images.kind !== 'ok') return <TypographyMuted>The host has not listed its App versions yet.</TypographyMuted>
	const recent = [...images.record.rows].sort((first, second) => second.created < first.created ? -1 : 1).slice(0, 5)
	if (recent.length === 0) return <TypographyMuted>No versions yet. Each deploy adds one here.</TypographyMuted>
	const live = new Set(data.apps.kind === 'ok' ? data.apps.record.rows.filter(row => row.state === 'running').map(row => row.image) : [])
	return (
		<ItemGroup role="list" aria-label="Recent deploys">
			{recent.map(image => {
				const app = image.repository.replace(/^localhost\//, '')
				return (
					<Item key={`${image.repository}:${image.tag}`} role="listitem" variant="outline" size="sm">
						<ItemContent class="min-w-0">
							<ItemTitle>{app} <span class="font-mono font-normal text-muted-foreground">{image.tag}</span></ItemTitle>
							<ItemDescription>{created(image.created)}{live.has(`${image.repository}:${image.tag}`) ? ', running' : ''}</ItemDescription>
						</ItemContent>
					</Item>
				)
			})}
		</ItemGroup>
	)
}

/** What the host did, as log lines on the navy carpet, oldest first. */
const Activity = ({ ops }: { ops?: Data['ops'] }) => {
	const lines = (ops ?? []).slice(0, 12).reverse().map(receipt => [
		`${new Date(receipt.generated * 1000).toISOString().slice(0, 19).replace('T', ' ')}`,
		receipt.operation ?? receipt.kind,
		receipt.target + (receipt.version ? ` ${receipt.version}` : ''),
		receipt.state + (receipt.detail && receipt.detail !== receipt.state ? ` (${receipt.detail})` : ''),
	].join('  '))
	return lines.length === 0
		? <TypographyMuted>Nothing yet. Starting, stopping or activating an App shows here.</TypographyMuted>
		: <pre dir="ltr" tabindex={0} aria-label="Host activity" class="navy overflow-x-auto rounded-lg p-4 font-mono text-xs leading-5">{lines.join('\n')}</pre>
}

// The Owner's Apps whose secrets the host stores before a first deployment,
// and a name to start one with: its Secrets tab takes values before the App
// exists, and the first deployment reads them.
const Undeployed: Stateful<{ names: string[] | null }> = function* (args) {
	const prepare = action('prepare')
	for (args of this) yield (
		<Card>
			<CardHeader>
				<CardTitle>Not deployed yet</CardTitle>
				<CardDescription>Set an App's secrets before its first deployment.</CardDescription>
			</CardHeader>
			<CardContent class="flex flex-col gap-4">
				{args.names === null && <TypographyMuted>The host has not confirmed which Apps wait for a first deployment.</TypographyMuted>}
				{args.names !== null && args.names.length > 0 && (
					<ul class="flex flex-col gap-2 text-sm" aria-label="Apps not deployed yet">
						{args.names.map(name => (
							<li key={name} class="flex items-center justify-between gap-3">
								<span class="font-mono">{name}</span>
								<a href={`/apps/${name}/settings/secrets`} class="font-medium underline-offset-4 hover:underline">Secrets</a>
							</li>
						))}
					</ul>
				)}
				<form set:onsubmit={prepare.submit} class="flex flex-wrap items-end gap-4">
					<label class="grid min-w-44 flex-1 gap-2 text-sm font-medium" for="prepare-name">App name
						<Input id="prepare-name" name="name" required maxlength={32} autocomplete="off" placeholder="notes" disabled={prepare.loading} />
					</label>
					<Button type="submit" variant="secondary" disabled={prepare.loading}>Set secrets</Button>
				</form>
				{prepare.error && <Alert variant="danger"><AlertTitle>Name not accepted</AlertTitle><AlertDescription>{prepare.error.message}</AlertDescription></Alert>}
			</CardContent>
		</Card>
	)
}

Undeployed.attrs = { class: 'contents' }

const Alerts: Stateful<{ view?: Data['alerts']; operable?: boolean; ops?: Data['ops'] }> = function* (args) {

	// The host bounds execution to five minutes; allow its next push before
	// reporting that completion could not be confirmed.
	const ops = operation(this, { timeout: 310_000 })

	// The one host-scoped verb: upgrade exactly the packages the security
	// projection names, on the Owner's click. The button exists only where
	// the operator's channel travels; a scoped viewer's card never has it.
	const apply = () => {
		if (!ops.busy) void ops.submit({ verb: 'update', app: 'host' })
	}

	for (args of this) {
		const { view, operable } = args
		ops.settle(args.ops)
		const { busy: applying, error, pending, delayed, done: outcome } = ops
		if (!view) {
			yield null
			continue
		}

		if (!view.incidents.length && !error && !pending && !outcome) { yield null; continue }

		yield (
		<Card>
			<CardHeader>
				<CardTitle>Alerts</CardTitle>
				<CardDescription>
					Issues that may need your attention.
				</CardDescription>
			</CardHeader>
			<CardContent class="flex flex-col gap-3">
				{/* The channel is the operator's: a scoped viewer's payload
				    carries none, and their card holds only their incidents. */}
				{view.channel !== undefined && (
					<div class="flex flex-wrap items-center gap-2">
						<TypographySmall>Channel</TypographySmall>
						<Chip variant={view.channel === 'unconfigured' ? 'outline' : 'secondary'}>{view.channel}</Chip>
						{view.sent && (
							<Chip variant={view.sent.ok ? 'success' : 'danger'}>
								{view.sent.ok ? 'last mail sent' : `last mail failed: ${view.sent.code ?? 'unknown'}`}
							</Chip>
						)}
						{operable && view.incidents.some(incident => incident.key === 'security') && (
							<Button type="button" size="sm" disabled={applying} set:onclick={apply}>
								{applying ? 'Applying…' : 'Apply security fixes'}
							</Button>
						)}
					</div>
				)}
				{operable && (error || pending || outcome) && (
					<div role="status" aria-live="polite" class="text-sm">
						{error ?? (outcome
							? outcome.state !== 'succeeded'
								? 'Security update ' + outcome.state + ': ' + outcome.detail +
									(outcome.detail.endsWith('_reboot_recommended') ? '. Restart the host to finish applying installed fixes.' : '')
								: outcome.detail === 'no_findings'
									? 'No security fixes are currently needed.'
									: outcome.detail.endsWith('_reboot_recommended')
										? 'Security fixes applied. Restart the host to finish.'
										: 'Security fixes applied.'
							: delayed
								? 'No result received from the host. Check its status before retrying.'
								: 'Applying security fixes; waiting for the host result…')}
					</div>
				)}
				{view.channel === 'unconfigured' && (
					<TypographyMuted>
Enable email notifications in <a href="/config" class="text-link underline underline-offset-4">Server settings</a>.
					</TypographyMuted>
				)}
				{view.incidents.length === 0 ? (
					<TypographyMuted>No active alerts.</TypographyMuted>
				) : (
					<Table>
						<TableHeader>
							<TableRow>
								<TableHead>Incident</TableHead>
								<TableHead>Detail</TableHead>
								<TableHead>Since</TableHead>
							</TableRow>
						</TableHeader>
						<TableBody>
							{view.incidents.map(incident => (
								<TableRow key={incident.key}>
									<TableCell>{incident.title}</TableCell>
									<TableCell class="whitespace-normal">{incident.detail}</TableCell>
									<TableCell class={cell}>{`${new Date(incident.since).toISOString().slice(0, 19)}Z`}</TableCell>
								</TableRow>
							))}
						</TableBody>
					</Table>
				)}
			</CardContent>
		</Card>
		)
	}
}

// Nothing to show renders nothing: no empty host between the page's sections.
Alerts.attrs = { class: 'contents' }

const Metric = ({ label, value, note, children }: {
	label: string
	value: string
	note?: string
	children?: Children
}) => (
	<Card size="sm">
		<CardHeader>
			<CardDescription>{label}</CardDescription>
			<CardTitle class="text-2xl tabular-nums">{value}</CardTitle>
		</CardHeader>
		<CardContent class="flex flex-col gap-2">
			{note && <span class="text-muted-foreground">{note}</span>}
			{children}
		</CardContent>
	</Card>
)

// The sparkline wears the playa chart family's data-slots, so the preset CSS
// the page already ships animates it for free: the entrance draw, the 300 ms
// morph when a push moves the line. The family itself cannot enter this
// bundle (it carries a positioner the budget bans), so the path is this
// page's own sparkPath over the loader's rings. The xmlns is load-bearing:
// ajo creates elements with `h.xmlns ?? parent namespace`, and a sparkline
// first created by a client re-render (the standard path while the rings
// are young) would otherwise land in the XHTML namespace, present but never
// painted. The round linecap is what turns a neighbourless point into a
// visible dot.
const SPARK_H = 40

const Spark = ({ d, span, stroke }: { d: string; span: number; stroke: string }) => (
	<div data-slot="chart">
		<svg xmlns="http://www.w3.org/2000/svg" viewBox={`0 0 ${span - 1} ${SPARK_H}`} preserveAspectRatio="none" class="h-10 w-full overflow-visible" aria-hidden="true">
			<g data-slot="chart-line">
				<path fill="none" stroke={stroke} stroke-width="1.5" stroke-linecap="round" vector-effect="non-scaling-stroke" pathLength={1} d={d} />
			</g>
		</svg>
	</div>
)

/** The highest value a ring holds, for domains with no natural ceiling. */
const top = (series: (number | null)[]) =>
	series.reduce<number>((max, value) => (value !== null && value > max ? value : max), 0)

/** Four panels, as the Dashboard screen has them: CPU, memory, disk and the Apps running. */
const Metrics = ({ data }: { data: Data }) => {
	const live = data.live
	const cpu = live && live.cpu.length ? live.cpu[live.cpu.length - 1] : null
	const groups = listed(data)
	const stopped = groups ? idle(data, groups) : []

	const spark = live ? {
		cpu: sparkPath(live.cpu, [0, 100], live.span, SPARK_H),
		mem: sparkPath(live.mem, [0, data.memory?.total || top(live.mem) || 1], live.span, SPARK_H),
		// The window the rings actually hold, not their capacity: a process two
		// minutes old says "last 2m", never "last 30m".
		window: duration(Math.max(live.cpu.length, live.mem.length) * live.step),
		step: live.step,
	} : undefined
	const drawn = spark !== undefined && Boolean(spark.cpu || spark.mem)

	return (
		<div class="flex flex-col gap-2">
			{/* Two panels a row on a phone, so the four fit on one screen. */}
			<div class="grid grid-cols-2 gap-4 lg:grid-cols-4">
				<Metric label="CPU busy" value={cpu === null ? DASH : `${cpu.toFixed(1)}%`} note={`${data.load ? `load ${data.load[0]}, ` : ''}${data.cpus ?? DASH} vCPU`}>
					{live && spark?.cpu ? <Spark d={spark.cpu} span={live.span} stroke="var(--chart-1)" /> : null}
				</Metric>
				<Metric label="Memory available" value={data.memory ? bytesApprox(data.memory.available * 1024) : DASH} note={data.memory ? `of ${bytesApprox(data.memory.total * 1024)}` : undefined}>
					{live && spark?.mem ? <Spark d={spark.mem} span={live.span} stroke="var(--chart-2)" /> : null}
				</Metric>
				<Metric label="Disk free" value={data.disk ? bytesApprox(data.disk.free) : DASH} note={data.disk ? `of ${bytesApprox(data.disk.total)}` : undefined} />
				<Metric label="Apps running" value={groups ? `${running(groups)} of ${groups.length}` : DASH} note={stopped.length ? stopped.join(', ') : groups ? 'All running' : undefined} />
			</div>
			{spark && drawn ? (
				<p class="text-xs text-muted-foreground">Last {spark.window}, updated every {spark.step}s</p>
			) : null}
		</div>
	)
}

const Record = ({ data, host }: { data: Data; host: HostRecord }) => (
	<details class="group/record rounded-lg panel">
		<summary class="flex cursor-pointer list-none items-center gap-2 rounded-lg px-4 py-3 text-sm font-medium [&::-webkit-details-marker]:hidden">
			<span aria-hidden="true" class="i-lucide-chevron-right size-4 text-muted-foreground transition-transform group-open/record:rotate-90 motion-reduce:transition-none rtl:-scale-x-100" />
			Boot record
		</summary>
		<div class="flex flex-col gap-4 px-4 pb-4">
			<TypographyMuted>Written once by root at first boot and not checked again. If you changed this host by hand, this table has not noticed.</TypographyMuted>
			<Table>
				<TableHeader>
					<TableRow>
						<TableHead>Field</TableHead>
						<TableHead>Value</TableHead>
					</TableRow>
				</TableHeader>
				<TableBody>
					{FIELDS.map(key => (
						<TableRow key={key}>
							<TableCell class={cell}>{key}</TableCell>
							{/* The one column allowed to wrap: fingerprints and reasons are
							    long, and a full-width table that still truncates its values
							    would be width spent on nothing. */}
							<TableCell class={`${cell} whitespace-normal break-all`}>{field(host, key) || DASH}</TableCell>
						</TableRow>
					))}
				</TableBody>
				<TableCaption>Compare the fingerprint with what your ssh client printed.</TableCaption>
			</Table>
			{data.self && <p class="text-xs text-muted-foreground">Panel process {data.self.name}, {bytesApprox(data.self.rss)}, up {duration(data.self.uptime)}</p>}
		</div>
	</details>
)

export default ({ data }: PageArgs<Data>) => !data ? (
	<main class={frame} aria-busy="true">
		<PageHeader title="Overview">
			<Skeleton class="h-6 w-72" />
		</PageHeader>
		<div class="flex flex-col gap-8">
			<div class="grid grid-cols-2 gap-4 lg:grid-cols-4">{[1, 2, 3, 4].map(slot => <Skeleton key={slot} class="h-36" />)}</div>
			<Skeleton class="h-44" />
		</div>
	</main>
) : (
	<main class={frame}>
		<PageHeader title="Overview">
			<Health data={data} />
		</PageHeader>
		<div class="flex flex-col gap-8">
			{/* The server itself is the operator's: a scoped viewer's payload has
			    no host, so their screen holds only their Apps and incidents. */}
			{data.host && <Banner host={data.host} />}
			<Alerts view={data.alerts} operable={data.operable} ops={data.ops} />
			{data.host && <Metrics data={data} />}
			<div class="grid gap-8 lg:grid-cols-[2fr_1fr]">
				<Section title="Apps">
					<Apps data={data} />
				</Section>
				<Section title="Recent deploys">
					<Deploys data={data} />
				</Section>
			</div>
			{data.undeployed !== undefined && <Undeployed names={data.undeployed} />}
			<Section title="Host activity" lead="The last operations the host carried out, oldest first.">
				<Activity ops={data.ops} />
			</Section>
			{data.host && <Record data={data} host={data.host} />}
		</div>
	</main>
)
