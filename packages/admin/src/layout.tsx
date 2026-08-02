// The frame. Every route — the public ceremonies included — sits on the token
// background, or dark mode only paints the components and leaves the
// browser's white behind them: found exactly that way on the first dark-mode
// review, where the cards went charcoal and the page around them did not.
// The transition matches the demo's, so a theme flip sweeps instead of snaps.

import type { LayoutArgs } from 'ajo-kit'

export default ({ children }: LayoutArgs) => (
	<div class="min-h-dvh bg-background text-foreground antialiased transition-colors duration-300">
		{children}
	</div>
)
