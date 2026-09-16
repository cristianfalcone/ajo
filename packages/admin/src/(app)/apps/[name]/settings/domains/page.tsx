import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import Button from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { TypographyMuted } from 'ajo-ui-playa/typography'
import type { Domain, DomainsData } from '../../../../../domains'

const outcomes: Record<string, string> = {
	active: 'Domain connected.',
	removed: 'Domain removed.',
	app_domains_full: 'This App already has eight custom domains. Remove one before adding another.',
	update_required: 'Deploy this App with the current runtime, then verify the domain again.',
	origin_mismatch: 'Update the App to support this domain, then verify again.',
	origin_in_use: 'This is the App’s primary URL. Change its primary URL before removing this domain.',
}

const input = 'h-9 rounded-md border border-input bg-transparent px-3 text-sm outline-none focus-visible:ring-2'

const Domains: Stateful<PageArgs<DomainsData>> = function* (args) {
	const request = action('request')
	let removing: Domain | undefined
	let confirmation = ''
	const cancel = () => this.next(() => { removing = undefined; confirmation = '' })

	for (args of this) {
		const data = args.data
		if (!data) {
			yield <section class="flex flex-col gap-6" aria-busy="true"><Skeleton class="h-8 w-36" /><Skeleton class="h-56" /></section>
			continue
		}
		const receipt = data.receipt?.kind === 'ok' ? data.receipt.record : undefined
		const pending = receipt?.state === 'pending' && receipt.expires > data.now
		const rows = data.domains.kind === 'ok' ? data.domains.record.domains : []
		if (removing && !rows.some(row => row.app === removing!.app && row.name === removing!.name)) { removing = undefined; confirmation = '' }
		const disabled = request.loading || !data.operable
		yield (
			<section class="flex flex-col gap-6" aria-label="Domains">
				<Card size="sm">
					<CardHeader><CardTitle>Automatic domain</CardTitle><CardDescription>Included with this App. Custom domains work alongside this address.</CardDescription></CardHeader>
					<CardContent>
						{data.defaultUrl ? <p class="break-all font-mono text-sm">{data.defaultServing
							? <a href={data.defaultUrl} target="_blank" rel="noopener noreferrer" class="underline">{data.defaultUrl}</a>
							: <>{data.defaultUrl}<span class="block font-sans text-muted-foreground">Certificate not confirmed yet.</span></>}</p>
							: <TypographyMuted>The host has not reported this App's address yet.</TypographyMuted>}
					</CardContent>
				</Card>
				<Card size="sm">
					<CardHeader><CardTitle>Add a custom domain</CardTitle><CardDescription>
						Enter a domain you own, such as example.com or www.example.com. Each name is added separately.
					</CardDescription></CardHeader>
					<CardContent>
						<form set:onsubmit={request.submit} class="flex flex-wrap items-end gap-4">
							<input type="hidden" name="operation" value="add" />
							<input type="hidden" name="app" value={data.target} />
							<label class="grid min-w-44 flex-1 gap-1.5 text-sm font-medium" for="domain-name">Domain
								<input id="domain-name" name="domain" required maxlength={253} autocomplete="off" placeholder="example.com" class={input} disabled={disabled} />
							</label>
							<Button type="submit" size="sm" disabled={disabled}>Add domain</Button>
						</form>
						{!data.operable && <p class="mt-3 text-sm text-muted-foreground">Domain changes are unavailable on this server.</p>}
					</CardContent>
				</Card>
				{request.error && <Alert variant="danger"><AlertTitle>Request not confirmed</AlertTitle><AlertDescription>{request.error.message}</AlertDescription></Alert>}
				{data.request && (
					<Alert variant={!receipt || pending ? 'info' : receipt.state === 'succeeded' ? 'success' : 'warning'}>
						<AlertTitle>{data.request.domain}</AlertTitle>
						<AlertDescription>
							{!receipt ? <span>{data.receipt?.kind === 'invalid' ? 'The receipt could not be verified.' : 'Waiting for a host receipt, or its retention period has ended.'} Check the result before submitting again.</span> : (
								<><span class="block">{outcomes[receipt.detail] ?? (receipt.state === 'pending' ? 'Verify domain ownership' : receipt.state === 'succeeded' ? 'Domain updated.' : 'The domain change could not be completed.')}</span>
								{receipt.state === 'pending' && (pending ? <>
									<span class="mt-2 block">Publish this DNS TXT record:</span>
									<code class="block break-all">_ajo.{receipt.domain}</code>
									<code class="block break-all">ajo-domain={receipt.challenge}</code>
									<span class="block">Expires: {new Date(receipt.expires * 1000).toISOString()}. Keep the complete value in one TXT string.</span>
								</> : <span class="block">The TXT challenge has expired. Use Get TXT to request a fresh challenge.</span>)}
								{receipt.state !== 'pending' && receipt.state !== 'succeeded' && <details class="mt-2"><summary class="cursor-pointer">Details</summary><span>{receipt.state} · {receipt.detail}</span></details>}
								</>
							)}
							<a href={`/apps/${data.target}/settings/domains`} class="mt-2 inline-block underline">Dismiss result</a>
						</AlertDescription>
					</Alert>
				)}
				{data.domains.kind !== 'ok' && <Alert variant="warning"><AlertTitle>Domain state unavailable</AlertTitle><AlertDescription>The host projection is missing or invalid. Domain status cannot be confirmed yet.</AlertDescription></Alert>}
				{data.domains.kind === 'ok' && rows.length === 0 && <TypographyMuted>No custom domains registered for this App.</TypographyMuted>}
				{rows.map(row => {
					const cert = data.certs.find(cert => cert.name === row.name)
					const active = row.active && cert?.status === 'ok'
					return <Card key={row.name} size="sm">
						<CardHeader><CardTitle>{row.name}</CardTitle><CardDescription>{active ? 'Active' : 'Activation not confirmed'}</CardDescription></CardHeader>
						<CardContent>
							<p class="text-sm">{active ? 'Connected · HTTPS enabled' : 'Point the domain to this server and add the DNS verification record.'}</p>
							{!active && <p class="mt-2 text-sm text-muted-foreground">Use Get TXT for the verification record, then choose Verify domain.</p>}
							{!active && <details class="mt-2 text-sm text-muted-foreground"><summary class="cursor-pointer">Connection details</summary><p class="mt-2">{row.detail} · HTTPS: {cert ? `${cert.status} · ${cert.detail}` : 'Not confirmed'}</p></details>}
							<div class="mt-3 flex flex-wrap gap-2">
								<>{!active && <Button type="button" size="sm" variant="outline" disabled={disabled} set:onclick={() => void request.invoke({ operation: 'add', app: row.app, domain: row.name })}>Get TXT</Button>}</>
								<>{!active && <Button type="button" size="sm" disabled={disabled} set:onclick={() => void request.invoke({ operation: 'check', app: row.app, domain: row.name })}>Verify domain</Button>}</>
								<Button type="button" size="sm" variant="ghost" class="text-danger" disabled={disabled} set:onclick={() => this.next(() => { removing = row; confirmation = '' })}>Remove {row.name}</Button>
								{active && <a href={`https://${row.name}`} target="_blank" rel="noopener noreferrer" class="inline-flex h-8 items-center text-sm underline">Open domain</a>}
							</div>
						</CardContent>
					</Card>
				})}
				{removing && <Alert variant="danger" key={`remove:${removing.name}`}>
					<AlertTitle>Remove {removing.name}</AlertTitle>
					<AlertDescription>
						<span class="block">Visitors will no longer be able to use this domain. Other App domains remain available. Type the exact domain to confirm.</span>
						<span class="mt-2 flex flex-wrap gap-2">
							<input aria-label="Type the domain to confirm removal" class={input} set:oninput={event => this.next(() => { confirmation = (event.target as HTMLInputElement).value })} />
							<Button type="button" size="sm" variant="danger" disabled={disabled || confirmation !== removing.name}
								set:onclick={() => { if (removing) void request.invoke({ operation: 'remove', app: removing.app, domain: removing.name, confirm: confirmation }) }}>Confirm removal</Button>
							<Button type="button" size="sm" variant="outline" set:onclick={cancel}>Cancel</Button>
						</span>
					</AlertDescription>
				</Alert>}
			</section>
		)
	}
}
export default Domains
