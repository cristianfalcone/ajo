// The App detail screen: what the host reports about ONE App, and the log
// conmon wrote for it. Two tabs as a pill group — the playa tabs family is
// not admitted to the budget, and two buttons flipping generator state need
// no positioner. Every absence renders as the words for that absence; the
// log is the App's own output, shown verbatim and never interpreted.

import type { Stateful } from 'ajo'
import { action } from 'ajo-kit/client'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import Button from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import Chip from 'ajo-ui-playa/chip'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyH2, TypographyInlineCode, TypographyMuted } from 'ajo-ui-playa/typography'
import type { PageArgs } from 'ajo-kit'
import { baseOf, groupApps, type Track } from '../../../group'
import { bytesApprox, duration } from '../../../host'
import { linkStateOf, urlOf } from '../../../ports'
import { matchLines, type LogLine, type LogView } from '../../../logs'
import type { UsageRow } from '../../../usage'
import type { Detail } from './handler'

const DASH = '—'

const cell = 'font-mono text-xs'

const kib = (bytes: number) => `${Math.max(1, Math.round(bytes / 1024))} KiB`

const stamp = (epoch?: number) => epoch === undefined ? DASH : `${new Date(epoch * 1000).toISOString().slice(0, 19)}Z`

// What the inventory has to say about this one name, reduced to a row or the
// reason there is none. A missing row is not an error page: the log file can
// outlive the container (that is the point of the pinned path), so a removed
// App's post-mortem still renders below.
const rowOf = (data: Detail) =>
	data.apps.kind === 'ok' ? data.apps.record.apps.find(app => app.name === data.name) : undefined

const inventoryNote = (data: Detail) => {
	if (data.apps.kind === 'missing') return 'No apps projection yet: the host has not written its first inventory.'
	if (data.apps.kind === 'invalid') return `Unrecognized apps projection (${data.apps.schema || DASH}); the inventory is treated as absent.`
	if (data.apps.record.result === 'degraded') return `The host apps projection is degraded: ${data.apps.record.reason || DASH}.`
	if (!rowOf(data)) return 'Not in the host inventory: no container of this name is reported. If it was removed, the log below is its post-mortem.'
	return undefined
}

const Line = ({ line }: { line: LogLine }) => (
	<div class="flex gap-3 whitespace-pre-wrap break-all">
		<span class="shrink-0 select-none text-muted-foreground">{line.time ? line.time.slice(11, 19) : '··:··:··'}</span>
		<span class={line.stream === 'stderr' ? 'text-danger' : undefined}>{line.text}</span>
	</div>
)

const LogPanel = ({ log, paused, query }: { log: LogView; paused: boolean; query: string }) => {
	if (log.kind === 'missing') return (
		<Alert variant="warning">
			<span data-slot="alert-icon" class="i-lucide-file-question" />
			<AlertTitle>No log file</AlertTitle>
			<AlertDescription>
				<span>
					Nothing readable at this App's log leaf. Either the App was deployed before the host
					pinned its logs, or this panel's deploy did not mount the logs tree.
				</span>
			</AlertDescription>
		</Alert>
	)

	const searching = query.trim() !== ''
	const shown = matchLines(log.lines, query)

	return (
		<Card>
			<CardHeader>
				<CardTitle>Log</CardTitle>
				<CardDescription>
					{searching
						? `${shown.length} of ${log.lines.length} retained lines match — search covers what is in view, never the file`
						: `${log.lines.length} lines in view · ${kib(log.bytes)} on disk · one file, truncated in place when it reaches its cap — what rotated away is gone, not hidden`}
				</CardDescription>
			</CardHeader>
			<CardContent>
				<div class="max-h-96 overflow-y-auto rounded-md border border-input p-3 font-mono text-xs leading-relaxed" aria-live={paused ? 'off' : 'polite'}>
					{log.clipped && !searching && (
						<div class="select-none text-muted-foreground">
							── the view starts here; older output exists beyond this window ──
						</div>
					)}
					{log.lines.length === 0 && (
						<TypographyMuted class="text-xs">The file exists and is empty: the App has written nothing yet.</TypographyMuted>
					)}
					{searching && shown.length === 0 && log.lines.length > 0 && (
						<TypographyMuted class="text-xs">Nothing retained matches. Older output may have — it rotated away and cannot be searched.</TypographyMuted>
					)}
					{shown.map(line => <Line line={line} />)}
				</div>
			</CardContent>
		</Card>
	)
}

