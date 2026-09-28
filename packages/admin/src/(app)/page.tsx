// Render host state and correlate operator requests with host results.

import type { Stateful } from 'ajo'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { Chip } from 'ajo-ui-playa/chip'
import { Input } from 'ajo-ui-playa/input'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCaption, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyH2, TypographyInlineCode, TypographyMuted, TypographySmall } from 'ajo-ui-playa/typography'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { groupApps } from '../group'
import { bytesApprox, duration, FIELDS, mib, type Data, type HostRecord, type HostState } from '../host'
import { sparkPath } from '../metrics'
import { linkStateOf, urlOf } from '../ports'
import { operation } from '../operation'

const DASH = '—'

const cell = 'font-mono text-xs'

const field = (host: HostRecord, key: keyof HostState) => host.kind === 'ok' ? host.record[key] : DASH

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
	// growth_occurred=no host — which tests/smoke.sh explicitly exercises.
	if (host.record.result !== 'degraded') return null

	// The receipt describes THE BOOT, not the present: a host recovered in
	// place keeps this banner until its next boot re-judges it — say that,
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

const Apps = ({ data }: { data: Data }) => {
	const apps = data.apps
	if (!apps || apps.kind !== 'ok' || apps.record.result !== 'ready') return (
		<Card><CardHeader><CardTitle>Apps unavailable</CardTitle><CardDescription>The server has not provided a current App list. It will update automatically.</CardDescription></CardHeader></Card>
	)
	const groups = groupApps(apps.record.rows)
	const site = data.site
	const claims = data.ports?.kind === 'ok' ? new Map(data.ports.record.rows.map(row => [row.app, row.port])) : undefined
	return groups.length === 0 ? (
		<Card><CardHeader><CardTitle>No Apps yet</CardTitle><CardDescription>Deploy your first App with the Ajo CLI. It will appear here automatically.</CardDescription></CardHeader></Card>
	) : (
		<div class="grid gap-4 sm:grid-cols-2" aria-label="Apps">
			{groups.map(group => {
				const production = group.production
				const port = claims?.get(group.app)
				const url = urlOf(group.app, port, site)
				const serving = port !== undefined && site && linkStateOf(group.app, port, site, data.certs ?? { kind: 'missing' }) === 'ready'
				return <Card key={group.app}>
					<CardHeader>
						<div class="flex items-center justify-between gap-3">
							<CardTitle><a href={`/apps/${group.app}`} class="underline-offset-4 hover:underline">{group.app}</a></CardTitle>
							<Chip variant={production?.state === 'running' ? 'success' : 'outline'}>{production?.state ?? 'No production'}</Chip>
						</div>
						<CardDescription class="break-all">{url ?? 'Address not available yet'}</CardDescription>
					</CardHeader>
					<CardContent class="flex flex-wrap items-center justify-between gap-4">
						<p class="text-sm text-muted-foreground">{group.environments.length} {group.environments.length === 1 ? 'environment' : 'environments'}{production?.rss !== undefined && <> · {bytesApprox(production.rss * 1024)}</>}</p>
						<div class="flex items-center gap-4 text-sm font-medium">
							{serving && <a href={url} target="_blank" rel="noopener noreferrer" class="text-muted-foreground hover:text-foreground">Open ↗</a>}
							<a href={`/apps/${group.app}`} class="underline-offset-4 hover:underline">Manage →</a>
						</div>
					</CardContent>
				</Card>
			})}
		</div>
	)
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
					<label class="grid min-w-44 flex-1 gap-1.5 text-sm font-medium" for="prepare-name">App name
						<Input id="prepare-name" name="name" required maxlength={32} autocomplete="off" placeholder="notes" disabled={prepare.loading} />
					</label>
					<Button type="submit" size="sm" disabled={prepare.loading}>Set secrets</Button>
				</form>
				{prepare.error && <Alert variant="danger"><AlertTitle>Name not accepted</AlertTitle><AlertDescription>{prepare.error.message}</AlertDescription></Alert>}
			</CardContent>
		</Card>
	)
}

