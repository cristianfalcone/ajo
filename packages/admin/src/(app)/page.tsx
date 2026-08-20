// The Host screen. Every value shown here was produced by handler.ts on this
// host, and every absence is an em dash or the literal word the host wrote.
// The live updates ride the kit's own SSE channel — the handler tracks a
// topic, the host's writes and a five-second sampler emit on it, and this
// same markup re-renders with fresh data.
//
// Since phase 4 the screen also carries the panel's first real controls: the
// typed operations column, which exists exactly when the deploy mounted the
// request FIFO. The capability renders; an absent capability does not render
// disabled buttons.

import type { Stateful } from 'ajo'
import { action } from 'ajo-kit/client'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import Button from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import Chip from 'ajo-ui-playa/chip'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCaption, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyH2, TypographyH3, TypographyInlineCode, TypographyMuted, TypographySmall } from 'ajo-ui-playa/typography'
import type { PageArgs } from 'ajo-kit'
import type { AppsRecord } from '../apps'
import { groupApps } from '../group'
import { bytesApprox, duration, mib, publicName, type Data, type HostState } from '../host'
import { sparkPath } from '../metrics'
import { linkStateOf, urlOf, type PortsRecord } from '../ports'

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
	// growth_occurred=no host — which tests/smoke.sh explicitly exercises.
	if (host.record.result !== 'degraded') return null

	// The receipt describes THE BOOT, not the present: a host recovered in
	// place keeps this banner until its next boot re-judges it — say that,
	// instead of guessing about SSH on a host the reader is logged into.
	return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>First boot degraded</AlertTitle>
			<AlertDescription>
				<span>
					The last boot published{' '}
					<TypographyInlineCode>{host.record.reason || DASH}</TypographyInlineCode>. Something in that
					boot did not complete; if it was repaired in place, the verdict stands until a reboot
					re-judges it.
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