// What is eating the disk, for this one App: the host's du projection,
// rewritten every five minutes. Read-only on purpose — no browser, no
// upload, no delete; data leaves this host by backup.
const DataPanel = ({ data }: { data: Detail }) => {
	if (data.usage.kind === 'missing') return (
		<Alert variant="warning">
			<span data-slot="alert-icon" class="i-lucide-file-question" />
			<AlertTitle>No data projection yet</AlertTitle>
			<AlertDescription>
				<span>
					Nothing readable at <TypographyInlineCode>/ajo/state/data/data.tsv</TypographyInlineCode>. The host
					writes it every five minutes; a host running an image from before this projection never will.
				</span>
			</AlertDescription>
		</Alert>
	)

	// A parser rejection is not always a schema mismatch: when the schema
	// line matched and a later row did not, blaming the schema shows two
	// identical strings side by side (live 2026-08-10). Say which case it is.
	if (data.usage.kind === 'invalid') return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>Unrecognized data projection</AlertTitle>
			<AlertDescription>
				<span>
					{data.usage.schema === 'ajo.data.state/v1'
						? <>The schema matched but the projection body did not parse — a row the reader does not recognize. The measurement is treated as absent.</>
						: <>Expected <TypographyInlineCode>ajo.data.state/v1</TypographyInlineCode>, found{' '}
							<TypographyInlineCode>{data.usage.schema || DASH}</TypographyInlineCode>. The measurement is treated
							as absent.</>}
				</span>
			</AlertDescription>
		</Alert>
	)

	if (data.usage.record.result === 'degraded') return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>Data projection degraded</AlertTitle>
			<AlertDescription>
				<TypographyInlineCode>{data.usage.record.reason || DASH}</TypographyInlineCode>
			</AlertDescription>
		</Alert>
	)

	const rows = data.usage.record.rows.filter(row => row.app === data.name)
	const total = rows.find(row => row.path === '.')
	const entries = rows.filter(row => row.path !== '.')

	return (
		<Card>
			<CardHeader>
				<CardTitle>Data</CardTitle>
				<CardDescription>
					du over this App's data tree, measured by the host every five minutes. Read-only: data
					leaves this host by backup, not by browser.
				</CardDescription>
			</CardHeader>
			<CardContent>
				{rows.length === 0 ? (
					<TypographyMuted>
						No measurement for this App: its data directory was absent at the last walk.
					</TypographyMuted>
				) : (
					<Table>
						<TableHeader>
							<TableRow>
								<TableHead>Path</TableHead>
								<TableHead class="text-right">On disk</TableHead>
								<TableHead class="text-right">Items</TableHead>
								<TableHead>Modified</TableHead>
								<TableHead>Coverage</TableHead>
							</TableRow>
						</TableHeader>
						<TableBody>
							{total && <UsageLine row={total} label="everything" />}
							{entries.map(row => <UsageLine row={row} />)}
						</TableBody>
					</Table>
				)}
			</CardContent>
		</Card>
	)
}

const UsageLine = ({ row, label }: { row: UsageRow; label?: string }) => (
	<TableRow>
		<TableCell class={cell}>{label ?? row.path}</TableCell>
		<TableCell class={`${cell} text-right`}>
			{row.bytes === undefined ? DASH : bytesApprox(row.bytes)}
		</TableCell>
		<TableCell class={`${cell} text-right`}>{row.items === undefined ? DASH : row.items}</TableCell>
		<TableCell class={cell}>{stamp(row.modified)}</TableCell>
		<TableCell>
			{/* partial is a fact worth a chip: something went uncounted (an
			    unreadable subtree, a name TSV cannot carry, or a breakdown
			    past the cap) — the totals row stays true regardless. */}
			{row.coverage === 'partial' ? <Chip variant="outline">partial</Chip> : <Chip variant="secondary">complete</Chip>}
		</TableCell>
	</TableRow>
)

