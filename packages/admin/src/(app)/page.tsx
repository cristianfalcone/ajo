// The Apps screen. Rendering only — no filesystem, no process, no computation
// beyond formatting. Every value shown here was produced by handler.ts on this
// host, and every absence is an em dash or the literal word the host wrote.
//
// There is no onclick anywhere in this file, and no client code of its own:
// the live updates ride the kit's own SSE channel — the handler tracks a topic,
// the host's writes and a five-second sampler emit on it, and this same
// component re-renders with fresh data. Every control stays an anchor.

import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import Chip from 'ajo-ui-playa/chip'
import { Table, TableBody, TableCaption, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyH2, TypographyH3, TypographyInlineCode, TypographyMuted, TypographySmall } from 'ajo-ui-playa/typography'
import type { PageArgs } from 'ajo-kit'
import type { AppsRecord } from '../apps'
import { bytesApprox, duration, mib, type Data, type HostState } from '../host'
import { sparkPath } from '../metrics'

const DASH = '—'

const cell = 'font-mono text-xs'

const field = (host: Data['host'], key: keyof HostState) => host.kind === 'ok' ? host.record[key] : DASH

const Banner = ({ host }: { host: Data['host'] }) => {
	if (host.kind === 'missing') return (
		<Alert variant="warning">
			<span data-slot="alert-icon" class="i-lucide-file-question" />
			<AlertTitle>No boot record</AlertTitle>
			{/* One child per row: the description slot is a grid, so a sentence
			    mixing text and inline code must travel as a single span or the
			    grid splits it into stacked lines. */}
			<AlertDescription>
				<span>
					Nothing readable at <TypographyInlineCode>/ajo/state/host.tsv</TypographyInlineCode>. Either this
					process is not running on an Ajo host, or the state mount is absent. Host identity fields below
					render as an em dash.
				</span>
			</AlertDescription>
		</Alert>
	)

	if (host.kind === 'invalid') return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>Unrecognized boot record</AlertTitle>
			<AlertDescription>
				<span>
					Expected <TypographyInlineCode>ajo.hostimage.state/v1</TypographyInlineCode>, found{' '}
					<TypographyInlineCode>{host.schema || DASH}</TypographyInlineCode>. Every record field is treated
					as absent.
				</span>
			</AlertDescription>
		</Alert>
	)

	// A ready host gets no banner. An alert congratulating a host on being normal
	// is noise, and prose composed from the record would be wrong on a legal
	// growth_occurred=no host — which test/smoke.sh explicitly exercises.
	if (host.record.result !== 'degraded') return null

	return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>First boot degraded</AlertTitle>
			<AlertDescription>
				<span>
					<TypographyInlineCode>{host.record.reason || DASH}</TypographyInlineCode> This host never published
					a ready receipt. SSH access may be missing.
				</span>
			</AlertDescription>
		</Alert>
	)
}

const inventoryCaption = (apps: AppsRecord) => {
	if (apps.kind === 'missing') return (
		'No apps projection yet: the host writes /ajo/state/apps/apps.tsv once a minute. ' +
		'Until its first write, this page reports only itself.'
	)
	if (apps.kind === 'invalid') return (
		`Unrecognized apps projection (${apps.schema || DASH}); the inventory is treated as absent.`
	)
	if (apps.record.result === 'degraded') return (
		`The host apps projection is degraded: ${apps.record.reason || DASH}. This page reports only itself.`
	)
	return (
		'The self row is this process seen from inside; the rest is what podman reported to the host ' +
		'apps projection, rewritten once a minute.'
	)
}

const Apps = ({ self, apps }: { self?: Data['self']; apps: AppsRecord }) => {
	// Zero rows is a self-contradiction, not an empty state: a container serving
	// a page that claims no containers. It is never onboarding copy.
	if (!self) return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>Inventory contradiction</AlertTitle>
			<AlertDescription>
				This page was served by a process that does not appear in its own inventory.
			</AlertDescription>
		</Alert>
	)

	const reported = apps.kind === 'ok' ? apps.record.apps : []

	return (
		<Card>
			<CardHeader>
				<CardTitle>Running</CardTitle>
				<CardDescription>this process, and what the host reports</CardDescription>
			</CardHeader>
			<CardContent>
				<Table>
					<TableHeader>
						<TableRow>
							<TableHead>App</TableHead>
							<TableHead>State</TableHead>
							<TableHead>Up</TableHead>
							<TableHead class="text-right">RSS</TableHead>
						</TableRow>
					</TableHeader>
					<TableBody>
						<TableRow>
							<TableCell class={cell}>
								<span class="flex items-center gap-2">
									{self.name}
									<Chip variant="secondary">self</Chip>
								</span>
							</TableCell>
							<TableCell><Chip variant="success">running</Chip></TableCell>
							<TableCell class={cell}>{duration(self.uptime)}</TableCell>
							<TableCell class={`${cell} text-right`}>
								{bytesApprox(self.rss)}
								<TypographyMuted class="text-xs">{Math.round(self.rss / 1024)} KiB</TypographyMuted>
							</TableCell>
						</TableRow>
						{reported.map(app => (
							<TableRow>
								<TableCell class={cell}>
									<span class="flex items-center gap-2">
										{app.name}
										<TypographyMuted class="text-xs">{app.image}</TypographyMuted>
									</span>
								</TableCell>
								<TableCell>
									<Chip variant={app.state === 'running' ? 'success' : 'outline'}>{app.state}</Chip>
								</TableCell>
								<TableCell class={cell}>{app.status}</TableCell>
								<TableCell class={`${cell} text-right`}>{DASH}</TableCell>
							</TableRow>
						))}
					</TableBody>
					<TableCaption>{inventoryCaption(apps)}</TableCaption>
				</Table>
			</CardContent>
		</Card>
	)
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
	const size = data ? field(data.host, 'filesystem_size_bytes') : DASH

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
					Sparklines: last {spark.window}, {spark.step} s samples, held in this process's memory and
					gone with it.
				</TypographyMuted>
			) : null}
		</div>
	)
}