// The write half of the panel, when the deploy granted it: the Actions
// column exists exactly when the request FIFO is mounted — the capability
// renders, an absent capability does not render disabled buttons. One
// request rides one id; the result arrives as a projection push and prints
// here, where it was triggered. Nothing retries itself.
const Apps: Stateful<{
	self?: Data['self']
	apps: AppsRecord
	ops?: Data['ops']
	operable?: boolean
	ports?: PortsRecord
	certs?: Data['certs']
	site?: string
}> = function* (args) {

	const operate = action<{ id?: string }>('operate')

	let pending: string | undefined
	let done: { verb: string; app: string; status: string; detail: string } | undefined
	// remove is the one verb behind a typed confirmation: `confirming` names
	// the App whose strip is open, `typed` is what the operator has entered.
	// The server enforces the same match — this state only decides when the
	// danger button unlocks.
	let confirming: string | undefined
	let typed = ''

	const run = async (verb: string, app: string, confirm?: string) => {
		done = undefined
		this.next()
		const sent = await operate.invoke(confirm === undefined ? { verb, app } : { verb, app, confirm })
		if (sent?.id) {
			pending = sent.id
			confirming = undefined
			typed = ''
			this.next()
		}
	}

	const askRemove = (app: string) => {
		confirming = app
		typed = ''
		done = undefined
		this.next()
	}

	const cancelRemove = () => {
		confirming = undefined
		typed = ''
		this.next()
	}

	const dismiss = () => {
		done = undefined
		this.next()
	}

	for (args of this) {
		const { self, apps, ops, operable, ports, certs, site } = args
		const busy = operate.loading || Boolean(pending)
		// A per-render const, so the strip's closures hold a string the type
		// system trusts and the click sends the App the strip was opened for.
		const removing = confirming

		// The projection answering the pending id closes the loop.
		if (pending && ops?.kind === 'ok' && ops.record.id === pending) {
			done = {
				verb: ops.record.verb,
				app: ops.record.app,
				status: ops.record.status,
				detail: ops.record.detail,
			}
			pending = undefined
		}

		// Zero rows is a self-contradiction, not an empty state: a container
		// serving a page that claims no containers. It is never onboarding copy.
		if (!self) {
			yield (
				<Alert variant="danger">
					<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
					<AlertTitle>Inventory contradiction</AlertTitle>
					<AlertDescription>
						This page was served by a process that does not appear in its own inventory.
					</AlertDescription>
				</Alert>
			)
			continue
		}

		const reported = apps.kind === 'ok' ? apps.record.apps : []

		yield (
			<div class="flex flex-col gap-4">
				{operate.error && (
					<Alert variant="danger">
						<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
						<AlertTitle>Not sent</AlertTitle>
						<AlertDescription>{operate.error.message}</AlertDescription>
					</Alert>
				)}
				{pending && !done && (
					<Alert variant="info">
						<span data-slot="alert-icon" class="i-lucide-loader-circle animate-spin" />
						<AlertTitle>Operation in flight</AlertTitle>
						<AlertDescription>
							The host agent has the request; the panel stays usable. The result will land
							here with the next push.
						</AlertDescription>
					</Alert>
				)}
				{done && (
					<Alert variant={done.status === 'ok' ? 'success' : 'danger'}>
						<span
							data-slot="alert-icon"
							class={done.status === 'ok' ? 'i-lucide-check' : 'i-lucide-triangle-alert'}
						/>
						<AlertTitle>
							{done.verb} {done.app} · {done.status}
						</AlertTitle>
						<AlertDescription>
							<span>
								{done.status === 'ok'
									? 'The host confirmed it. The table below already reflects the new state.'
									: `${done.detail || DASH} — nothing was retried on its own.`}
							</span>
							<span class="mt-2 block">
								<Button type="button" size="sm" variant="outline" set:onclick={dismiss}>Dismiss</Button>
							</span>
						</AlertDescription>
					</Alert>
				)}
				{removing && (
					<Alert variant="danger">
						<span data-slot="alert-icon" class="i-lucide-trash-2" />
						<AlertTitle>Remove {removing}</AlertTitle>
						<AlertDescription>
							<span>
								The container is deleted from this host. Its data directory stays, and a later
								deploy under the same name finds it again. Type the App name to confirm.
							</span>
							<span class="mt-2 flex flex-wrap items-center gap-2">
								<input
									type="text"
									class="h-8 w-44 rounded-md border border-input bg-transparent px-2 font-mono text-sm outline-none focus-visible:ring-2"
									placeholder={removing}
									aria-label="Type the App name to confirm removal"
									set:oninput={(event: Event) => {
										typed = (event.currentTarget as HTMLInputElement).value
										this.next()
									}}
								/>
								<Button type="button" size="sm" variant="danger" disabled={busy || typed !== removing}
									set:onclick={() => run('remove', removing, typed)}>Remove</Button>
								<Button type="button" size="sm" variant="outline" set:onclick={cancelRemove}>Cancel</Button>
							</span>
						</AlertDescription>
					</Alert>
				)}
				<AppsTable
					self={self}
					apps={apps}
					reported={reported}
					operable={Boolean(operable)}
					busy={busy}
					run={run}
					remove={askRemove}
					ports={ports}
					certs={certs}
					site={site}
				/>
			</div>
		)
	}
}

