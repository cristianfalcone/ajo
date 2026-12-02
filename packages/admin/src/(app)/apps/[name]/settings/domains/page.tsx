// An App's addresses: the automatic one the host gives it and the custom
// domains the Owner adds. Adding and verifying happen in one dialog (a drawer
// on a phone): the name, then the TXT record the host asks for, then its
// answer, which says what to change in DNS when it refuses.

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
import { TypographyMuted } from 'ajo-ui-playa/typography'
import type { DomainReceipt, DomainsData } from '../../../../../domains'
import { Confirm, layer, Sheet } from '../sheet'

// A success, in the words of its action.
const DONE: Record<string, string> = {
	active: 'Domain connected.',
	already_registered: 'Domain already connected.',
	removed: 'Domain removed.',
}

// What a refusal or failure means and what to change, most of it in DNS.
// `at` names the automatic address, which already points at this server.
const TROUBLE: Record<string, (domain: string, at: string) => string> = {
	txt_missing: domain => `No TXT record _ajo.${domain} with this value was found yet. Check its name and complete value at your DNS provider; a new record can take a few minutes to appear.`,
	dns_unavailable: domain => `The DNS lookup for _ajo.${domain} did not answer. Try again in a minute.`,
	challenge_expired: () => 'This TXT value expired. Show the new one, publish it in place of the old one, then verify.',
	tls_failed: (_, at) => `The TXT record matched, but no certificate could be issued. Point the domain at this server${at}, then verify again.`,
	origin_mismatch: () => 'Update the App to support this domain, then verify again.',
	reserved_domain: () => 'Names under this server’s own domain are reserved. Use a domain you own.',
	domain_claimed: () => 'Another App already uses this domain. Remove it there first.',
	app_domains_full: () => 'This App already has eight custom domains. Remove one before adding another.',
	registry_full: () => 'This server holds as many custom domains as it can. Remove one before adding another.',
	target_unavailable: () => 'This App has not been deployed on this server yet. Deploy it, then try again.',
	domain_missing: () => 'This domain is no longer registered. Add it again.',
	origin_in_use: () => 'This is the App’s primary URL. Change its primary URL before removing this domain.',
	origin_unavailable: () => 'The App’s primary URL could not be confirmed. Check the App, then try again.',
}

const trouble = (receipt: DomainReceipt, at: string) => TROUBLE[receipt.detail]?.(receipt.domain, at) ??
	`The domain change could not be completed.${/^[a-z0-9_]{1,64}$/.test(receipt.detail) ? ` The host reported ${receipt.detail}.` : ''}`

// What the request in the address came to, once the dialog that made it is closed.
const outcome = (data: DomainsData, at: string) => {
	const read = data.receipt
	const receipt = read?.kind === 'ok' ? read.record : undefined
	if (!receipt) return `${read?.kind === 'invalid' ? 'The receipt could not be verified.' : 'Waiting for a host receipt, or its retention period has ended.'} Check the result before submitting again.`
	if (receipt.state === 'pending') return 'Publish its TXT record, then choose Verify in its row.'
	return receipt.state === 'succeeded' ? DONE[receipt.detail] ?? 'Domain updated.' : trouble(receipt, at)
}

