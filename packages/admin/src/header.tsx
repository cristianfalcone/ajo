import type { Children } from 'ajo'
import { TypographyH1, TypographyH2, TypographyMuted } from 'ajo-ui-playa/typography'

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

/**
 * A page of the shell, which owns the sidebar and the bar: its main, the
 * page header above (title, a sentence of context, the primary action),
 * then its sections. `busy` marks the loading frame, which keeps the header.
 */
export const Page = ({ title, lead, status, action, busy, children }: {
	title: Children
	lead?: Children
	/** A line under the lead that is more than text, such as the overview's health. */
	status?: Children
	action?: Children
	busy?: boolean
	children?: Children
}) => (
	<main class="mx-auto flex w-full max-w-6xl flex-col gap-6 px-4 py-8 sm:px-8 sm:py-10" aria-busy={busy ? 'true' : undefined}>
		<PageHeader title={title} lead={lead} action={action}>{status}</PageHeader>
		<div class="flex flex-col gap-8">{children}</div>
	</main>
)

/** A page section: its heading, an optional sentence, then its content. */
export const Section = ({ title, lead, class: classes, children }: {
	title: string
	lead?: Children
	class?: string
	children?: Children
}) => (
	<section class={`flex min-w-0 flex-col gap-4${classes ? ` ${classes}` : ''}`}>
		<div class="flex flex-col gap-1">
			<TypographyH2>{title}</TypographyH2>
			{lead && <TypographyMuted>{lead}</TypographyMuted>}
		</div>
		{children}
	</section>
)