const AppsTable = ({ self, apps, reported, operable, busy, run, remove, ports, certs, site }: {
	self: NonNullable<Data['self']>
	apps: AppsRecord
	reported: Extract<AppsRecord, { kind: 'ok' }>['record']['apps']
	operable: boolean
	busy: boolean
	run: (verb: string, app: string) => void
	remove: (app: string) => void
	ports?: PortsRecord
	certs?: Data['certs']
	site?: string
}) => {
	// The port registry's claims, keyed by name. The URL is derived from the
	// claim and the host's public name — nothing per App stores one, and when
	// either half is unknown no URL renders: a guessed address the panel
	// vouches for would be worse than none.
	const claims = ports?.kind === 'ok' ? new Map(ports.record.ports.map(row => [row.app, row.port])) : undefined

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
							{operable && <TableHead class="text-right">Actions</TableHead>}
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
							{operable && <TableCell class="text-right"><TypographyMuted class="text-xs">{DASH}</TypographyMuted></TableCell>}
						</TableRow>
						{/* One row per App: the flat projection folds by the composed-name
						    convention, production speaks for the group, and the rest of the
						    environments live in the App page's Environments tab — a host
						    running previews stops looking like a host running ten apps. */}
						{groupApps(reported).map(group => {
							const production = group.production
							const image = (production ?? group.environments[0].row).image
							return (
								<TableRow key={group.app}>
									<TableCell class={cell}>
										<span class="flex items-center gap-2">
											{/* The name is the door to the detail screen (Overview,
											    Environments, the App's own log). It exists whenever
											    the row does — reading needs no capability. */}
											<a href={`/apps/${group.app}`} class="underline-offset-4 hover:underline">{group.app}</a>
											<TypographyMuted class="text-xs">{image}</TypographyMuted>
											{group.environments.length > 1 && (
												<Chip variant="secondary">{group.environments.length} environments</Chip>
											)}
										</span>
										{(() => {
											const port = claims?.get(group.app)
											const url = urlOf(group.app, port, site)
											if (url === undefined || port === undefined || site === undefined) return undefined
											// A link the panel vouches for has to serve. Until the
											// certs projection says the name does, the URL is words,
											// not a door — the deploy window used to hand out links
											// to nothing (live 2026-08-10).
											return linkStateOf(group.app, port, site, certs ?? { kind: 'missing' }) === 'arriving'
												? (
													<span class="mt-0.5 block text-xs text-muted-foreground">
														{url} <span class="italic">— arriving, not serving yet</span>
													</span>
												)
												: <a href={url} class="mt-0.5 block text-xs text-muted-foreground underline-offset-4 hover:underline">{url}</a>
										})()}
									</TableCell>
									<TableCell>
										{production
											? <Chip variant={production.state === 'running' ? 'success' : 'outline'}>{production.state}</Chip>
											// Staging or previews without a production deploy: the
											// group renders, says exactly what is missing, and its
											// environments stay reachable through the App page.
											: <Chip variant="outline">no production</Chip>}
									</TableCell>
									<TableCell class={cell}>{production ? production.status : DASH}</TableCell>
									{/* v2 of the projection measures RSS and cumulative CPU over
									    the container's own process subtree; a stopped App is an
									    em dash, never a zero. CPU is a total burned since start,
									    deliberately not a rate — one sample cannot honestly rate.
									    The cell is production's own; the other environments carry
									    theirs on the App page. */}
									<TableCell class={`${cell} text-right`}>
										{production?.rss === undefined ? DASH : bytesApprox(production.rss * 1024)}
										{production?.cpu !== undefined && (
											<TypographyMuted class="text-xs">{duration(production.cpu / 100)} cpu</TypographyMuted>
										)}
									</TableCell>
									{operable && (
										<TableCell class="text-right">
											{production ? (
												<span class="inline-flex gap-1.5">
													{production.state === 'running' ? (
														<>
															<Button type="button" size="sm" variant="outline" disabled={busy}
																set:onclick={() => run('restart', group.app)}>Restart</Button>
															<Button type="button" size="sm" variant="outline" disabled={busy}
																set:onclick={() => run('stop', group.app)}>Stop</Button>
														</>
													) : (
														<>
															<Button type="button" size="sm" variant="outline" disabled={busy}
																set:onclick={() => run('start', group.app)}>Start</Button>
															{/* Only a stopped App offers Remove: the agent's bare
															    `podman rm` refuses a running container, so the
															    button mirrors what the host will actually do —
															    and the admin can never remove itself, because it
															    cannot click after its own stop. danger-ghost plus
															    the edge shortcut = the outline look in danger; a
															    text-danger utility over the outline variant would
															    lose to its text-foreground (same-property order). */}
															<Button type="button" size="sm" variant="danger-ghost" class="edge" disabled={busy}
																set:onclick={() => remove(group.app)}>Remove</Button>
														</>
													)}
												</span>
											) : <TypographyMuted class="text-xs">{DASH}</TypographyMuted>}
										</TableCell>
									)}
								</TableRow>
							)
						})}
					</TableBody>
					<TableCaption>{inventoryCaption(apps)}</TableCaption>
				</Table>
			</CardContent>
		</Card>
	)
}

