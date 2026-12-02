// The frame. Every route, the public ceremonies included, sits on the token
// background, or dark mode paints only the components and leaves the
// browser's white behind them. A theme flip sweeps instead of snaps.
//
// It handles every client navigation (`pending`): while the next route's data
// loads, the previous page stays on screen under a busy bar, so the shell and
// the page reconcile into the next route instead of blanking into skeletons on
// every click.

import type { Children, Stateful } from 'ajo'
import type { LayoutArgs } from 'ajo-kit'

export const pending = true

const Frame: Stateful<LayoutArgs> = function* (args) {

	let children: Children = args.children

	for (args of this) {
		if (!args.loading) children = args.children
		yield (
			<>
				{args.loading && <div role="progressbar" aria-label="Loading page" aria-busy="true" class="fixed inset-x-0 top-0 z-50 h-0.5 bg-ring" />}
				{children}
			</>
		)
	}
}

Frame.attrs = { class: 'min-h-dvh bg-background text-foreground antialiased transition-colors duration-300 motion-reduce:transition-none' }

export default Frame
