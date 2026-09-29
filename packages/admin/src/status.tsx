// A deployment's state at a glance: a dot in its tone, and the state as the
// host names it.

/** The dot alone, before a sentence that already says the state. */
export const Dot = ({ state }: { state: string }) => (
	<span aria-hidden="true" class={`size-2 shrink-0 rounded-full ${state === 'running' ? 'bg-success' : state === 'exited' || state === 'stopped' ? 'bg-faint-foreground' : 'bg-warning'}`} />
)

/** The dot and the state's own word. */
export const Status = ({ state }: { state: string }) => (
	<span class="inline-flex items-center gap-2">
		<Dot state={state} />
		{state}
	</span>
)