// The Deploy tab: which versions ever arrived, verbatim from the host's
// images projection — and the deliberate way back by hand: a stopped App can
// be switched to any retained, permanently tagged version through the agent's
// activate verb. No timeline is drawn, because nothing records one yet.
const DeployPanel = ({ data, busy, run }: {
	data: Detail
	busy: boolean
	run: (verb: string, app: string, arg?: string) => void
}) => {
	if (data.images.kind === 'missing') return (
		<Alert variant="warning">
			<span data-slot="alert-icon" class="i-lucide-file-question" />
			<AlertTitle>No images projection yet</AlertTitle>
			<AlertDescription>
				<span>
					Nothing readable at <TypographyInlineCode>/ajo/state/images/images.tsv</TypographyInlineCode>. The
					host rewrites it once a minute; a host running an image from before this projection never will.
				</span>
			</AlertDescription>
		</Alert>
	)

	if (data.images.kind === 'invalid') return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>Unrecognized images projection</AlertTitle>
			<AlertDescription>
				<span>
					Expected <TypographyInlineCode>ajo.images.state/v1</TypographyInlineCode>, found{' '}
					<TypographyInlineCode>{data.images.schema || DASH}</TypographyInlineCode>. The inventory is treated
					as absent.
				</span>
			</AlertDescription>
		</Alert>
	)

	if (data.images.record.result === 'degraded') return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>Images projection degraded</AlertTitle>
			<AlertDescription>
				<TypographyInlineCode>{data.images.record.reason || DASH}</TypographyInlineCode>
			</AlertDescription>
		</Alert>
	)

	const row = rowOf(data)
	const mine = data.images.record.images.filter(image => image.repository === `localhost/${data.name}`)
	const orphans = data.images.record.dangling.length
	// Activate mirrors what the host will accept, exactly like Remove: the
	// agent's bare rm refuses a running container, so the switch is offered
	// only when the App is stopped -- and only for minted v-tags, the one
	// shape the agent admits as an argument.
	const switchable = data.operable && row !== undefined && row.state !== 'running'

	return (
		<div class="flex flex-col gap-4">
			<Card>
				<CardHeader>
					<CardTitle>Versions on this host</CardTitle>
					<CardDescription>
						what podman images reports for <TypographyInlineCode>{`localhost/${data.name}`}</TypographyInlineCode> —
						every deploy leaves its version named, and the host keeps the newest few
					</CardDescription>
				</CardHeader>
				<CardContent>
					{mine.length === 0 ? (
						<TypographyMuted>
							No image of this name is on the host. If the App runs anyway, its image was
							retagged or removed after the container started.
						</TypographyMuted>
					) : (
						<Table>
							<TableHeader>
								<TableRow>
									<TableHead>Tag</TableHead>
									<TableHead>Image id</TableHead>
									<TableHead>Created</TableHead>
									<TableHead class="text-right">Size</TableHead>
									<TableHead>State</TableHead>
									{switchable && <TableHead class="text-right">Actions</TableHead>}
								</TableRow>
							</TableHeader>
							<TableBody>
								{mine.map(image => (
									<TableRow>
										<TableCell class={cell}>{image.tag}</TableCell>
										<TableCell class={`${cell} whitespace-normal break-all`}>{image.id.replace('sha256:', '').slice(0, 12)}</TableCell>
										<TableCell class={cell}>{image.created}</TableCell>
										<TableCell class={`${cell} text-right`}>{image.size}</TableCell>
										<TableCell>
											{row && row.image === `${image.repository}:${image.tag}`
												? <Chip variant="success">running now</Chip>
												: <Chip variant="outline">on host</Chip>}
										</TableCell>
										{switchable && (
											<TableCell class="text-right">
												{/^v[1-9][0-9]*$/.test(image.tag) ? (
													<Button type="button" size="sm" variant="outline" disabled={busy}
														set:onclick={() => run('activate', data.name, image.tag)}>Activate</Button>
												) : (
													<TypographyMuted class="text-xs">not a minted version</TypographyMuted>
												)}
											</TableCell>
										)}
									</TableRow>
								))}
							</TableBody>
						</Table>
					)}
				</CardContent>
			</Card>
			<Card>
				<CardHeader>
					<CardTitle>How a version arrives</CardTitle>
				</CardHeader>
				<CardContent class="flex flex-col gap-2">
					<TypographyMuted class="leading-relaxed">
						<TypographyInlineCode>kit deploy</TypographyInlineCode> sideloads the image over SSH — the
						browser never transports one, and the host trusts no registry. A deploy over a running App
						records the way back first, replaces, and rolls back to the recorded version if the new one
						never answers. Activate, above, is the same way back by hand: stop the App, pick a version.
						The data directory survives every one of these.
					</TypographyMuted>
					{orphans > 0 && (
						<TypographyMuted class="leading-relaxed">
							{orphans} unnamed image{orphans === 1 ? '' : 's'} on the host: a replaced load leaves its
							predecessor without a name, and nothing can say which App it belonged to.
						</TypographyMuted>
					)}
				</CardContent>
			</Card>
		</div>
	)
}