const Alerts: Stateful<{ view?: Data['alerts']; operable?: boolean; ops?: Data['ops'] }> = function* (args) {

	// The host bounds execution to five minutes; allow its next push before
	// reporting that completion could not be confirmed.
	const ops = operation(this, { timeout: 310_000 })

	// The one host-scoped verb: upgrade exactly the packages the security
	// projection names, on the Owner's click. The button exists only where
	// the operator's channel travels — a scoped viewer's card never has it.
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
					<TypographyMuted class="text-xs">
Enable email notifications in <a href="/config" class="underline">Server settings</a>.
					</TypographyMuted>
				)}
				{view.incidents.length === 0 ? (
					<TypographyMuted class="text-xs">
						No active alerts.
					</TypographyMuted>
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
									<TableCell class={cell}>{incident.title}</TableCell>
									<TableCell class={`${cell} whitespace-normal`}>{incident.detail}</TableCell>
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

const Metric = ({ label, value, sub, note, children }: {
	label: string
	value: string
	sub?: string
	note?: string
	children?: unknown
}) => (
	<Card size="sm">
		<CardHeader>
			<CardDescription>{label}</CardDescription>
			<CardTitle class="font-mono text-lg">{value}</CardTitle>
			{sub ? <TypographyMuted class="font-mono text-xs">{sub}</TypographyMuted> : null}
			{note ? <CardDescription>{note}</CardDescription> : null}
			{children}
		</CardHeader>
	</Card>
)

// The sparkline wears the playa chart family's data-slots, so the preset CSS
// the page already ships animates it for free: the entrance draw, the 300 ms
// morph when a push moves the line. The family itself cannot enter this
// bundle — it carries a positioner the budget bans — so the path is this
// page's own sparkPath over the loader's rings. The xmlns is load-bearing:
// ajo creates elements with `h.xmlns ?? parent namespace`, and a sparkline
// first created by a client re-render — the standard path while the rings
// are young — would otherwise land in the XHTML namespace, present but never
// painted. The round linecap is what turns a neighbourless point into a
// visible dot.
const SPARK_H = 40

const Spark = ({ d, span, stroke }: { d: string; span: number; stroke: string }) => (
	<div data-slot="chart" class="pt-1">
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

const Host = ({ data }: { data?: Data }) => {
	const live = data?.live
	const cpu = live && live.cpu.length ? live.cpu[live.cpu.length - 1] : null
	const size = data?.host ? field(data.host, 'filesystem_size_bytes') : DASH

	const spark = live ? {
		cpu: sparkPath(live.cpu, [0, 100], live.span, SPARK_H),
		mem: sparkPath(live.mem, [0, data?.memory?.total || top(live.mem) || 1], live.span, SPARK_H),
		load: sparkPath(live.load, [0, Math.max(data?.cpus ?? 1, Math.ceil(top(live.load)))], live.span, SPARK_H),
		// The window the rings actually hold, not their capacity: a process two
		// minutes old says "last 2m", never "last 30m".
		window: duration(Math.max(live.cpu.length, live.mem.length, live.load.length) * live.step),
		step: live.step,
	} : undefined
	const drawn = spark !== undefined && Boolean(spark.cpu || spark.mem || spark.load)

	return (
		<div class="flex flex-col gap-4">
			{/* Five boxes, one desktop row: each stat is narrow enough that two
			    rows would be width spent on nothing. Two columns on small
			    screens; the sparklines ride only the three sampled ones. */}
			<div class="grid gap-4 sm:grid-cols-2 lg:grid-cols-5">
				<Metric
					label="CPU busy"
					value={cpu === null ? DASH : `${cpu.toFixed(1)}%`}
					note={`across ${data?.cpus ?? DASH} vCPU`}
				>
					{live && spark?.cpu ? <Spark d={spark.cpu} span={live.span} stroke="var(--chart-1)" /> : null}
				</Metric>
				<Metric
					label="Memory available"
					value={data?.memory ? `${mib(data.memory.available)} MiB` : DASH}
					note={data?.memory ? `available of ${mib(data.memory.total)} MiB` : undefined}
				>
					{live && spark?.mem ? <Spark d={spark.mem} span={live.span} stroke="var(--chart-2)" /> : null}
				</Metric>
				<Metric
					label="Load"
					value={data?.load ? data.load.join(' ') : DASH}
					note={`1 / 5 / 15 min · ${data?.cpus ?? DASH} vCPU`}
				>
					{live && spark?.load ? <Spark d={spark.load} span={live.span} stroke="var(--chart-3)" /> : null}
				</Metric>
				<Metric
					label="Host uptime"
					value={data?.uptime === undefined ? DASH : duration(data.uptime)}
					note="since boot"
				/>
				<Metric
					label="Root filesystem"
					value={size}
					sub={/^[0-9]+$/.test(size) ? `≈ ${bytesApprox(Number(size))}` : undefined}
					note="size at first boot"
				/>
			</div>
			{spark && drawn ? (
				<TypographyMuted class="text-xs">
					Last {spark.window} · updated every {spark.step}s
				</TypographyMuted>
			) : null}
		</div>
	)
}

const Record = ({ host }: { host: HostRecord }) => (
	<Card>
		<CardHeader>
			<CardTitle>Identity</CardTitle>
			<CardDescription>Startup details for troubleshooting.</CardDescription>
		</CardHeader>
		<CardContent class="flex flex-col gap-3">
			<Table>
				<TableHeader>
					<TableRow>
						<TableHead>Field</TableHead>
						<TableHead>Value</TableHead>
						<TableHead>Evidence</TableHead>
					</TableRow>
				</TableHeader>
				<TableBody>
					{FIELDS.map(key => (
						<TableRow key={key}>
							<TableCell class={cell}>{key}</TableCell>
							{/* The one column allowed to wrap: fingerprints and reasons are
							    long, and a full-width table that still truncates its values
							    would be width spent on nothing. The recipe's nowrap lives in
							    the shortcuts layer, so the utility wins. */}
							<TableCell class={`${cell} whitespace-normal break-all`}>{field(host, key) || DASH}</TableCell>
							<TableCell><Chip variant="secondary">boot record</Chip></TableCell>
						</TableRow>
					))}
				</TableBody>
				<TableCaption>
					Written once by root at first boot and not re-checked. If you have changed this host by hand,
					this table has not noticed.
				</TableCaption>
			</Table>
			<TypographySmall>Compare this with what your ssh client printed.</TypographySmall>
		</CardContent>
	</Card>
)

export default ({ data }: PageArgs<Data>) => !data ? (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8" aria-busy="true">
		<Skeleton class="h-8 w-32" />
		<div class="grid gap-4 sm:grid-cols-2">{[1, 2].map(slot => <Skeleton key={slot} class="h-44" />)}</div>
	</main>
) : (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
		<header>
			<TypographyH2 class="border-b-0">Apps</TypographyH2>
			<TypographyMuted>{data.host?.kind === 'ok' ? data.host.record.hostname : 'Your applications'}</TypographyMuted>
		</header>
		{/* The server itself is the operator's: a scoped viewer's payload has
		    no host, so their screen holds only their Apps and incidents. */}
		{data.host && <Banner host={data.host} />}
		<Alerts view={data.alerts} operable={data.operable} ops={data.ops} />
		<Apps data={data} />
		{data.undeployed !== undefined && <Undeployed names={data.undeployed} />}
		{data.host && (
			<details class="rounded-lg border bg-card p-5">
				<summary class="cursor-pointer text-sm font-medium">Server details</summary>
				<div class="mt-5 flex flex-col gap-6">
					<Host data={data} />
					<Record host={data.host} />
					{data.self && <TypographyMuted class="text-xs">Panel process: {data.self.name} · {bytesApprox(data.self.rss)} · up {duration(data.self.uptime)}</TypographyMuted>}
				</div>
			</details>
		)}
	</main>
)