const Withheld = ({ name, why }: { name: string; why: string }) => (
	<TableRow>
		<TableCell class={cell}>{name}</TableCell>
		<TableCell class={`${cell} whitespace-normal`}>
			withheld
			<TypographyMuted class="text-xs">{why}</TypographyMuted>
		</TableCell>
		<TableCell><Chip variant="outline">withheld</Chip></TableCell>
	</TableRow>
)

const RECORD_FIELDS: (keyof HostState)[] = [
	'result',
	'host_key_type',
	'host_key_fingerprint',
	'dmi_vendor',
	'hostname',
	'authorized_key_count',
	'growth_occurred',
	'filesystem_size_bytes',
	'reason',
]

const Record = ({ host }: { host: Data['host'] }) => (
	<Card>
		<CardHeader>
			<CardTitle>Identity</CardTitle>
			<CardDescription>ajo.hostimage.state/v1 — nothing here is editable from this panel</CardDescription>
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
					{RECORD_FIELDS.map(key => (
						<TableRow>
							<TableCell class={cell}>{key}</TableCell>
							{/* The one column allowed to wrap: fingerprints and reasons are
							    long, and a full-width table that still truncates its values
							    would be width spent on nothing. The recipe's nowrap lives in
							    the shortcuts layer, so the utility wins. */}
							<TableCell class={`${cell} whitespace-normal break-all`}>{field(host, key) || DASH}</TableCell>
							<TableCell><Chip variant="secondary">boot record</Chip></TableCell>
						</TableRow>
					))}
					<Withheld name="machine_id" why="left out of the projection artifact on purpose: a stable host fingerprint never reaches a tenant mount" />
					<Withheld name="instance_id" why="left out of the projection artifact on purpose: the provider's object id stays with the host" />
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

// What stands where a Deploy button would go: the same information, told the
// true way. It is also the roadmap, and later the navigation — each row flips
// from a chip to an anchor as its capability lands, and the section shrinks as
// the product grows.
const ABSENT: [string, string][] = [
	['Deploy', 'Deploy happens over SSH today (kit deploy). This page cannot start or stop anything.'],
	['App registry', 'No App has a name, an owner, or a desired state.'],
	['Domains', DASH],
	['App data backups', 'The account database already exports verified (backup.mjs, an operator runbook). App data has no backup yet; that debt (L3) has a written trigger.'],
	['Metrics history', 'The sparklines above hold 30 minutes in process memory and die with it. Nothing persists a series.'],
]

// No reload control anywhere: every number arrives by push, and the shell's
// freshness chip is what reports the stream's health. A refresh button would
// admit distrust of the stream instead of showing it.
export default ({ data }: PageArgs<Data>) => (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
		<header class="flex items-start justify-between gap-4">
			<div>
				{/* border-b-0 outsorts the recipe's border-b: panel titles
				    separate by space, not by rule. Same override on every page. */}
				<TypographyH2 class="border-b-0">Host</TypographyH2>
				<TypographyMuted>
					{data && data.host.kind === 'ok'
						? `${data.host.record.hostname} · ${data.host.record.dmi_vendor} · one host, Apps in rootless containers`
						: 'host identity unavailable'}
				</TypographyMuted>
			</div>
			{data && data.host.kind === 'ok'
				? <Chip variant={data.host.record.result === 'ready' ? 'success' : 'danger'}>{data.host.record.result}</Chip>
				: null}
		</header>

		<Banner host={data?.host ?? { kind: 'missing' }} />

		<Host data={data} />

		<Record host={data?.host ?? { kind: 'missing' }} />

		<Apps self={data?.self} apps={data?.apps ?? { kind: 'missing' }} />

		<TypographyH3>Not running</TypographyH3>
		<Table>
			<TableHeader>
				<TableRow>
					<TableHead>Capability</TableHead>
					<TableHead>State</TableHead>
					<TableHead>Note</TableHead>
				</TableRow>
			</TableHeader>
			<TableBody>
				{ABSENT.map(([capability, note]) => (
					<TableRow>
						<TableCell>{capability}</TableCell>
						<TableCell><Chip variant="outline">absent</Chip></TableCell>
						<TableCell class="text-xs">{note}</TableCell>
					</TableRow>
				))}
			</TableBody>
		</Table>

		<footer>
			{/* Muted prose, not a Small label: the small recipe carries
			    leading-none for single-line labels, and this runs to several
			    wrapped lines with inline code aboard. */}
			<TypographyMuted class="leading-relaxed">
				<span class="block">
					<TypographyInlineCode>/ajo/state/host.tsv</TypographyInlineCode>{' '}
					<TypographyInlineCode>/ajo/state/apps/apps.tsv</TypographyInlineCode>{' '}
					<TypographyInlineCode>/proc/meminfo</TypographyInlineCode>{' '}
					<TypographyInlineCode>/proc/stat</TypographyInlineCode>{' '}
					<TypographyInlineCode>/proc/uptime</TypographyInlineCode>{' '}
					<TypographyInlineCode>/proc/loadavg</TypographyInlineCode>{' '}
					<TypographyInlineCode>/proc/cpuinfo</TypographyInlineCode>{' '}
					<TypographyInlineCode>this process</TypographyInlineCode>
				</span>
				<span class="mt-2 block">
					Every value above was computed on this host. The boot record was written by root at first boot;
					this page reads a projection of it and cannot verify it against the original. Nothing here is
					signed.
				</span>
			</TypographyMuted>
		</footer>
	</main>
)
