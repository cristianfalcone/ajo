// A token's plaintext exists only in the create action state. Route payloads
// carry metadata, so revisiting the page cannot reveal a credential again.

import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import Button from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyH2, TypographyMuted } from 'ajo-ui-playa/typography'
import type { Data } from './handler'

const input = 'h-9 w-full rounded-md border border-input bg-transparent px-3 text-sm outline-none focus-visible:ring-2'

const Tokens: Stateful<PageArgs<Data>> = function* (args) {
	const create = action<{ token: string }>('create')
	const revoke = action('revoke')
	let copied = false
	let copying = false
	let problem = ''

	const copy = async () => {
		if (!create.data?.token || copying) return
		copying = true
		problem = ''
		this.next()
		try {
			await navigator.clipboard.writeText(create.data.token)
			copied = true
		} catch {
			problem = 'Copy failed. Select and copy the token below.'
		} finally {
			copying = false
			this.next()
		}
	}

	const hide = () => {
		copied = false
		problem = ''
		create.reset()
	}

	for (args of this) {
		if (!args.data) {
			yield (
				<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8" aria-busy="true">
					<Skeleton class="h-8 w-36" />
					<Skeleton class="h-56" />
				</main>
			)
			continue
		}

		yield (
			<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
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
								<input id="token-name" name="name" type="text" required maxlength={64}
									autocomplete="off" placeholder="CI deployment" class={input} disabled={create.loading} />
							</label>
							<label class="grid min-w-44 flex-1 gap-1.5 text-sm font-medium" for="token-app">
								App
								<input id="token-app" name="app" type="text" required maxlength={32}
									list="token-apps" autocomplete="off" placeholder="blog" class={input} disabled={create.loading} />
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
					<Alert variant="warning">
						<AlertTitle>Token shown once</AlertTitle>
						<AlertDescription>
							<span class="my-2 block break-all rounded-md bg-background/60 px-3 py-2 font-mono text-xs">
								{create.data.token}
							</span>
							<span class="block">Copy it now. After hiding it or leaving this page, create a new token if you need another copy.</span>
							<span class="mt-3 flex flex-wrap items-center gap-3">
								<Button type="button" size="sm" set:onclick={copy} disabled={copying}>
									{copied ? 'Copied' : 'Copy token'}
								</Button>
								<Button type="button" size="sm" variant="outline" set:onclick={hide} disabled={copying}>Hide token</Button>
							</span>
							{problem && <span class="mt-2 block" role="alert">{problem}</span>}
						</AlertDescription>
					</Alert>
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
			</main>
		)
	}
}

export default Tokens
