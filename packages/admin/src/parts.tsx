import type { Children, Stateful } from 'ajo'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { TypographyH2, TypographyInlineCode, TypographyMuted } from 'ajo-ui-playa/typography'
import { PageHeader } from './header'
import type { Projection } from './projection'

/**
 * Section links. The client's own location wins over the loader's path: it
 * already points at the target the moment a link is clicked, while the path
 * catches up only when the payload lands. `prefix` also marks nested routes.
 */
export const NavPills = ({ label, path, items }: {
	label: string
	path: string
	items: { href: string; label: string; icon?: string; prefix?: string }[]
}) => {
	const here = globalThis.location?.pathname ?? path
	return (
		<nav class="flex flex-wrap items-center gap-1" aria-label={label}>
			{items.map(item => {
				const active = here === item.href || here.startsWith(`${item.prefix ?? item.href}/`)
				return (
					<a key={item.href} href={item.href} aria-current={active ? 'page' : undefined}
						class={`flex h-9 items-center gap-2 rounded-md px-3 text-sm font-medium ${active ? 'bg-accent text-accent-foreground' : 'text-muted-foreground hover:bg-accent hover:text-accent-foreground'}`}>
						{item.icon && <span class={item.icon} aria-hidden="true" />}
						{item.label}
					</a>
				)
			})}
		</nav>
	)
}

/**
 * A page of the shell, which owns the sidebar and the bar: its main, the
 * shared page header (title, a sentence of context, the primary action),
 * then its sections. `busy` marks the loading frame, which keeps the header.
 */
export const Page = ({ title, lead, action, busy, children }: {
	title: string
	lead?: string
	action?: Children
	busy?: boolean
	children?: Children
}) => (
	<main class="mx-auto flex w-full max-w-6xl flex-col gap-6 px-4 py-8 sm:px-8 sm:py-10" aria-busy={busy ? 'true' : undefined}>
		<PageHeader title={title} lead={lead} action={action} />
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

/**
 * A credential that exists only in an action response, on the navy carpet
 * with its copy action. The caller owns the state that holds it and drops
 * it when the person is done: nothing can show it again. The copy action
 * takes focus when it appears, described by the caller's `warning` line.
 */
export const OneTimeSecret: Stateful<{ value: string; copy: string; warning: string }> = function* (args) {
	let copied = false
	let copying = false
	let problem = ''
	let focused = false

	const copy = async () => {
		if (copying) return
		this.next(() => {
			copying = true
			problem = ''
		})
		try {
			await navigator.clipboard.writeText(args.value)
			copied = true
		} catch {
			problem = 'Copy failed. Select the text above and copy it.'
		} finally {
			this.next(() => copying = false)
		}
	}

	// Once, on the first render in the browser: the value just replaced the
	// control that asked for it, so focus moves to what comes next.
	const focus = (button: HTMLButtonElement | null) => {
		if (!button || focused) return
		focused = true
		queueMicrotask(() => button.focus())
	}

	for (args of this) yield (
		<>
			<p id="one-time-warning" class="text-sm font-medium">{args.warning}</p>
			<div class="navy flex flex-wrap items-center gap-x-3 gap-y-2 rounded-lg py-2 ps-4 pe-2">
				<code dir="ltr" class="min-w-0 flex-[1_1_12rem] break-all py-1.5 font-mono text-sm">{args.value}</code>
				<Button type="button" variant="ghost" size="sm" class="ms-auto" loading={copying} aria-describedby="one-time-warning"
					ref={focus} set:onclick={copy}>
					<span aria-hidden="true" class={copied ? 'i-lucide-check' : 'i-lucide-copy'} />
					{copied ? 'Copied' : args.copy}
				</Button>
			</div>
			{problem && <p class="text-sm text-danger" role="alert">{problem}</p>}
		</>
	)
}

OneTimeSecret.attrs = { class: 'flex flex-col gap-3' }

/**
 * The words for a host projection that is absent, unreadable or degraded,
 * and nothing when it is healthy.
 */
export const ProjectionAlert = ({ record, noun, path, schema, every }: {
	record: Projection<{ result: string; reason: string }>
	noun: string
	path: string
	schema: string
	every: string
}) => {
	if (record.kind === 'missing') return (
		<Alert variant="warning">
			<span data-slot="alert-icon" class="i-lucide-file-question" />
			<AlertTitle>No {noun} projection yet</AlertTitle>
			<AlertDescription>
				<span>
					Nothing readable at <TypographyInlineCode>{path}</TypographyInlineCode>. The host writes it
					{' '}{every}; a host running an image from before this projection never will.
				</span>
			</AlertDescription>
		</Alert>
	)

	// A valid schema with a malformed row is not a schema-version mismatch.
	if (record.kind === 'invalid') return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>Unrecognized {noun} projection</AlertTitle>
			<AlertDescription>
				<span>
					{record.schema === schema
						? <>The schema matched but the projection body did not parse: a row the reader does not recognize.</>
						: <>Expected <TypographyInlineCode>{schema}</TypographyInlineCode>, found{' '}
							<TypographyInlineCode>{record.schema || '—'}</TypographyInlineCode>.</>}
					{' '}The projection is treated as absent.
				</span>
			</AlertDescription>
		</Alert>
	)

	if (record.record.result !== 'degraded') return null

	return (
		<Alert variant="danger">
			<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
			<AlertTitle>{noun[0]!.toUpperCase()}{noun.slice(1)} projection degraded</AlertTitle>
			<AlertDescription>
				<TypographyInlineCode>{record.record.reason || '—'}</TypographyInlineCode>
			</AlertDescription>
		</Alert>
	)
}