// Every deployment under this App's name, from the same projections the rest
// of the screen reads: production is the bare name, staging keeps its port
// for life, previews carry the appointment the sweep gave them. The per-row
// verbs are the host agent's own — since the Host screen shows one row per
// App, this table is where an environment gets operated.
const TRACK_CHIP: Record<Track, 'success' | 'secondary' | 'outline'> = {
	production: 'success',
	staging: 'secondary',
	preview: 'outline',
}

const EnvironmentsPanel = ({ data, busy, run, remove }: {
	data: Detail
	busy: boolean
	run: (verb: string, app: string) => void
	remove: (app: string) => void
}) => {
	const rows = data.apps.kind === 'ok' ? data.apps.record.apps : []
	const group = groupApps(rows).find(candidate => candidate.app === data.name)
	const environments = group?.environments ?? []
	const claims = data.ports.kind === 'ok' ? new Map(data.ports.record.ports.map(claim => [claim.app, claim.port])) : undefined
	const expiries = data.previews.kind === 'ok' ? new Map(data.previews.record.previews.map(preview => [preview.name, preview.expires])) : undefined

	return (
		<Card>
			<CardHeader>
				<CardTitle>Environments</CardTitle>
				<CardDescription>
					every deployment under this App's name — production is the bare name, staging keeps its port
					for life, previews expire on their own; each has its own data directory, log and URL
				</CardDescription>
			</CardHeader>
			<CardContent>
				{environments.length === 0 ? (
					<TypographyMuted>
						No deployment of this name is in the host inventory right now.
					</TypographyMuted>
				) : (
					<Table>
						<TableHeader>
							<TableRow>
								<TableHead>Environment</TableHead>
								<TableHead>State</TableHead>
								<TableHead>Up</TableHead>
								<TableHead class="text-right">RSS</TableHead>
								<TableHead>Expires</TableHead>
								{data.operable && <TableHead class="text-right">Actions</TableHead>}
							</TableRow>
						</TableHeader>
						<TableBody>
							{environments.map(environment => {
								const port = claims?.get(environment.name)
								const url = urlOf(environment.name, port, data.site)
								const expires = expiries?.get(environment.name)
								return (
									<TableRow key={environment.name}>
										<TableCell class={cell}>
											<span class="flex items-center gap-2">
												{environment.name === data.name
													? environment.name
													: <a href={`/apps/${environment.name}`} class="underline-offset-4 hover:underline">{environment.name}</a>}
												<Chip variant={TRACK_CHIP[environment.track]}>{environment.track}</Chip>
											</span>
											{url !== undefined && port !== undefined && data.site !== undefined && (
												linkStateOf(environment.name, port, data.site, data.certs) === 'arriving'
													? (
														<span class="mt-0.5 block text-xs text-muted-foreground">
															{url} <span class="italic">— arriving, not serving yet</span>
														</span>
													)
													: <a href={url} class="mt-0.5 block text-xs text-muted-foreground underline-offset-4 hover:underline">{url}</a>
											)}
										</TableCell>
										<TableCell>
											<Chip variant={environment.row.state === 'running' ? 'success' : 'outline'}>{environment.row.state}</Chip>
										</TableCell>
										<TableCell class={cell}>{environment.row.status}</TableCell>
										<TableCell class={`${cell} text-right`}>
											{environment.row.rss === undefined ? DASH : bytesApprox(environment.row.rss * 1024)}
										</TableCell>
										{/* Only a preview has an appointment: the sweep retires it at
										    this epoch. Production and staging render the dash — they
										    have no expiry, and a blank would read as unknown. */}
										<TableCell class={cell}>{expires === undefined ? DASH : stamp(expires)}</TableCell>
										{data.operable && (
											<TableCell class="text-right">
												<span class="inline-flex gap-1.5">
													{environment.row.state === 'running' ? (
														<>
															<Button type="button" size="sm" variant="outline" disabled={busy}
																set:onclick={() => run('restart', environment.name)}>Restart</Button>
															<Button type="button" size="sm" variant="outline" disabled={busy}
																set:onclick={() => run('stop', environment.name)}>Stop</Button>
														</>
													) : (
														<>
															<Button type="button" size="sm" variant="outline" disabled={busy}
																set:onclick={() => run('start', environment.name)}>Start</Button>
															<Button type="button" size="sm" variant="danger-ghost" class="edge" disabled={busy}
																set:onclick={() => remove(environment.name)}>Remove</Button>
														</>
													)}
												</span>
											</TableCell>
										)}
									</TableRow>
								)
							})}
						</TableBody>
					</Table>
				)}
			</CardContent>
		</Card>
	)
}

