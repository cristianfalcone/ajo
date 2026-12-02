// A token's plaintext exists only in the create action state. Route payloads
// carry metadata, so revisiting the page cannot reveal a credential again.

import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Button } from 'ajo-ui-playa/button'
import { Field, FieldDescription, FieldError, FieldGroup, FieldLabel, FieldRow } from 'ajo-ui-playa/field'
import { Input } from 'ajo-ui-playa/input'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyMuted } from 'ajo-ui-playa/typography'
import { Page, Section } from '../../../header'
import { OneTimeSecret } from '../../../parts'
import type { Data } from './handler'

const TITLE = 'Access tokens'
const LEAD = 'A token lets a script, such as kit deploy in CI, deploy one App as you.'

/** The date of an ISO timestamp, with the whole instant kept for machines. */
const day = (iso: string) => <time datetime={iso}>{iso.slice(0, 10)}</time>

const Tokens: Stateful<PageArgs<Data>> = function* (args) {
	const create = action<{ token: string }>('create')
	const revoke = action('revoke')
	let name: HTMLInputElement | null = null

	// Done drops the token and returns to the form, on its first field.
	const done = () => {
		create.reset()
		name?.focus()
	}

	for (args of this) {
		if (!args.data) {
			yield (
				<Page title={TITLE} lead={LEAD} busy>
					<Skeleton class="h-44 max-w-160" />
					<Skeleton class="h-40" />
				</Page>
			)
			continue
		}

		const token = create.data?.token

		yield (
			<Page title={TITLE} lead={LEAD}>
				<Section title="Create token" lead="It deploys one App, production, staging and previews alike, for 90 days. Your access to the App is checked each time it is used." class="max-w-160">
					<form set:onsubmit={create.submit} class="flex flex-col gap-4">
						<FieldGroup>
							<FieldRow>
								<Field name="token-name">
									<FieldLabel>Name</FieldLabel>
									<Input ref={(input: HTMLInputElement | null) => name = input} name="name" required maxlength={64} autocomplete="off" placeholder="CI deployment" disabled={create.loading} />
									<FieldDescription>Where it runs, so you can tell it apart.</FieldDescription>
								</Field>
								<Field name="token-app" invalid={!!create.error}>
									<FieldLabel>App</FieldLabel>
									<Input name="app" required maxlength={32} list="token-apps" autocomplete="off" placeholder="blog" disabled={create.loading} class="font-mono" />
									<datalist id="token-apps">
										{args.data.apps.map(app => <option key={app} value={app} />)}
									</datalist>
									{create.error
										? <FieldError>{create.error.message}</FieldError>
										: <FieldDescription>The App name, without an environment.</FieldDescription>}
								</Field>
							</FieldRow>
						</FieldGroup>
						<div>
							<Button type="submit" loading={create.loading} disabled={!!token}>Create token</Button>
						</div>
					</form>

					{token && (
						<div role="group" aria-label="New token" class="flex flex-col gap-3">
							<OneTimeSecret key={token} value={token} copy="Copy token"
								warning="Copy this token now. You will not see it again." />
							<div>
								<Button type="button" variant="secondary" set:onclick={done}>Done</Button>
							</div>
						</div>
					)}
				</Section>

				<Section title="Your tokens" lead="Revoke a token you no longer use. You can revoke one even after losing access to its App.">
					{args.data.tokens.length === 0 ? (
						<TypographyMuted>No tokens yet. Create one above to deploy from a script.</TypographyMuted>
					) : (
						<Table aria-label="Your tokens">
							<TableHeader>
								<TableRow>
									<TableHead>Name</TableHead>
									<TableHead>App</TableHead>
									<TableHead>Created</TableHead>
									<TableHead>Expires</TableHead>
									<TableHead>Last used</TableHead>
									<TableHead><span class="sr-only">Actions</span></TableHead>
								</TableRow>
							</TableHeader>
							<TableBody>
								{args.data.tokens.map(row => (
									<TableRow key={row.id}>
										<TableCell class="font-medium">{row.name}</TableCell>
										<TableCell class={row.subject ? 'font-mono' : undefined}>{row.subject?.startsWith('app:') ? row.subject.slice(4) : row.subject ?? 'Every App'}</TableCell>
										<TableCell class="font-mono">{day(row.created)}</TableCell>
										<TableCell class={row.expiry ? 'font-mono' : undefined}>{row.expiry ? day(row.expiry) : 'Never'}</TableCell>
										<TableCell class={row.last ? 'font-mono' : undefined}>{row.last ? day(row.last) : 'Never'}</TableCell>
										<TableCell class="text-end">
											<Button type="button" size="sm" variant="danger-ghost" disabled={revoke.loading}
												aria-label={`Revoke ${row.name}`} set:onclick={() => void revoke.invoke({ id: row.id })}>
												Revoke
											</Button>
										</TableCell>
									</TableRow>
								))}
							</TableBody>
						</Table>
					)}
					{revoke.error && <p class="text-sm text-danger" role="alert">{revoke.error.message}</p>}
				</Section>
			</Page>
		)
	}
}

export default Tokens
