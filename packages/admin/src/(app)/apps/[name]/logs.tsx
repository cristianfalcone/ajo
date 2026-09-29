// The Logs tab: the App's own output as conmon wrote it, oldest first, on the
// navy carpet. Following keeps the newest line in view as the host writes;
// search narrows the lines in view, never the file on disk.

import type { Stateful } from 'ajo'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Input } from 'ajo-ui-playa/input'
import { Switch } from 'ajo-ui-playa/switch'
import { matchLines, type LogLine, type LogView } from '../../../logs'

const kib = (bytes: number) => `${Math.max(1, Math.round(bytes / 1024))} KiB`

/** How far from the end a reader may scroll before following stops. */
const SLACK = 16

const Line = ({ line }: { line: LogLine }) => (
	<div class="flex gap-3">
		{/* A line conmon did not stamp keeps the column, so the texts still align. */}
		<span class={`shrink-0 select-none text-muted-foreground ${line.time ? '' : 'invisible'}`}>{line.time ? line.time.slice(11, 19) : '00:00:00'}</span>
		<span class={`min-w-0 whitespace-pre-wrap break-all ${line.stream === 'stderr' ? 'text-danger' : ''}`}>{line.text}</span>
	</div>
)

export const Logs: Stateful<{ name: string; log: LogView }> = function* (args) {
	let follow = true
	// While paused, the lines stay as they were when following stopped.
	let frozen: LogView | undefined
	let query = ''

	const setFollow = (next: boolean) => this.next(() => {
		follow = next
		frozen = next ? undefined : args.log
	})

	// Scrolling back to read stops following, so a new line never pulls the
	// reader away from the one they are reading.
	const scrolled = (event: Event) => {
		const view = event.currentTarget as HTMLElement
		if (follow && view.scrollHeight - view.scrollTop - view.clientHeight > SLACK) setFollow(false)
	}

	for (args of this) {
		const log = !follow && frozen ? frozen : args.log
		if (log.kind === 'missing') {
			yield (
				<Alert variant="warning">
					<span data-slot="alert-icon" aria-hidden="true" class="i-lucide-file-question" />
					<AlertTitle>No log yet</AlertTitle>
					<AlertDescription>
						The host keeps no log for {args.name}: it was deployed before the host kept App logs, or the admin cannot read the logs folder.
					</AlertDescription>
				</Alert>
			)
			continue
		}

		const searching = query.trim() !== ''
		const shown = matchLines(log.lines, query)
		const summary = searching
			? `${shown.length} of ${log.lines.length} lines in view match. Search covers these lines, not older ones.`
			: `${log.lines.length} lines in view, ${kib(log.bytes)} on disk.`

		yield (
			<>
				<div class="flex flex-wrap items-center justify-between gap-x-6 gap-y-3">
					<Input type="search" class="sm:w-72" placeholder="Search log lines" aria-label="Search log lines"
						set:oninput={(event: Event) => this.next(() => { query = (event.currentTarget as HTMLInputElement).value })} />
					<label class="flex min-h-control items-center gap-3 text-sm font-medium">
						<Switch checked={follow} onCheckedChange={setFollow} />
						Follow new lines
					</label>
				</div>
				<div
					ref={element => {
						// After this render's lines are in: the newest line stays in view.
						if (element && follow) queueMicrotask(() => { element.scrollTop = element.scrollHeight })
					}}
					role="log"
					aria-live={follow ? 'polite' : 'off'}
					aria-label={`Log of ${args.name}`}
					tabindex={0}
					dir="ltr"
					class="navy max-h-120 overflow-y-auto rounded-lg p-4 font-mono text-xs leading-5"
					set:onscroll={scrolled}
				>
					{log.clipped && !searching && <div class="select-none text-muted-foreground">Older lines are on disk and not shown.</div>}
					{log.lines.length === 0 && <div class="text-muted-foreground">The App has written nothing yet.</div>}
					{searching && shown.length === 0 && log.lines.length > 0 && <div class="text-muted-foreground">No line in view matches.</div>}
					{shown.map(line => <Line line={line} />)}
				</div>
				<p class="text-xs text-muted-foreground">{follow ? summary : `${summary} Paused: follow to see new lines.`}</p>
			</>
		)
	}
}

Logs.attrs = { class: 'flex flex-col gap-3' }
