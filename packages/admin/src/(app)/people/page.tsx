// People: the accounts, the pending invitations, and the one-time token band.
// The token lives only in this component's action state — the loader never
// carries it — and hiding it is final: there is nothing to show again, only a
// revoke and a fresh mint. Inputs are plain elements on purpose, same as the
// claim screen: the input families carry budget these two fields do not
// justify.

import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import Button from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import Chip from 'ajo-ui-playa/chip'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCaption, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyH2, TypographyInlineCode, TypographyMuted } from 'ajo-ui-playa/typography'
import type { Pending, Person } from './handler'

type Data = { accounts: Person[]; invitations: Pending[] }

const DASH = '—'
const cell = 'font-mono text-xs'
const input = 'h-9 w-full rounded-md border border-input bg-transparent px-3 text-sm outline-none focus-visible:ring-2'

const People: Stateful<PageArgs<Data>> = function* (args) {

	const mint = action<{ token?: string }>('invite')
	const revoke = action('revoke')

	let open = false

	const toggle = () => {
		open = !open
		this.next()
	}

	const submit = async (event: Event) => {
		event.preventDefault()
		const form = new FormData(event.currentTarget as HTMLFormElement)
		const minted = await mint.invoke({ name: form.get('name') ?? '', role: form.get('role') ?? 'developer' })
		if (minted?.token) {
			open = false
			this.next()
		}
	}

	const copy = () => {
		if (mint.data?.token) void navigator.clipboard?.writeText(mint.data.token)
	}

	const hide = () => mint.reset()

	for (args of this) {
		// The empty navigation frame is a skeleton, not a flash of zero
		// accounts pretending nobody exists. `!data` alone, deliberately:
		// hydration and navigation both pass frames where loading already
		// reads false while no payload has landed — seen live 2026-08-06 —
		// and an absent payload is never a report the host made.
		if (!args.data) {
			yield (
				<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8" aria-busy="true">
					<div class="flex flex-col gap-2">
						<Skeleton class="h-8 w-36" />
						<Skeleton class="h-4 w-80" />
					</div>
					<Skeleton class="h-72" />
				</main>
			)
			continue
		}

		yield (
		<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
			<header class="flex items-start justify-between gap-4">
				<div>
					<TypographyH2 class="border-b-0">People</TypographyH2>
					<TypographyMuted>Passkeys only — no passwords, no recovery email</TypographyMuted>
				</div>
				<Button type="button" size="sm" set:onclick={toggle} disabled={mint.loading}>
					{open ? 'Cancel' : 'Create invitation'}
				</Button>
			</header>

			{open && (
				<Card size="sm">
					<CardHeader>
						<CardTitle>New invitation</CardTitle>
						<CardDescription>
							Single use, 24 hours. The token is shown once, right here; the row keeps only its hash.
						</CardDescription>
					</CardHeader>
					<CardContent>
						<form set:onsubmit={submit} class="flex flex-wrap items-end gap-4">
							<label class="grid min-w-56 flex-1 gap-1.5 text-sm font-medium" for="invite-name">
								Name
								<input
									id="invite-name"
									name="name"
									type="text"
									placeholder="Who is this for (optional)"
									autocomplete="off"
									disabled={mint.loading}
									class={input}
								/>
							</label>
							<fieldset class="flex items-center gap-4 text-sm" disabled={mint.loading}>
								<legend class="mb-1.5 text-sm font-medium">Role</legend>
								<label class="flex items-center gap-2">
									<input type="radio" name="role" value="developer" checked />
									developer
								</label>
								<label class="flex items-center gap-2">
									<input type="radio" name="role" value="owner" />
									owner
								</label>
							</fieldset>
							<Button type="submit" size="sm" disabled={mint.loading}>
								{mint.loading ? 'Minting…' : 'Mint token'}
							</Button>
						</form>
						{mint.error && (
							<TypographyMuted class="mt-3 text-danger">{mint.error.message}</TypographyMuted>
						)}
					</CardContent>
				</Card>
			)}

			{mint.data?.token && (
				<Alert variant="warning">
					<span data-slot="alert-icon" class="i-lucide-ticket" />
					<AlertTitle>Invitation token — shown exactly once</AlertTitle>
					<AlertDescription>
						<span class="my-2 block break-all rounded-md bg-background/60 px-3 py-2 font-mono text-xs">
							{mint.data.token}
						</span>
						<span class="block">
							Share the claim link: <TypographyInlineCode>/claim/{mint.data.token}</TypographyInlineCode>
						</span>
						<span class="mt-3 flex items-center gap-3">
							<Button type="button" size="sm" set:onclick={copy}>Copy token</Button>
							<Button type="button" size="sm" variant="outline" set:onclick={hide}>
								I copied it — hide
							</Button>
							<TypographyMuted class="text-xs">
								once hidden it cannot be shown again; revoke and mint another
							</TypographyMuted>
						</span>
					</AlertDescription>
				</Alert>
			)}

			<Card>
				<CardHeader>
					<CardTitle>Accounts</CardTitle>
					<CardDescription>
						{args.data ? `${args.data.accounts.length} accounts · ${args.data.invitations.length} pending invitations` : DASH}
					</CardDescription>
				</CardHeader>
				<CardContent>
					<Table>
						<TableHeader>
							<TableRow>
								<TableHead>Account</TableHead>
								<TableHead>Role</TableHead>
								<TableHead>Passkeys</TableHead>
								<TableHead>Since</TableHead>
								<TableHead class="text-right">Actions</TableHead>
							</TableRow>
						</TableHeader>
						<TableBody>
							{(args.data?.accounts ?? []).map(person => (
								<TableRow key={`u${person.id}`}>
									<TableCell>
										<span class="flex flex-col">
											<span class="text-sm font-medium">{person.name || person.email}</span>
											<TypographyMuted class="text-xs">{person.email}</TypographyMuted>
										</span>
									</TableCell>
									<TableCell>
										{person.role
											? <Chip variant={person.role === 'owner' ? 'default' : 'secondary'}>{person.role}</Chip>
											: <Chip variant="outline">none</Chip>}
									</TableCell>
									<TableCell class={person.passkeys === 0 ? 'text-warning' : undefined}>
										{person.passkeys === 0 ? 'none yet' : person.passkeys}
									</TableCell>
									<TableCell class={cell}>{person.created ?? DASH}</TableCell>
									<TableCell class="text-right">
										<TypographyMuted class="text-xs">{DASH}</TypographyMuted>
									</TableCell>
								</TableRow>
							))}
							{(args.data?.invitations ?? []).map(pending => (
								<TableRow key={pending.id}>
									<TableCell>
										<span class="flex flex-col">
											<span class="text-sm font-medium">{pending.name || DASH}</span>
											<TypographyMuted class="text-xs">invited · not accepted</TypographyMuted>
										</span>
									</TableCell>
									<TableCell><Chip variant="outline">{pending.role}</Chip></TableCell>
									<TableCell><Chip variant="warning">pending</Chip></TableCell>
									<TableCell class={cell}>expires {pending.expiry}</TableCell>
									<TableCell class="text-right">
										<Button
											type="button"
											size="sm"
											variant="ghost"
											class="text-danger"
											disabled={revoke.loading}
											set:onclick={() => void revoke.invoke({ id: pending.id })}
										>
											Revoke
										</Button>
									</TableCell>
								</TableRow>
							))}
						</TableBody>
						<TableCaption>
							Accounts hold a hashed credential set; pending rows hold only the token's hash. Nothing on
							this screen can reveal a token that already left it.
						</TableCaption>
					</Table>
				</CardContent>
			</Card>
		</main>
		)
	}
}

export default People