const Overview = ({ data }: { data: Detail }) => {
	const row = rowOf(data)
	// The claim is the registry's, the name is the boot record's, and the URL
	// is derived from the two — nothing per App stores one. Either half unknown
	// renders an em dash, never a guessed address.
	const port = data.ports.kind === 'ok' ? data.ports.record.ports.find(claim => claim.app === data.name)?.port : undefined
	const url = urlOf(data.name, port, data.site)

	return (
		<Card>
			<CardHeader>
				<CardTitle>Reported</CardTitle>
				<CardDescription>what the host apps projection and the port registry say about this name, rewritten once a minute</CardDescription>
			</CardHeader>
			<CardContent>
				<Table>
					<TableHeader>
						<TableRow>
							<TableHead>Field</TableHead>
							<TableHead>Value</TableHead>
						</TableRow>
					</TableHeader>
					<TableBody>
						<TableRow>
							<TableCell class={cell}>image</TableCell>
							<TableCell class={`${cell} whitespace-normal break-all`}>{row?.image || DASH}</TableCell>
						</TableRow>
						<TableRow>
							<TableCell class={cell}>state</TableCell>
							<TableCell>{row ? <Chip variant={row.state === 'running' ? 'success' : 'outline'}>{row.state}</Chip> : DASH}</TableCell>
						</TableRow>
						<TableRow>
							<TableCell class={cell}>status</TableCell>
							<TableCell class={cell}>{row?.status || DASH}</TableCell>
						</TableRow>
						<TableRow>
							<TableCell class={cell}>created</TableCell>
							<TableCell class={cell}>{row?.created || DASH}</TableCell>
						</TableRow>
						<TableRow>
							<TableCell class={cell}>memory</TableCell>
							<TableCell class={cell}>{row?.rss === undefined ? DASH : `${bytesApprox(row.rss * 1024)} resident`}</TableCell>
						</TableRow>
						<TableRow>
							<TableCell class={cell}>cpu time</TableCell>
							{/* A total burned since start, never a rate: one sample cannot
							    honestly rate, and the projection is one sample a minute. */}
							<TableCell class={cell}>{row?.cpu === undefined ? DASH : duration(row.cpu / 100)}</TableCell>
						</TableRow>
						<TableRow>
							<TableCell class={cell}>port</TableCell>
							<TableCell class={cell}>{port === undefined ? DASH : String(port)}</TableCell>
						</TableRow>
						<TableRow>
							<TableCell class={cell}>url</TableCell>
							<TableCell class={cell}>
								{(() => {
									if (url === undefined || port === undefined || data.site === undefined) return DASH
									// Same rule as the Apps table: the link goes live when the
									// certs projection says the name serves; until then the
									// URL is words, not a door.
									return linkStateOf(data.name, port, data.site, data.certs) === 'arriving'
										? <span>{url} <span class="italic text-muted-foreground">— arriving, not serving yet</span></span>
										: <a href={url} class="underline-offset-4 hover:underline">{url}</a>
								})()}
							</TableCell>
						</TableRow>
						<TableRow>
							<TableCell class={cell}>last backup</TableCell>
							{/* The backup projection's row for this leaf: a verified
							    archive with its epoch and size, the word for a failed
							    attempt, or an em dash — a leaf the sweep has not
							    reached is data in exactly one place, and the dash is
							    that fact, not a decoration. */}
							<TableCell class={cell}>
								{(() => {
									if (data.backups.kind !== 'ok') return DASH
									const backup = data.backups.record.backups.find(entry => entry.app === data.name)
									if (!backup) return DASH
									return backup.status === 'ok'
										? `${stamp(backup.taken)} · ${kib(backup.bytes)}`
										: <span class="text-danger">failed at {stamp(backup.taken)}</span>
								})()}
							</TableCell>
						</TableRow>
					</TableBody>
				</Table>
			</CardContent>
		</Card>
	)
}