// The watchdog card: what the evaluator sees and what the channel did with
// it. Mail leaves on transitions only — the Owner declined a daily heartbeat
// — so this card is where a broken channel becomes visible: the last send's
// outcome wears its classified code, and an unconfigured channel says so
// instead of pretending mail could leave.
const Alerts: Stateful<{ view?: Data['alerts']; operable?: boolean }> = function* (args) {

	const operate = action<{ id?: string }>('operate')
	let applying = false

	// The one host-scoped verb: upgrade exactly the packages the security
	// projection names, on the Owner's click. The button exists only where
	// the operator's channel travels — a scoped viewer's card never has it.
	const apply = async () => {
		applying = true
		this.next()
		try {
			await operate.invoke({ verb: 'update', app: 'host' })
		} finally {
			applying = false
			this.next()
		}
	}

	for (args of this) {
		const { view, operable } = args
		if (!view) {
			yield null
			continue
		}

		yield (
		<Card>
			<CardHeader>
				<CardTitle>Alerts</CardTitle>
				<CardDescription>
					mail on transitions: something breaks, one message; it recovers, one more — silence in between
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
				{view.channel === 'unconfigured' && (
					<TypographyMuted class="text-xs">
						No mail leaves this host. Set up the channel in{' '}
						<a href="/config" class="underline-offset-4 hover:underline">Configuration</a>
						{' '}— provider key, sender and recipient, with a probe mail to verify it —
						and incidents will reach your inbox from then on.
					</TypographyMuted>
				)}
				{view.incidents.length === 0 ? (
					<TypographyMuted class="text-xs">
						Nothing observed wrong right now. When something breaks, it lands here and in the inbox.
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
	['App data backups', 'The account database already exports through a sealed ajo artifact and verifies off-host. App data has no backup yet; that debt (L3) has a written trigger.'],
	['Metrics history', 'The sparklines above hold 30 minutes in process memory and die with it. Nothing persists a series.'],
]

// No reload control anywhere: every number arrives by push, and the shell's
// freshness chip is what reports the stream's health. A refresh button would
// admit distrust of the stream instead of showing it.
//
// The one navigation frame that arrives empty renders as a skeleton of this
// screen's real shape — never as em dashes, which would claim the host
// reported absence when nothing has been asked yet. `!data` alone, not
// `loading && !data`: hydration and navigation both pass frames where
// loading already reads false while no payload has landed (the "No boot
// record" flash, seen live 2026-08-06), and an absent payload is never a
// report the host made.
export default ({ data }: PageArgs<Data>) => !data ? (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8" aria-busy="true">
		<div class="flex flex-col gap-2">
			<Skeleton class="h-8 w-32" />
			<Skeleton class="h-4 w-80" />
		</div>
		<div class="grid gap-4 sm:grid-cols-2 lg:grid-cols-5">
			{[1, 2, 3, 4, 5].map(slot => <Skeleton key={`s${slot}`} class="h-28" />)}
		</div>
		<Skeleton class="h-72" />
		<Skeleton class="h-44" />
	</main>
) : (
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

		<Apps
			self={data?.self}
			apps={data?.apps ?? { kind: 'missing' }}
			ops={data?.ops}
			operable={data?.operable}
			ports={data?.ports}
			certs={data?.certs}
			site={data && data.host.kind === 'ok' ? publicName(data.host.record.hostname) : undefined}
		/>

		<Alerts view={data?.alerts} operable={data?.operable} />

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
					<TypographyInlineCode>/ajo/state/ports/ports.tsv</TypographyInlineCode>{' '}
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
