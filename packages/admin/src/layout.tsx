// The frame. Every route, the public ceremonies included, sits on the token
// background, or dark mode paints only the components and leaves the
// browser's white behind them.
// The transition matches the demo's, so a theme flip sweeps instead of snaps.

import type { LayoutArgs } from 'ajo-kit'

export default ({ children }: LayoutArgs) => (
	<div class="min-h-dvh bg-background text-foreground antialiased transition-colors duration-300">
		{children}
	</div>
)
