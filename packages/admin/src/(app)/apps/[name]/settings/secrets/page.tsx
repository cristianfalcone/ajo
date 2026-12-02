// An App's secrets: names in a table and every value masked, because the host
// never returns one. Changing a value opens a dialog (a drawer on a phone)
// whose field starts empty; the value leaves the field before the request is
// sent and lives only in that request.

import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button, buttonVariants } from 'ajo-ui-playa/button'
import { DialogClose } from 'ajo-ui-playa/dialog'
import { Field, FieldDescription, FieldError, FieldLabel } from 'ajo-ui-playa/field'
import { Input } from 'ajo-ui-playa/input'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyInlineCode, TypographyMuted } from 'ajo-ui-playa/typography'
import { Confirm, layer, Sheet } from '../sheet'
import type { SecretsData } from './handler'

const fresh = () => {
	const bytes = new Uint8Array(16)
	crypto.getRandomValues(bytes)
	return [...bytes].map(value => value.toString(16).padStart(2, '0')).join('')
}

const copy = (state: string, detail: string, applied: boolean, deployed?: boolean) => {
	if (state === 'running') return 'The host accepted this attempt and is still applying it. Completion is not confirmed.'
	if (state === 'succeeded' && deployed === false) return 'The host stored this configuration for the App’s first deployment.'
	if (state === 'succeeded') return applied ? 'The host succeeded and the refreshed configuration is verified as applied.' : 'The host reported success, but the refreshed configuration is not verified as applied.'
	if (state === 'refused') return detail === 'configuration_changed' ? 'The host declined it because configuration changed before application.' : 'The host declined this configuration request.'
	if (state === 'failed') return 'Application did not complete. The current view is the authority for what remains verified.'
	return 'Application was interrupted. The current view is the authority for what remains verified.'
}

const warning = (name: string) => name === 'APP_SECRET' ? ' Replacing APP_SECRET can invalidate prior signed links and proofs.' : ''

