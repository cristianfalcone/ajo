// The Apps screen. Rendering only — no filesystem, no process, no computation
// beyond formatting. Every value shown here was produced by handler.ts on this
// host, and every absence is an em dash or the literal word the host wrote.
//
// There is no onclick anywhere in this file. ajo/html drops every `set:*` key
// during SSR and this page is not hydrated, so a handler attached to a control
// would render dead. Every control is an anchor.

import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import Button from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import Chip from 'ajo-ui-playa/chip'
import { Separator } from 'ajo-ui-playa/separator'
import { Table, TableBody, TableCaption, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyH2, TypographyH3, TypographyInlineCode, TypographyMuted, TypographySmall } from 'ajo-ui-playa/typography'
import type { PageArgs } from 'ajo-kit'
import { bytesApprox, duration, mib, type Data, type HostState } from './host'

const DASH = '—'

const cell = 'font-mono text-xs'

const field = (host: Data['host'], key: keyof HostState) => host.kind === 'ok' ? host.record[key] : DASH

const Banner = ({ host }: { host: Data['host'] }) => {
	if (host.kind === 'missing') return (
		<Alert variant="warning">
			<span data-slot="alert-icon" class="i-lucide-file-question" />
			<AlertTitle>No boot record</AlertTitle>
			<AlertDescription>
				Nothing readable at <TypographyInlineCode>/ajo/state/host.tsv</TypographyInlineCode>. Either this
				process is not running on an Ajo host, or the state mount is absent. Host identity fields below
				render as an em dash.
			</AlertDescription>
		</Alert>
	)

	if (host.kind === 'invalid') return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>Unrecognized boot record</AlertTitle>
			<AlertDescription>
				Expected <TypographyInlineCode>ajo.hostimage.state/v1</TypographyInlineCode>, found{' '}
				<TypographyInlineCode>{host.schema || DASH}</TypographyInlineCode>. Every record field is treated
				as absent.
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
				<TypographyInlineCode>{host.record.reason || DASH}</TypographyInlineCode> This host never published
				a ready receipt. SSH access may be missing.
			</AlertDescription>
		</Alert>
	)
}

const Apps = ({ self }: { self?: Data['self'] }) => {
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

	return (
		<Card>
			<CardHeader>
				<CardTitle>Running</CardTitle>
				<CardDescription>this process</CardDescription>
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
					</TableBody>
					<TableCaption>
						One row: the process serving this page. Its state is running by construction. Other containers
						become visible when a host-side snapshot producer exists; none does today.
					</TableCaption>
				</Table>
			</CardContent>
		</Card>
	)
}

const Metric = ({ label, value, sub, note }: { label: string; value: string; sub?: string; note?: string }) => (
	<Card size="sm">
		<CardHeader>
			<CardDescription>{label}</CardDescription>
			<CardTitle class="font-mono text-lg">{value}</CardTitle>
			{sub ? <TypographyMuted class="font-mono text-xs">{sub}</TypographyMuted> : null}
			{note ? <CardDescription>{note}</CardDescription> : null}
		</CardHeader>
	</Card>
)

const Host = ({ data }: { data?: Data }) => {
	const size = data ? field(data.host, 'filesystem_size_bytes') : DASH

	return (
		<div class="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
			<Metric
				label="Memory available"
				value={data?.memory ? `${mib(data.memory.available)} MiB` : DASH}
				note={data?.memory ? `available of ${mib(data.memory.total)} MiB` : undefined}
			/>
			<Metric
				label="Load"
				value={data?.load ? data.load.join(' ') : DASH}
				note={`1 / 5 / 15 min · ${data?.cpus ?? DASH} vCPU`}
			/>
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
	)
}

const Withheld = ({ name, why }: { name: string; why: string }) => (
	<TableRow>
		<TableCell class={cell}>{name}</TableCell>
		<TableCell class={cell}>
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
			<CardTitle>Boot record</CardTitle>
			<CardDescription>ajo.hostimage.state/v1</CardDescription>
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
							<TableCell class={cell}>{field(host, key) || DASH}</TableCell>
							<TableCell><Chip variant="secondary">boot record</Chip></TableCell>
						</TableRow>
					))}
					<Withheld name="machine_id" why="stable host fingerprint; this page has no auth" />
					<Withheld name="instance_id" why="DigitalOcean API object id; this page has no auth" />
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
	['Ingress', 'nginx is installed and in no runlevel. You reached this page on :8080 directly.'],
	['TLS', 'This page is http. Do not send it anything you would not shout.'],
	['Container inventory', 'Podman works on this host. There is no snapshot producer, so this page reports only itself.'],
	['Deploy', 'Deploy happens over SSH today. There is no control plane.'],
	['App registry', 'No App has a name, an owner, or a desired state.'],
	['Domains', DASH],
	['Backups', DASH],
	['Metrics history', 'Nothing on this host stores a time series.'],
	['Auth', 'Which is why machine_id and instance_id are withheld above.'],
]

export default ({ data }: PageArgs<Data>) => (
	<main class="mx-auto flex max-w-3xl flex-col gap-6 px-6 py-10">
		<header class="flex items-start justify-between gap-4">
			<div>
				<TypographyH2>Apps</TypographyH2>
				<TypographyMuted>
					{data && data.host.kind === 'ok'
						? `${data.host.record.hostname} · ${data.host.record.dmi_vendor}`
						: 'host identity unavailable'}
				</TypographyMuted>
			</div>
			<div class="flex items-center gap-2">
				{data && data.host.kind === 'ok'
					? <Chip variant={data.host.record.result === 'ready' ? 'success' : 'danger'}>{data.host.record.result}</Chip>
					: null}
				<Button as="a" href="/" size="sm" variant="outline">Reload</Button>
			</div>
		</header>

		<Banner host={data?.host ?? { kind: 'missing' }} />

		<Apps self={data?.self} />

		<Separator />

		<Host data={data} />

		<Record host={data?.host ?? { kind: 'missing' }} />

		<Separator />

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
			<TypographySmall class="text-muted-foreground">
				<span class="block">
					<TypographyInlineCode>/ajo/state/host.tsv</TypographyInlineCode>{' '}
					<TypographyInlineCode>/proc/meminfo</TypographyInlineCode>{' '}
					<TypographyInlineCode>/proc/uptime</TypographyInlineCode>{' '}
					<TypographyInlineCode>/proc/loadavg</TypographyInlineCode>{' '}
					<TypographyInlineCode>/proc/cpuinfo</TypographyInlineCode>{' '}
					<TypographyInlineCode>this process</TypographyInlineCode>
				</span>
				<span class="block">
					Every value above was computed on this host. The boot record was written by root at first boot;
					this page reads a projection of it and cannot verify it against the original. Nothing here is
					signed.
				</span>
			</TypographySmall>
		</footer>
	</main>
)