// Tabs, controls, and the follow switch: all client state in one generator.
// The operate strips are the Host screen's pattern — the result prints where
// the click happened, correlated by id, and nothing retries itself.
const Screen: Stateful<{ data: Detail }> = function* (args) {

	const operate = action<{ id?: string }>('operate')

	// Typed string, not the union: TS narrows a union let to its initializer
	// inside the loop (the mutations live in closures it does not follow).
	let tab: string = 'overview'
	let follow = true
	let frozen: LogView | undefined
	let query = ''
	let pending: string | undefined
	let done: { verb: string; status: string; detail: string } | undefined
	// remove is the one verb behind a typed confirmation, same contract as the
	// Host screen: `confirming` names the environment whose strip is open,
	// `typed` is what the operator entered, and the server enforces the match.
	let confirming: string | undefined
	let typed = ''

	const show = (next: 'overview' | 'environments' | 'logs' | 'data' | 'deploy') => {
		tab = next
		this.next()
	}

	const toggleFollow = (log: LogView) => {
		follow = !follow
		frozen = follow ? undefined : log
		this.next()
	}

	const run = async (verb: string, app: string, arg?: string) => {
		done = undefined
		this.next()
		const sent = await operate.invoke(arg === undefined ? { verb, app } : { verb, app, arg })
		if (sent?.id) {
			pending = sent.id
			this.next()
		}
	}

	const removeRun = async (app: string, confirm: string) => {
		done = undefined
		this.next()
		const sent = await operate.invoke({ verb: 'remove', app, confirm })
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
		const { data } = args
		const row = rowOf(data)
		const note = inventoryNote(data)
		const busy = operate.loading || Boolean(pending)
		const log = !follow && frozen ? frozen : data.log
		// A per-render const, so the strip's closures hold a string the type
		// system trusts and the click removes the environment it was opened for.
		const removing = confirming
		// The Environments tab exists on the App page, not on an environment's
		// own page: the group lives under the bare name.
		const grouped = baseOf(data.name) === data.name

		if (pending && data.ops.kind === 'ok' && data.ops.record.id === pending) {
			done = { verb: data.ops.record.verb, status: data.ops.record.status, detail: data.ops.record.detail }
			pending = undefined
		}

		yield (
			<div class="flex flex-col gap-4">
				{note && (
					<Alert variant="warning">
						<span data-slot="alert-icon" class="i-lucide-file-question" />
						<AlertTitle>Inventory</AlertTitle>
						<AlertDescription>{note}</AlertDescription>
					</Alert>
				)}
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
							The host agent has the request; the result will land here with the next push.
						</AlertDescription>
					</Alert>
				)}
				{done && (
					<Alert variant={done.status === 'ok' ? 'success' : 'danger'}>
						<span data-slot="alert-icon" class={done.status === 'ok' ? 'i-lucide-check' : 'i-lucide-triangle-alert'} />
						<AlertTitle>{done.verb} {data.name} · {done.status}</AlertTitle>
						<AlertDescription>
							<span>
								{done.status === 'ok'
									? 'The host confirmed it.'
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
								deploy under the same name finds it again. Type the environment name to confirm.
							</span>
							<span class="mt-2 flex flex-wrap items-center gap-2">
								<input
									type="text"
									class="h-8 w-44 rounded-md border border-input bg-transparent px-2 font-mono text-sm outline-none focus-visible:ring-2"
									placeholder={removing}
									aria-label="Type the environment name to confirm removal"
									set:oninput={(event: Event) => {
										typed = (event.currentTarget as HTMLInputElement).value
										this.next()
									}}
								/>
								<Button type="button" size="sm" variant="danger" disabled={busy || typed !== removing}
									set:onclick={() => removeRun(removing, typed)}>Remove</Button>
								<Button type="button" size="sm" variant="outline" set:onclick={cancelRemove}>Cancel</Button>
							</span>
						</AlertDescription>
					</Alert>
				)}

				<div class="flex flex-wrap items-center justify-between gap-2">
					<span class="inline-flex gap-1.5">
						<Button type="button" size="sm" variant={tab === 'overview' ? 'secondary' : 'ghost'}
							set:onclick={() => show('overview')}>Overview</Button>
						{grouped && (
							<Button type="button" size="sm" variant={tab === 'environments' ? 'secondary' : 'ghost'}
								set:onclick={() => show('environments')}>Environments</Button>
						)}
						<Button type="button" size="sm" variant={tab === 'logs' ? 'secondary' : 'ghost'}
							set:onclick={() => show('logs')}>Logs</Button>
						<Button type="button" size="sm" variant={tab === 'data' ? 'secondary' : 'ghost'}
							set:onclick={() => show('data')}>Data</Button>
						<Button type="button" size="sm" variant={tab === 'deploy' ? 'secondary' : 'ghost'}
							set:onclick={() => show('deploy')}>Deploy</Button>
					</span>
					<span class="inline-flex flex-wrap items-center gap-1.5">
						{tab === 'logs' && data.log.kind === 'ok' && (
							<>
								<input
									type="search"
									class="h-8 w-40 rounded-md border border-input bg-transparent px-2 font-mono text-sm outline-none focus-visible:ring-2"
									placeholder="search retained"
									aria-label="Search the retained log lines"
									set:oninput={(event: Event) => {
										query = (event.currentTarget as HTMLInputElement).value
										this.next()
									}}
								/>
								<Button type="button" size="sm" variant="outline" set:onclick={() => toggleFollow(data.log)}>
									{follow ? 'Pause' : 'Resume'}
								</Button>
							</>
						)}
						{data.operable && row && (row.state === 'running' ? (
							<>
								<Button type="button" size="sm" variant="outline" disabled={busy}
									set:onclick={() => run('restart', data.name)}>Restart</Button>
								<Button type="button" size="sm" variant="outline" disabled={busy}
									set:onclick={() => run('stop', data.name)}>Stop</Button>
							</>
						) : (
							<Button type="button" size="sm" variant="outline" disabled={busy}
								set:onclick={() => run('start', data.name)}>Start</Button>
						))}
					</span>
				</div>

				{!follow && tab === 'logs' && (
					<TypographyMuted class="text-xs">
						Paused: the host keeps writing; this view holds what it showed when you paused. Resume to catch up.
					</TypographyMuted>
				)}

				{tab === 'overview'
					? <Overview data={data} />
					: tab === 'environments' && grouped
						? <EnvironmentsPanel data={data} busy={busy} run={run} remove={askRemove} />
						: tab === 'logs'
							? <LogPanel log={log} paused={!follow} query={query} />
							: tab === 'data'
								? <DataPanel data={data} />
								: <DeployPanel data={data} busy={busy} run={run} />}
			</div>
		)
	}
}

