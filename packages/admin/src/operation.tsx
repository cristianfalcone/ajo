import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import Button from 'ajo-ui-playa/button'

/** Presents the caller's correlated App operation state. */
export const Feedback = ({ error, pending, done, app, waiting, confirmed, dismiss }: {
	error?: { message: string }
	pending?: string
	done?: { verb: string; status: string; detail: string }
	app?: string
	waiting: string
	confirmed: string
	dismiss: () => void
}) => (
	<>
		{error && (
			<Alert variant="danger">
				<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
				<AlertTitle>Not sent</AlertTitle>
				<AlertDescription>{error.message}</AlertDescription>
			</Alert>
		)}
		{pending && !done && (
			<Alert variant="info">
				<span data-slot="alert-icon" class="i-lucide-loader-circle animate-spin" />
				<AlertTitle>Operation in flight</AlertTitle>
				<AlertDescription>{waiting}</AlertDescription>
			</Alert>
		)}
		{done && (
			<Alert variant={done.status === 'ok' ? 'success' : 'danger'}>
				<span data-slot="alert-icon" class={done.status === 'ok' ? 'i-lucide-check' : 'i-lucide-triangle-alert'} />
				<AlertTitle>{done.verb} {app} · {done.status}</AlertTitle>
				<AlertDescription>
					<span>{done.status === 'ok' ? confirmed : `${done.detail || '—'} — nothing was retried on its own.`}</span>
					<span class="mt-2 block">
						<Button type="button" size="sm" variant="outline" set:onclick={dismiss}>Dismiss</Button>
					</span>
				</AlertDescription>
			</Alert>
		)}
	</>
)

/** Presents an uncontrolled typed confirmation with caller-owned state. */
export const Removal = ({ name, subject, disabled, input, remove, cancel }: {
	name: string
	subject: 'App' | 'environment'
	disabled: boolean
	input: (event: Event) => void
	remove: () => void
	cancel: () => void
}) => (
	<Alert variant="danger">
		<span data-slot="alert-icon" class="i-lucide-trash-2" />
		<AlertTitle>Remove {name}</AlertTitle>
		<AlertDescription>
			<span>
				The container is deleted from this host. Its data directory stays, and a later
				deploy under the same name finds it again. Type the {subject} name to confirm.
			</span>
			<span class="mt-2 flex flex-wrap items-center gap-2">
				<input
					type="text"
					class="h-8 w-44 rounded-md border border-input bg-transparent px-2 font-mono text-sm outline-none focus-visible:ring-2"
					placeholder={name}
					aria-label={`Type the ${subject} name to confirm removal`}
					set:oninput={input}
				/>
				<Button type="button" size="sm" variant="danger" disabled={disabled} set:onclick={remove}>Remove</Button>
				<Button type="button" size="sm" variant="outline" set:onclick={cancel}>Cancel</Button>
			</span>
		</AlertDescription>
	</Alert>
)
