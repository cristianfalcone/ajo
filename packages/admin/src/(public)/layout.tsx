// The public pages' frame: no shell, one start-aligned column, and the
// product's name above the page title, so a person who arrives from a link
// knows where they are before anything asks for a passkey. The column is
// anchored to the top: an error that appears below the action moves nothing
// above it.

import type { LayoutArgs } from 'ajo-kit'

export default ({ children }: LayoutArgs) => (
	<main class="mx-auto flex min-h-dvh w-full max-w-sm flex-col gap-8 px-4 py-12 sm:py-24">
		<p class="flex items-center gap-2 text-sm font-medium text-muted-foreground">
			<span aria-hidden="true" class="i-lucide-server size-4" />
			ajo-server admin
		</p>
		{children}
	</main>
)
