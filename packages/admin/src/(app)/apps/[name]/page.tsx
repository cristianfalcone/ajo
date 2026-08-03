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
import type { LogLine, LogView } from '../../../logs'
import type { Detail } from './handler'

const DASH = '—'

const cell = 'font-mono text-xs'

const kib = (bytes: number) => `${Math.max(1, Math.round(bytes / 1024))} KiB`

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

const LogPanel = ({ log, paused }: { log: LogView; paused: boolean }) => {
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

	return (
		<Card>
			<CardHeader>
				<CardTitle>Log</CardTitle>
				<CardDescription>
					{`${log.lines.length} lines in view · ${kib(log.bytes)} on disk · one file, truncated in place when it reaches its cap — what rotated away is gone, not hidden`}
				</CardDescription>
			</CardHeader>
			<CardContent>
				<div class="max-h-96 overflow-y-auto rounded-md border border-input p-3 font-mono text-xs leading-relaxed" aria-live={paused ? 'off' : 'polite'}>
					{log.clipped && (
						<div class="select-none text-muted-foreground">
							── the view starts here; older output exists beyond this window ──
						</div>
					)}
					{log.lines.length === 0 && (
						<TypographyMuted class="text-xs">The file exists and is empty: the App has written nothing yet.</TypographyMuted>
					)}
					{log.lines.map(line => <Line line={line} />)}
				</div>
			</CardContent>
		</Card>
	)
}

const Overview = ({ data }: { data: Detail }) => {
	const row = rowOf(data)

	return (
		<Card>
			<CardHeader>
				<CardTitle>Reported</CardTitle>
				<CardDescription>what the host apps projection says about this name, rewritten once a minute</CardDescription>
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
	let pending: string | undefined
	let done: { verb: string; status: string; detail: string } | undefined

	const show = (next: 'overview' | 'logs') => {
		tab = next
		this.next()
	}

	const toggleFollow = (log: LogView) => {
		follow = !follow
		frozen = follow ? undefined : log
		this.next()
	}

	const run = async (verb: string, app: string) => {
		done = undefined
		this.next()
		const sent = await operate.invoke({ verb, app })
		if (sent?.id) {
			pending = sent.id
			this.next()
		}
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

				<div class="flex flex-wrap items-center justify-between gap-2">
					<span class="inline-flex gap-1.5">
						<Button type="button" size="sm" variant={tab === 'overview' ? 'secondary' : 'ghost'}
							set:onclick={() => show('overview')}>Overview</Button>
						<Button type="button" size="sm" variant={tab === 'logs' ? 'secondary' : 'ghost'}
							set:onclick={() => show('logs')}>Logs</Button>
					</span>
					<span class="inline-flex gap-1.5">
						{tab === 'logs' && data.log.kind === 'ok' && (
							<Button type="button" size="sm" variant="outline" set:onclick={() => toggleFollow(data.log)}>
								{follow ? 'Pause' : 'Resume'}
							</Button>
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

				{tab === 'overview' ? <Overview data={data} /> : <LogPanel log={log} paused={!follow} />}
			</div>
		)
	}
}

export default ({ data, loading }: PageArgs<Detail>) => loading && !data ? (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8" aria-busy="true">
		<div class="flex flex-col gap-2">
			<Skeleton class="h-8 w-40" />
			<Skeleton class="h-4 w-72" />
		</div>
		<Skeleton class="h-9 w-64" />
		<Skeleton class="h-72" />
	</main>
) : data ? (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
		<header class="flex items-start justify-between gap-4">
			<div>
				<TypographyH2 class="border-b-0">{data.name}</TypographyH2>
				<TypographyMuted>
					one App on this host · reads <TypographyInlineCode>/ajo/state/apps/apps.tsv</TypographyInlineCode> and{' '}
					<TypographyInlineCode>{`/ajo/logs/${data.name}/ctr.log`}</TypographyInlineCode>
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
) : null
