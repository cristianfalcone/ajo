// A token's plaintext exists only in the create action state. Route payloads
// carry metadata, so revisiting the page cannot reveal a credential again.

import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Button } from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { Input } from 'ajo-ui-playa/input'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyH2, TypographyMuted } from 'ajo-ui-playa/typography'
import { OneTimeSecret } from '../../../parts'
import type { Data } from './handler'

const Tokens: Stateful<PageArgs<Data>> = function* (args) {
	const create = action<{ token: string }>('create')
	const revoke = action('revoke')

	for (args of this) {
		if (!args.data) {
			yield (
				<section class="flex flex-col gap-6" aria-busy="true">
					<Skeleton class="h-8 w-36" />
					<Skeleton class="h-56" />
				</section>
			)
			continue
		}

		yield (
			<section class="flex flex-col gap-6">
				<header>
					<TypographyH2 class="border-b-0">Tokens</TypographyH2>
					<TypographyMuted>Manage your own deployment credentials.</TypographyMuted>
				</header>

				<Card size="sm">
					<CardHeader>
						<CardTitle>New deployment token</CardTitle>
						<CardDescription>
							Deploy to one App, including production, staging and previews. Expires in 90 days.
							Your current App permissions are checked each time the token is used.
						</CardDescription>
					</CardHeader>
					<CardContent>
						<form set:onsubmit={create.submit} class="flex flex-wrap items-end gap-4">
							<label class="grid min-w-44 flex-1 gap-1.5 text-sm font-medium" for="token-name">
								Name
								<Input id="token-name" name="name" required maxlength={64}
									autocomplete="off" placeholder="CI deployment" disabled={create.loading} />
							</label>
							<label class="grid min-w-44 flex-1 gap-1.5 text-sm font-medium" for="token-app">
								App
								<Input id="token-app" name="app" required maxlength={32}
									list="token-apps" autocomplete="off" placeholder="blog" disabled={create.loading} />
								<datalist id="token-apps">
									{args.data.apps.map(app => <option key={app} value={app} />)}
								</datalist>
								<span class="text-xs font-normal text-muted-foreground">Use the App name without an environment prefix.</span>
							</label>
							<Button type="submit" size="sm" disabled={create.loading || !!create.data?.token}>
								{create.loading ? 'Creating…' : 'Create token'}
							</Button>
						</form>
						{create.error && <p class="mt-3 text-sm text-danger" role="alert">{create.error.message}</p>}
					</CardContent>
				</Card>

				{create.data?.token && (
					<OneTimeSecret key={create.data.token} title="Token shown once" value={create.data.token} dismiss="Hide token" hide={create.reset}>
						<span class="block">Copy it now. After hiding it or leaving this page, create a new token if you need another copy.</span>
					</OneTimeSecret>
				)}

				<Card>
					<CardHeader>
						<CardTitle>Your tokens</CardTitle>
						<CardDescription>You can revoke a token even after losing access to its App.</CardDescription>
					</CardHeader>
					<CardContent>
						<Table>
							<TableHeader>
								<TableRow>
									<TableHead>Name</TableHead>
									<TableHead>Scope</TableHead>
									<TableHead>Created</TableHead>
									<TableHead>Expires</TableHead>
									<TableHead>Last used</TableHead>
									<TableHead class="text-right">Actions</TableHead>
								</TableRow>
							</TableHeader>
							<TableBody>
								{args.data.tokens.map(token => (
									<TableRow key={token.id}>
										<TableCell>{token.name}</TableCell>
										<TableCell class="font-mono text-xs">{token.subject ?? 'Global'}</TableCell>
										<TableCell class="font-mono text-xs">{token.created}</TableCell>
										<TableCell class="font-mono text-xs">{token.expiry ?? 'No expiry'}</TableCell>
										<TableCell class="font-mono text-xs">{token.last ?? 'Never'}</TableCell>
										<TableCell class="text-right">
											<Button type="button" size="sm" variant="ghost" class="text-danger" disabled={revoke.loading}
												aria-label={`Revoke ${token.name}`} set:onclick={() => void revoke.invoke({ id: token.id })}>
												Revoke
											</Button>
										</TableCell>
									</TableRow>
								))}
								{args.data.tokens.length === 0 && (
									<TableRow><TableCell colspan={6} class="text-muted-foreground">No tokens yet.</TableCell></TableRow>
								)}
							</TableBody>
						</Table>
						{revoke.error && <p class="mt-3 text-sm text-danger" role="alert">{revoke.error.message}</p>}
					</CardContent>
				</Card>
			</section>
		)
	}
}

export default Tokens