const Secrets: Stateful<PageArgs<SecretsData>> = function* (args) {
	const save = action('save')
	const sheet = layer()
	const removal = layer()
	// The secret being changed; empty while a new one is added.
	let editing = ''
	let removing = ''
	// The dialog's own problems with its fields, found before anything is sent.
	let problems: { name?: string; value?: string } = {}
	let label: HTMLInputElement | null = null
	let field: HTMLInputElement | null = null
	let uncertain: string | undefined

	const send = (set: { name: string; value: string }[], remove: string[]) => {
		const view = args.data!.view
		if (view.kind === 'invalid') return
		uncertain = fresh()
		void save.invoke({ id: uncertain, revision: view.kind === 'ok' ? view.record.revision : '', set, remove })
	}
	const submit = (event: Event) => {
		event.preventDefault()
		if (save.loading || !field) return
		const name = editing || label?.value.trim() || ''
		const found = {
			// The pattern is the host's grammar; the host still decides.
			name: editing || label?.checkValidity() ? undefined : name ? 'Use capital letters, digits and underscores, starting with a letter.' : 'Enter a name, such as MAIL_API_KEY.',
			value: field.value ? undefined : 'Enter the new value.',
		}
		if (found.name || found.value) return this.next(() => { problems = found })
		const value = field.value
		// Out of the field before the request leaves: the value lives only in it.
		field.value = ''
		this.next(() => sheet.hide())
		send([{ name, value }], [])
	}

	for (args of this) {
		const data = args.data
		if (!data) {
			yield <section aria-busy="true" class="flex flex-col gap-4"><Skeleton class="h-9" /><Skeleton class="h-40" /></section>
			continue
		}

		const view = data.view.kind === 'ok' ? data.view.record : undefined
		const receipt = data.result?.kind === 'ok' ? data.result.record : undefined
		const verified = Boolean(receipt && view?.applied && view.generated >= receipt.generated)
		const disabled = save.loading || !data.available || data.view.kind === 'invalid' || view?.applied === false
		const names = view?.names ?? []
		if (removing && !names.includes(removing)) removal.hide()

		yield (
			<section class="flex flex-col gap-4" aria-label="Secrets">
				<div class="flex flex-wrap items-center justify-between gap-4">
					<TypographyMuted class="min-w-0 flex-1 basis-64">Values stay on the host and are never shown, here or anywhere else.</TypographyMuted>
					<Button type="button" disabled={disabled} set:onclick={() => this.next(() => { editing = ''; problems = {}; sheet.show() })}>
						<span aria-hidden="true" class="i-lucide-plus" />
						Add secret
					</Button>
				</div>
				{data.deployed === false && <Alert variant="info"><AlertTitle>Not deployed yet</AlertTitle><AlertDescription>The host keeps these secrets for the App’s first deployment.</AlertDescription></Alert>}
				{(!data.available || data.view.kind === 'invalid') && <Alert variant="warning"><AlertTitle>Configuration unavailable</AlertTitle><AlertDescription>The server has not confirmed that secret changes are available.</AlertDescription></Alert>}
				{view && !view.applied && <Alert variant="warning"><AlertTitle>Desired configuration is not verified as applied</AlertTitle><AlertDescription>Changes are disabled until the host reconciles this App.</AlertDescription></Alert>}
				{data.attempt && (
					<Alert variant={receipt?.state === 'succeeded' && verified ? 'success' : 'info'}>
						<AlertTitle>{receipt?.state === 'succeeded' && (verified || data.deployed === false) ? 'Secrets updated' : 'Configuration attempt'}</AlertTitle>
						<AlertDescription><span>
							{data.result?.kind === 'invalid' ? 'The host result could not be verified.'
								: receipt ? copy(receipt.state, receipt.detail, verified, data.deployed)
								: 'No result is available yet, or its retention ended. Completion is not confirmed.'}
							{' '}<a class="underline underline-offset-4" href={`/apps/${data.target}/settings/secrets`}>Dismiss</a>
						</span></AlertDescription>
					</Alert>
				)}
				{save.error && (
					<Alert variant="danger">
						<AlertTitle>Request not confirmed</AlertTitle>
						<AlertDescription><span>
							{save.error.message}
							{uncertain && <>{' '}<a class="underline underline-offset-4" href={`/apps/${data.target}/settings/secrets?id=${uncertain}`}>Observe this attempt</a></>}
						</span></AlertDescription>
					</Alert>
				)}
				{names.length === 0 ? <TypographyMuted>No secrets yet. The App reads each one you add once the host applies it.</TypographyMuted> : <>
					<Table aria-label={`Secrets of ${data.target}`}>
						<TableHeader><TableRow><TableHead>Name</TableHead><TableHead class="max-sm:hidden">Value</TableHead><TableHead><span class="sr-only">Actions</span></TableHead></TableRow></TableHeader>
						<TableBody>
							{names.map(name => (
								<TableRow key={name}>
									<TableCell><bdi class="font-mono font-medium">{name}</bdi></TableCell>
									{/* A fixed mask: the host never sends a value, not even its length. */}
									<TableCell class="max-sm:hidden"><span aria-hidden="true" class="text-muted-foreground">••••••••</span><span class="sr-only">Hidden</span></TableCell>
									<TableCell class="text-end max-sm:ps-0">
										{data.locked.includes(name) ? <span class="pe-3 text-muted-foreground">Set by the platform</span> : <>
											<Button type="button" size="sm" variant="ghost" disabled={disabled} set:onclick={() => this.next(() => { editing = name; problems = {}; sheet.show() })}>Change<span class="sr-only"> {name}</span></Button>
											<Button type="button" size="sm" variant="danger-ghost" disabled={disabled} set:onclick={() => this.next(() => { removing = name; removal.show() })}>Remove<span class="sr-only"> {name}</span></Button>
										</>}
									</TableCell>
								</TableRow>
							))}
						</TableBody>
					</Table>
					<TypographyMuted>The App’s primary URL is configured during deployment.{view && <> Revision <TypographyInlineCode class="break-all">{view.revision}</TypographyInlineCode>.</>}</TypographyMuted>
				</>}

				<Sheet
					layer={sheet}
					close={event => this.next(() => sheet.hide(event))}
					submit={submit}
					title={editing ? <>Change <bdi class="font-mono">{editing}</bdi></> : 'Add secret'}
					description={editing ? `The new value replaces the current one, which stays hidden.${warning(editing)}` : `${data.target} reads it as an environment variable once the host applies it.`}
					fields={<>
						{!editing && (
							<Field invalid={Boolean(problems.name)} name="secret-name">
								<FieldLabel>Name</FieldLabel>
								<Input dir="ltr" class="font-mono" required pattern="[A-Z][A-Z0-9_]{0,63}" maxlength={64} autocomplete="off" autocapitalize="characters" spellcheck="false" placeholder="MAIL_API_KEY" autofocus
									ref={(element: HTMLInputElement | null) => { label = element }} />
								{problems.name ? <FieldError>{problems.name}</FieldError> : <FieldDescription>Capital letters, digits and underscores.</FieldDescription>}
							</Field>
						)}
						<Field invalid={Boolean(problems.value)} name="secret-value">
							<FieldLabel>{editing ? 'New value' : 'Value'}</FieldLabel>
							<Input dir="ltr" class="font-mono" type="password" required autocomplete="new-password" spellcheck="false" autofocus={Boolean(editing)}
								ref={(element: HTMLInputElement | null) => { field = element }} />
							{problems.value ? <FieldError>{problems.value}</FieldError> : <FieldDescription>Never shown again once saved.</FieldDescription>}
						</Field>
					</>}
					actions={<>
						<DialogClose class={buttonVariants({ variant: 'secondary' })}>Cancel</DialogClose>
						<Button type="submit" disabled={disabled}>{editing ? 'Change secret' : 'Add secret'}</Button>
					</>}
				/>

				<Confirm
					layer={removal}
					title={<>Remove <bdi class="font-mono">{removing}</bdi>?</>}
					description={`${data.target} no longer receives this value once the host applies the change.${warning(removing)}`}
					action="Remove secret"
					disabled={disabled}
					confirm={() => send([], [removing])}
					close={event => this.next(() => removal.hide(event))}
				/>
			</section>
		)
	}
}

export default Secrets
