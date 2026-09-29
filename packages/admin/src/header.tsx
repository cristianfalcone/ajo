import type { Children } from 'ajo'
import { TypographyH1, TypographyMuted } from 'ajo-ui-playa/typography'

/**
 * A page's header, the one place its `h1` comes from: the title in Fraunces,
 * one sentence of context, and the page's primary action at the end of the
 * title line.
 */
export const PageHeader = ({ title, lead, action, children }: {
	/** The page title: the only serif line on the screen. */
	title: Children
	/** One sentence of context under the title. */
	lead?: Children
	/** The page's primary action (or its state), at the end of the title line. */
	action?: Children
	/** A line under the lead that is more than text, such as the overview's health. */
	children?: Children
}) => (
	<header class="flex flex-wrap items-end justify-between gap-4">
		<div class="flex min-w-0 flex-col gap-1">
			<TypographyH1>{title}</TypographyH1>
			{lead && <TypographyMuted>{lead}</TypographyMuted>}
			{children}
		</div>
		{action}
	</header>
)