const Domains: Stateful<PageArgs<DomainsData>> = function* (args) {
	const request = action('request')
	const sheet = layer()
	const removal = layer()
	// The domain the dialog is about; undefined while it asks for a name.
	let subject: string | undefined
	// The name typed so far: the field keeps it through a refusal.
	let typed = ''
	let empty = false
	// The request in the address when the dialog opened: its answer is the page's, not the dialog's.
	let before: string | undefined
	let step: 'name' | 'verify' = 'name'
	// The TXT challenge the host last gave per domain: a public DNS value, never a credential.
	const challenges = new Map<string, { value: string; expires: number }>()
	let removing = ''

	const open = (domain?: string) => {
		if (request.error && !request.loading) request.reset()
		this.next(() => {
			subject = domain
			typed = ''
			empty = false
			before = args.data?.request?.id
			sheet.show()
		})
	}
	const send = (operation: string, domain: string) => {
		subject = domain
		void request.invoke({ operation, app: args.data!.target, domain })
	}
	const submit = (event: Event) => {
		event.preventDefault()
		if (!args.data?.operable || request.loading) return
		if (step === 'verify') return send('check', subject!)
		const domain = typed.trim().toLowerCase()
		if (domain) send('add', domain)
		else this.next(() => { empty = true })
	}

	for (args of this) {
		const data = args.data
		if (!data) {
			yield <section class="flex flex-col gap-4" aria-busy="true"><Skeleton class="h-9" /><Skeleton class="h-40" /></section>
			continue
		}

		const rows = data.domains.kind === 'ok' ? data.domains.record.rows : []
		const read = data.receipt
		const receipt = read?.kind === 'ok' ? read.record : undefined
		if (receipt?.state === 'pending' && receipt.challenge && receipt.expires) challenges.set(receipt.domain, { value: receipt.challenge, expires: receipt.expires })
		const automatic = data.defaultUrl && new URL(data.defaultUrl).hostname
		const at = automatic ? ` (the same address as ${automatic})` : ''

		// The dialog's own request: made since it opened, about its domain. A
		// success closes it and the page reports it.
		const own = sheet.open && data.request && data.request.id !== before && data.request.domain === subject
		if (own && receipt?.state === 'succeeded') sheet.hide()
		const waiting = request.loading || Boolean(sheet.open && own && read?.kind === 'missing')
		const problem = !sheet.open ? undefined
			: request.error ? request.error.message
			: own && read?.kind === 'invalid' ? 'The host’s answer could not be verified. Check the domain’s state before trying again.'
			: own && receipt && receipt.state !== 'pending' && receipt.state !== 'succeeded' ? trouble(receipt, at)
			: empty ? 'Enter a domain, such as shop.example.com.' : undefined
		step = subject !== undefined && (rows.some(row => row.name === subject) || challenges.has(subject)) ? 'verify' : 'name'
		const challenge = subject === undefined ? undefined : challenges.get(subject)
		const current = challenge && challenge.expires > data.now ? challenge : undefined
		if (removing && !rows.some(row => row.name === removing)) removal.hide()
		const disabled = request.loading || !data.operable

		yield (
			<section class="flex flex-col gap-4" aria-label="Domains">
				<div class="flex flex-wrap items-center justify-between gap-4">
					<TypographyMuted class="min-w-0 flex-1 basis-64">
						{automatic ? <>Visitors reach {data.target} at {data.defaultServing
							? <a href={data.defaultUrl} target="_blank" rel="noopener noreferrer" class="break-all text-foreground underline underline-offset-4">{automatic}</a>
							: <>{automatic}, once its certificate is confirmed,</>} and at the custom domains below.</>
							: `The host has not reported the automatic address of ${data.target} yet.`}
					</TypographyMuted>
					<Button type="button" disabled={disabled} set:onclick={() => open()}>
						<span aria-hidden="true" class="i-lucide-plus" />
						Add domain
					</Button>
				</div>
				{!data.operable && <TypographyMuted>Domain changes are unavailable on this server.</TypographyMuted>}
				{!sheet.open && request.error && <Alert variant="danger"><AlertTitle>Request not confirmed</AlertTitle><AlertDescription>{request.error.message}</AlertDescription></Alert>}
				{!sheet.open && data.request && (
					<Alert variant={!receipt || receipt.state === 'pending' ? 'info' : receipt.state === 'succeeded' ? 'success' : 'warning'}>
						<AlertTitle><bdi>{data.request.domain}</bdi></AlertTitle>
						<AlertDescription><span>{outcome(data, at)} <a href={`/apps/${data.target}/settings/domains`} class="underline underline-offset-4">Dismiss</a></span></AlertDescription>
					</Alert>
				)}
				{data.domains.kind !== 'ok' && <Alert variant="warning"><AlertTitle>Domain state unavailable</AlertTitle><AlertDescription>The host projection is missing or invalid. Domain status cannot be confirmed yet.</AlertDescription></Alert>}
				{data.domains.kind === 'ok' && (rows.length === 0 ? <TypographyMuted>No custom domains yet. Add one to serve {data.target} at an address you own.</TypographyMuted> : (
					<Table aria-label="Custom domains">
						<TableHeader><TableRow><TableHead>Domain</TableHead><TableHead><span class="sr-only">Actions</span></TableHead></TableRow></TableHeader>
						<TableBody>
							{rows.map(row => {
								const serving = row.active && data.certs.some(cert => cert.name === row.name && cert.status === 'ok')
								return (
									<TableRow key={row.name}>
										<TableCell class="whitespace-normal">
											{serving
												? <a href={`https://${row.name}`} target="_blank" rel="noopener noreferrer" class="break-all font-medium underline-offset-4 hover:underline">{row.name}</a>
												: <span class="break-all font-medium">{row.name}</span>}
											<span class="block text-muted-foreground">{serving ? 'Connected, HTTPS enabled'
												: row.active ? 'Connected, HTTPS not confirmed yet'
												: row.detail === 'issuing' ? 'TXT record verified, issuing its certificate'
												: 'Waiting for its TXT record'}</span>
										</TableCell>
										<TableCell class="text-end max-sm:ps-0">
											{!row.active && <Button type="button" size="sm" variant="ghost" disabled={disabled} set:onclick={() => open(row.name)}>Verify<span class="sr-only"> {row.name}</span></Button>}
											<Button type="button" size="sm" variant="danger-ghost" disabled={disabled} set:onclick={() => this.next(() => { removing = row.name; removal.show() })}>Remove<span class="sr-only"> {row.name}</span></Button>
										</TableCell>
									</TableRow>
								)
							})}
						</TableBody>
					</Table>
				))}

				<Sheet
					layer={sheet}
					close={event => this.next(() => sheet.hide(event))}
					submit={submit}
					title={step === 'verify' ? <>Verify <bdi>{subject}</bdi></> : 'Add domain'}
					description={step === 'verify'
						? `Publish its TXT record at your DNS provider, then verify. The domain must also point at this server${at}.`
						: `Visitors reach ${data.target} at a domain you own once its DNS points here.`}
					fields={step === 'verify' ? <>
						{current ? <>
							<dl class="navy grid gap-3 rounded-lg p-4 text-sm">
								<div><dt class="text-muted-foreground">Name</dt><dd dir="ltr" class="break-all font-mono">_ajo.{subject}</dd></div>
								<div><dt class="text-muted-foreground">Value</dt><dd dir="ltr" class="break-all font-mono">ajo-domain={current.value}</dd></div>
							</dl>
							<TypographyMuted>Keep the value in one TXT string. It expires at {new Date(current.expires * 1000).toISOString().slice(0, 16).replace('T', ' ')} UTC.</TypographyMuted>
						</> : (
							<div class="flex flex-wrap items-center gap-x-3 gap-y-2">
								<TypographyMuted>{challenge ? 'Its TXT value expired.' : 'Verify once its TXT record is published.'}</TypographyMuted>
								<Button type="button" size="sm" variant="outline" disabled={waiting || !data.operable} set:onclick={() => send('add', subject!)}>Show TXT record</Button>
							</div>
						)}
						{problem && <FieldError>{problem}</FieldError>}
					</> : (
						<Field invalid={Boolean(problem)} name="domain-name">
							<FieldLabel>Domain</FieldLabel>
							<Input dir="ltr" name="domain" required maxlength={253} autocomplete="off" autocapitalize="none" spellcheck="false" placeholder="shop.example.com"
								autofocus readonly={waiting} set:oninput={(event: Event) => { typed = (event.currentTarget as HTMLInputElement).value; if (empty) this.next(() => { empty = false }) }} />
							{problem ? <FieldError>{problem}</FieldError> : <FieldDescription>Such as example.com or www.example.com, one name at a time.</FieldDescription>}
						</Field>
					)}
					actions={<>
						<DialogClose class={buttonVariants({ variant: 'secondary' })}>{step === 'verify' ? 'Verify later' : 'Cancel'}</DialogClose>
						<Button type="submit" loading={waiting} disabled={!data.operable}>{step === 'verify' ? 'Verify domain' : 'Add domain'}</Button>
					</>}
				/>

				<Confirm
					layer={removal}
					title={<>Remove <bdi>{removing}</bdi>?</>}
					description={`Visitors can no longer reach ${data.target} at this address; its other domains stay. Type the domain to confirm.`}
					action="Remove domain"
					typed={removing}
					disabled={disabled}
					confirm={() => void request.invoke({ operation: 'remove', app: data.target, domain: removing, confirm: removing })}
					close={event => this.next(() => removal.hide(event))}
				/>
			</section>
		)
	}
}

export default Domains
