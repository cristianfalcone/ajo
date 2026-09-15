import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import Button from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { TypographyH2, TypographyMuted } from 'ajo-ui-playa/typography'
import type { Domain, DomainsData } from '../../domains'

const input = 'h-9 rounded-md border border-input bg-transparent px-3 text-sm outline-none focus-visible:ring-2'

const Domains: Stateful<PageArgs<DomainsData>> = function* (args) {
	const request = action('request')
	let removing: Domain | undefined
	let confirmation = ''
	const cancel = () => this.next(() => { removing = undefined; confirmation = '' })

	for (args of this) {
		const data = args.data
		if (!data) {
			yield <main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8" aria-busy="true"><Skeleton class="h-8 w-36" /><Skeleton class="h-56" /></main>
			continue
		}
		const receipt = data.receipt?.kind === 'ok' ? data.receipt.record : undefined
		const pending = receipt?.state === 'pending' && receipt.expires > data.now
		const rows = data.domains.kind === 'ok' ? data.domains.record.domains : []
		if (removing && !rows.some(row => row.app === removing!.app && row.name === removing!.name)) { removing = undefined; confirmation = '' }
		const disabled = request.loading || !data.operable
		yield (
			<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
				<header><TypographyH2 class="border-b-0">Domains</TypographyH2><TypographyMuted>One custom domain per production App.</TypographyMuted></header>
				<Card size="sm">
					<CardHeader><CardTitle>Register a domain</CardTitle><CardDescription>
						Use the exact lowercase name. The host namespace and previews are reserved; www is not added automatically.
					</CardDescription></CardHeader>
					<CardContent>
						<form set:onsubmit={request.submit} class="flex flex-wrap items-end gap-4">
							<input type="hidden" name="operation" value="add" />
							<label class="grid min-w-44 flex-1 gap-1.5 text-sm font-medium" for="domain-app">Production App
								<input id="domain-app" name="app" required maxlength={32} list="domain-apps" autocomplete="off" class={input} disabled={disabled} />
								<datalist id="domain-apps">{data.apps.map(app => <option key={app} value={app} />)}</datalist>
							</label>
							<label class="grid min-w-44 flex-1 gap-1.5 text-sm font-medium" for="domain-name">Domain
								<input id="domain-name" name="domain" required maxlength={253} autocomplete="off" placeholder="example.com" class={input} disabled={disabled} />
							</label>
							<Button type="submit" size="sm" disabled={disabled}>Register</Button>
						</form>
						{!data.operable && <p class="mt-3 text-sm text-muted-foreground">Domain operations are not mounted on this admin.</p>}
					</CardContent>
				</Card>
				{request.error && <Alert variant="danger"><AlertTitle>Request not confirmed</AlertTitle><AlertDescription>{request.error.message}</AlertDescription></Alert>}
				{data.request && (
					<Alert variant={!receipt || pending ? 'info' : receipt.state === 'succeeded' ? 'success' : 'warning'}>
						<AlertTitle>{data.request.operation} · {data.request.domain}</AlertTitle>
						<AlertDescription>
							{!receipt ? <span>{data.receipt?.kind === 'invalid' ? 'The receipt could not be verified.' : 'Waiting for a host receipt, or its retention period has ended.'} Completion is not confirmed. Do not retry blindly.</span> : (
								<><span class="block">Host result: {receipt.state} · {receipt.detail}</span>
								{receipt.state === 'pending' && (pending ? <>
									<span class="mt-2 block">Publish this DNS TXT record:</span>
									<code class="block break-all">_ajo.{receipt.domain}</code>
									<code class="block break-all">ajo-domain={receipt.challenge}</code>
									<span class="block">Expires: {new Date(receipt.expires * 1000).toISOString()}. Keep the complete value in one TXT string.</span>
								</> : <span class="block">The TXT challenge has expired. Use Get TXT to request a fresh challenge.</span>)}
								{receipt.detail === 'origin_mismatch' && <span class="block">APP_URL does not match the required origin in both the host env-file and the running container.</span>}
								{receipt.detail === 'origin_in_use' && <span class="block">The running App still uses this origin. Prepare its replacement APP_URL before removal.</span>}
								</>
							)}
							<a href="/domains" class="mt-2 inline-block underline">Dismiss result</a>
						</AlertDescription>
					</Alert>
				)}
				{data.domains.kind !== 'ok' && <Alert variant="warning"><AlertTitle>Domain state unavailable</AlertTitle><AlertDescription>The host projection is missing or invalid. No registration or activation can be confirmed.</AlertDescription></Alert>}
				{data.domains.kind === 'ok' && rows.length === 0 && <TypographyMuted>No domains registered.</TypographyMuted>}
				{rows.map(row => {
					const cert = data.certs.find(cert => cert.name === row.name)
					const active = row.active && cert?.status === 'ok'
					return <Card key={row.app} size="sm">
						<CardHeader><CardTitle>{row.name}</CardTitle><CardDescription>{row.app} · {active ? 'Active' : 'Activation not confirmed'}</CardDescription></CardHeader>
						<CardContent>
							<p class="text-sm">Required origin: <code>https://{row.name}</code></p>
							<p class="text-sm">APP_URL: {row.active ? 'Confirmed match' : row.detail === 'origin_mismatch' ? 'Does not match' : 'Not confirmed'}</p>
							<p class="text-sm">Host: {row.detail} · Certificate: {cert ? `${cert.status} · ${cert.detail}` : 'Not confirmed'}</p>
							<p class="mt-2 text-sm text-muted-foreground">Point this domain to the host. Explicitly prepare APP_URL in the App env-file and running container with the required HTTPS origin before Check and activate. This screen does not change APP_URL.</p>
							<div class="mt-3 flex flex-wrap gap-2">
								<Button type="button" size="sm" variant="outline" disabled={disabled} set:onclick={() => void request.invoke({ operation: 'add', app: row.app, domain: row.name })}>Get TXT</Button>
								<Button type="button" size="sm" disabled={disabled} set:onclick={() => void request.invoke({ operation: 'check', app: row.app, domain: row.name })}>Check and activate</Button>
								<Button type="button" size="sm" variant="ghost" class="text-danger" disabled={disabled} set:onclick={() => this.next(() => { removing = row; confirmation = '' })}>Remove {row.name}</Button>
								{active && <a href={`https://${row.name}`} target="_blank" rel="noopener noreferrer" class="inline-flex h-8 items-center text-sm underline">Open domain</a>}
							</div>
						</CardContent>
					</Card>
				})}
				{removing && <Alert variant="danger" key={removing.name}>
					<AlertTitle>Remove {removing.name}</AlertTitle>
					<AlertDescription>
						<span class="block">Prepare a replacement APP_URL and run the App with it first. Removal withdraws this domain’s routing and TLS. Type the exact domain to confirm.</span>
						<span class="mt-2 flex flex-wrap gap-2">
							<input aria-label="Type the domain to confirm removal" class={input} set:oninput={event => this.next(() => { confirmation = (event.target as HTMLInputElement).value })} />
							<Button type="button" size="sm" variant="danger" disabled={disabled || confirmation !== removing.name}
								set:onclick={() => { if (removing) void request.invoke({ operation: 'remove', app: removing.app, domain: removing.name, confirm: confirmation }) }}>Confirm removal</Button>
							<Button type="button" size="sm" variant="outline" set:onclick={cancel}>Cancel</Button>
						</span>
					</AlertDescription>
				</Alert>}
			</main>
		)
	}
}
export default Domains
