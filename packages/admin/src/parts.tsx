import type { Stateful, WithChildren } from 'ajo'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { TypographyInlineCode } from 'ajo-ui-playa/typography'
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
 * A credential that exists only in an action response: shown once, copied
 * or hidden. Hiding is final; the caller owns the state that held it.
 */
export const OneTimeSecret: Stateful<WithChildren<{ title: string; value: string; dismiss: string; hide: () => void }>> = function* (args) {
	let copied = false
	let copying = false
	let problem = ''

	const copy = async () => {
		if (copying) return
		copying = true
		problem = ''
		this.next()
		try {
			await navigator.clipboard.writeText(args.value)
			copied = true
		} catch {
			problem = 'Copy failed. Select and copy the token below.'
		} finally {
			copying = false
			this.next()
		}
	}

	for (args of this) yield (
		<Alert variant="warning">
			<span data-slot="alert-icon" class="i-lucide-key-round" />
			<AlertTitle>{args.title}</AlertTitle>
			<AlertDescription>
				<span class="my-2 block break-all rounded-md bg-background/60 px-3 py-2 font-mono text-xs">{args.value}</span>
				{args.children}
				<span class="mt-3 flex flex-wrap items-center gap-3">
					<Button type="button" size="sm" set:onclick={copy} disabled={copying}>{copied ? 'Copied' : 'Copy token'}</Button>
					<Button type="button" size="sm" variant="outline" set:onclick={args.hide} disabled={copying}>{args.dismiss}</Button>
				</span>
				{problem && <span class="mt-2 block" role="alert">{problem}</span>}
			</AlertDescription>
		</Alert>
	)
}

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
