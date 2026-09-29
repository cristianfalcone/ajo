import type { Host } from 'ajo'
import { action } from 'ajo-kit/client'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { Input } from 'ajo-ui-playa/input'
import type { Receipt } from './hostops'

/**
 * Submits host operations and correlates the host's receipt by request id.
 * With a timeout, a request whose receipt never arrives stops blocking new
 * submissions and reads as `delayed`.
 */
export const operation = (host: Host<object, unknown>, { timeout }: { timeout?: number } = {}) => {
	const operate = action<{ id?: string }>('operate')
	let timer: ReturnType<typeof setTimeout> | undefined
	host.signal.addEventListener('abort', () => clearTimeout(timer), { once: true })

	const view = {
		pending: undefined as string | undefined,
		done: undefined as Receipt | undefined,
		failure: undefined as string | undefined,
		delayed: false,
		get busy() { return operate.loading || Boolean(view.pending) && !view.delayed },
		get error() { return operate.error?.message ?? view.failure },
		/** Sends one operation; true once the host accepted it with a request id. */
		async submit(body: Record<string, string>) {
			clearTimeout(timer)
			view.pending = view.done = view.failure = undefined
			view.delayed = false
			host.next()
			const sent = await operate.invoke(body)
			if (host.signal.aborted) return false
			if (sent?.id) {
				view.pending = sent.id
				if (timeout) timer = setTimeout(() => host.next(() => { view.delayed = true }), timeout)
			} else if (!operate.error) {
				view.failure = 'The host did not return a request id.'
			}
			host.next()
			return Boolean(sent?.id)
		},
		/** Call on every render with the current lifecycle receipts. */
		settle(receipts: Receipt[] | undefined) {
			const done = receipts?.find(receipt => receipt.id === view.pending)
			if (!view.pending || !done) return
			view.done = done
			view.pending = undefined
			view.delayed = false
			clearTimeout(timer)
		},
		dismiss() { host.next(() => { view.done = undefined }) },
	}
	return view
}

/** The lifecycle verbs a row or a page header offers: restart and stop while running, start (and remove) otherwise. */
export const Lifecycle = ({ name, state, busy, run, remove, size = 'sm' }: {
	name: string
	state: string
	busy: boolean
	run: (verb: string, app: string) => void
	remove?: (app: string) => void
	/** A table row's buttons are small; a page header's match its other actions. */
	size?: 'sm' | 'default'
}) => state === 'running' ? (
	<>
		<Button type="button" size={size} variant="outline" disabled={busy} set:onclick={() => run('restart', name)}>Restart</Button>
		<Button type="button" size={size} variant="outline" disabled={busy} set:onclick={() => run('stop', name)}>Stop</Button>
	</>
) : (
	<>
		<Button type="button" size={size} variant="outline" disabled={busy} set:onclick={() => run('start', name)}>Start</Button>
		{remove && (
			<Button type="button" size={size} variant="danger-ghost" class="edge" disabled={busy} set:onclick={() => remove(name)}>Remove</Button>
		)}
	</>
)

/** A typed confirmation with caller-owned state: the button waits for the exact name. */
export const Removal = ({ name, message, label, disabled, input, remove, cancel }: {
	name: string
	message: string
	label: string
	disabled: boolean
	input: (event: Event) => void
	remove: () => void
	cancel: () => void
}) => (
	<Alert variant="danger" key={`remove:${name}`}>
		<span data-slot="alert-icon" class="i-lucide-trash-2" />
		<AlertTitle>Remove {name}</AlertTitle>
		<AlertDescription>
			<span>{message}</span>
			<span class="mt-2 flex flex-wrap items-center gap-2">
				<span class="w-56"><Input class="font-mono" placeholder={name} aria-label={label} set:oninput={input} /></span>
				<Button type="button" size="sm" variant="danger" disabled={disabled} set:onclick={remove}>Confirm removal</Button>
				<Button type="button" size="sm" variant="outline" set:onclick={cancel}>Cancel</Button>
			</span>
		</AlertDescription>
	</Alert>
)