// `!data` alone: an absent payload is a loading frame (hydration and
// navigation both pass them with loading already false — live 2026-08-06),
// never a report of absence.
export default ({ data }: PageArgs<Detail>) => !data ? (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8" aria-busy="true">
		<div class="flex flex-col gap-2">
			<Skeleton class="h-8 w-40" />
			<Skeleton class="h-4 w-72" />
		</div>
		<Skeleton class="h-9 w-64" />
		<Skeleton class="h-72" />
	</main>
) : (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
		<header class="flex items-start justify-between gap-4">
			<div>
				<TypographyH2 class="border-b-0">{data.name}</TypographyH2>
				<TypographyMuted>
					{baseOf(data.name) === data.name
						? 'one App on this host'
						: <>an environment of{' '}
							<a href={`/apps/${baseOf(data.name)}`} class="underline-offset-4 hover:underline">{baseOf(data.name)}</a></>}
					{' '}· reads <TypographyInlineCode>/ajo/state/apps/apps.tsv</TypographyInlineCode>,{' '}
					<TypographyInlineCode>{`/ajo/logs/${data.name}/ctr.log`}</TypographyInlineCode>,{' '}
					<TypographyInlineCode>/ajo/state/data/data.tsv</TypographyInlineCode> and{' '}
					<TypographyInlineCode>/ajo/state/ports/ports.tsv</TypographyInlineCode>
				</TypographyMuted>
			</div>
			{(() => {
				const row = rowOf(data)
				return row
					? <Chip variant={row.state === 'running' ? 'success' : 'outline'}>{row.state}</Chip>
					: null
			})()}
		</header>
		<Screen data={data} />
	</main>
)
