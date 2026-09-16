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
import type { Crew, Pending, Person } from './handler'

type Data = { accounts: Person[]; invitations: Pending[]; teams: Crew[] }

const DASH = '—'
const cell = 'font-mono text-xs'
const input = 'h-9 w-full rounded-md border border-input bg-transparent px-3 text-sm outline-none focus-visible:ring-2'

const People: Stateful<PageArgs<Data>> = function* (args) {

	const mint = action<{ token?: string }>('invite')
	const revoke = action('revoke')
	const found = action<{ id?: number }>('create')
	const claim = action('claim')
	const release = action('release')

	let open = false
	// The invite form's role choice, mirrored here so the team select renders
	// exactly when the role needs one.
	let role = 'developer'

	const toggle = () => {
		open = !open
		this.next()
	}

	const pick = (next: string) => {
		role = next
		this.next()
	}

	const submit = async (event: Event) => {
		event.preventDefault()
		const form = new FormData(event.currentTarget as HTMLFormElement)
		const crew = form.get('team')
		const minted = await mint.invoke({
			name: form.get('name') ?? '',
			role: form.get('role') ?? 'developer',
			...(role === 'developer' && crew ? { team: Number(crew) } : {}),
		})
		if (minted?.token) {
			open = false
			this.next()
		}
	}

	const gather = async (event: Event) => {
		event.preventDefault()
		const form = event.currentTarget as HTMLFormElement
		const name = new FormData(form).get('team-name')
		const made = await found.invoke({ name })
		if (made?.id !== undefined) form.reset()
	}

	const hold = async (event: Event, team: number) => {
		event.preventDefault()
		const form = event.currentTarget as HTMLFormElement
		const app = new FormData(form).get('app')
		await claim.invoke({ team, app })
		form.reset()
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
					<TypographyMuted>Manage people and their access to Apps.</TypographyMuted>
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
							Invite someone to join this server. Each invitation can be used once and expires in 24 hours.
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
									<input type="radio" name="role" value="developer" checked={role === 'developer'}
										set:onchange={() => pick('developer')} />
									developer
								</label>
								<label class="flex items-center gap-2">
									<input type="radio" name="role" value="owner" checked={role === 'owner'}
										set:onchange={() => pick('owner')} />
									owner
								</label>
							</fieldset>
							{/* A developer exists only inside a team: the select is the
							    scope, and without a team to pick the mint explains itself
							    instead of failing after the fact. */}
							{role === 'developer' && (
								<label class="grid min-w-44 gap-1.5 text-sm font-medium" for="invite-team">
									Team
									{(args.data?.teams ?? []).length === 0 ? (
										<TypographyMuted class="text-xs font-normal">
											Create a team first, then invite the developer to it.
										</TypographyMuted>
									) : (
										<select id="invite-team" name="team" class={input} disabled={mint.loading}>
											{(args.data?.teams ?? []).map(crew => (
												<option key={`t${crew.id}`} value={String(crew.id)}>{crew.name}</option>
											))}
										</select>
									)}
								</label>
							)}
							<Button type="submit" size="sm" disabled={mint.loading}>
								{mint.loading ? 'Creating…' : 'Create invitation'}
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
											<TypographyMuted class="text-xs">
												invited · not accepted
												{pending.team !== null && (() => {
													const crew = (args.data?.teams ?? []).find(candidate => candidate.id === pending.team)
													return crew ? ` · joins ${crew.name}` : ''
												})()}
											</TypographyMuted>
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

			<Card>
				<CardHeader>
					<CardTitle>Teams</CardTitle>
					<CardDescription>
						a team holds Apps; its developers operate exactly those Apps — production, staging and
						previews alike — and see nothing else
					</CardDescription>
				</CardHeader>
				<CardContent class="flex flex-col gap-4">
					<form set:onsubmit={gather} class="flex flex-wrap items-end gap-3">
						<label class="grid min-w-56 gap-1.5 text-sm font-medium" for="team-name">
							New team
							<input
								id="team-name"
								name="team-name"
								type="text"
								placeholder="platform"
								autocomplete="off"
								disabled={found.loading}
								class={input}
							/>
						</label>
						<Button type="submit" size="sm" disabled={found.loading}>Create</Button>
						{found.error && <TypographyMuted class="text-danger">{found.error.message}</TypographyMuted>}
					</form>

					{(args.data?.teams ?? []).length === 0 ? (
						<TypographyMuted class="text-xs">
							No teams yet. A team scopes its developers to the Apps it holds; the owner needs none.
						</TypographyMuted>
					) : (
						<Table>
							<TableHeader>
								<TableRow>
									<TableHead>Team</TableHead>
									<TableHead>Members</TableHead>
									<TableHead>Apps</TableHead>
								</TableRow>
							</TableHeader>
							<TableBody>
								{(args.data?.teams ?? []).map(crew => (
									<TableRow key={`team${crew.id}`}>
										<TableCell>
											<span class="text-sm font-medium">{crew.name}</span>
											<TypographyMuted class="block text-xs">{crew.created ?? DASH}</TypographyMuted>
										</TableCell>
										<TableCell>
											{crew.members.length === 0
												? <TypographyMuted class="text-xs">nobody yet — invite a developer into it</TypographyMuted>
												: (
													<span class="flex flex-col gap-0.5">
														{crew.members.map(member => (
															<span key={`m${crew.id}-${member.user}`} class="text-xs">
																{member.name || member.email}
																<TypographyMuted class="text-xs"> · {member.role}</TypographyMuted>
															</span>
														))}
													</span>
												)}
										</TableCell>
										<TableCell>
											<span class="flex flex-wrap items-center gap-1.5">
												{crew.claims.map(subject => {
													const app = subject.startsWith('app:') ? subject.slice(4) : subject
													return (
														<Chip key={`c${crew.id}-${subject}`} variant="secondary">
															{app}
															<button
																type="button"
																class="ml-1 opacity-70 hover:opacity-100"
																aria-label={`Remove ${app} access from ${crew.name}`}
																disabled={release.loading}
																set:onclick={() => void release.invoke({ team: crew.id, app })}
															>×</button>
														</Chip>
													)
												})}
												<form set:onsubmit={(event: Event) => void hold(event, crew.id)} class="inline-flex items-center gap-1.5">
													<input
														name="app"
														type="text"
														placeholder="app name"
														autocomplete="off"
														aria-label={`Add an App to ${crew.name}`}
														disabled={claim.loading}
														class="h-7 w-28 rounded-md border border-input bg-transparent px-2 font-mono text-xs outline-none focus-visible:ring-2"
													/>
													<Button type="submit" size="sm" variant="outline" disabled={claim.loading}>Add app</Button>
												</form>
											</span>
										</TableCell>
									</TableRow>
								))}
							</TableBody>
							<TableCaption>
								Claims name the App, never one environment: holding an App covers its staging and its
								previews. Releasing revokes nothing already running — it only takes the door away.
							</TableCaption>
						</Table>
					)}
					{claim.error && <TypographyMuted class="text-danger">{claim.error.message}</TypographyMuted>}
				</CardContent>
			</Card>
		</main>
		)
	}
}

export default People
