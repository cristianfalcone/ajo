// People: the accounts, the open invitations and the teams. An invitation's
// claim link lives only in the Invite dialog's action state (the loader never
// carries it), and closing the dialog drops it for good: there is nothing to
// show again, only a revoke and a fresh invitation.

import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Button, buttonVariants } from 'ajo-ui-playa/button'
import { Chip } from 'ajo-ui-playa/chip'
import { Dialog, DialogClose, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle, DialogTrigger } from 'ajo-ui-playa/dialog'
import { Field, FieldDescription, FieldError, FieldGroup, FieldLabel } from 'ajo-ui-playa/field'
import { Input } from 'ajo-ui-playa/input'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyMuted } from 'ajo-ui-playa/typography'
import { Page, Section } from '../../header'
import { OneTimeSecret } from '../../parts'
import type { Crew, Pending, Person } from './handler'

type Data = { accounts: Person[]; invitations: Pending[]; teams: Crew[] }

const TITLE = 'People'
const LEAD = 'Everyone who can sign in to this server, the invitations still open, and the teams that scope developers.'

/** The date of a timestamp. */
const day = (stamp: string) => stamp.slice(0, 10)
/** The minute of an ISO timestamp, in UTC. */
const minute = (iso: string) => `${iso.slice(0, 16).replace('T', ' ')} UTC`

/** What an invitation or an account may do, in words. */
const access = (role: string, team: number | null, teams: Crew[]) => {
	if (role === 'owner') return 'Owner'
	const crew = teams.find(candidate => candidate.id === team)
	return crew ? `Developer on ${crew.name}` : 'Developer'
}

/**
 * Invite someone, in a dialog: every field has a default (a developer on the
 * first team), so the invitation is one submit away. The answer replaces the
 * form with the full claim link on the navy carpet, once.
 */
const Invite: Stateful<{ teams: Crew[] }> = function* (args) {
	const mint = action<{ token?: string }>('invite')
	let open = false

	// Closing, however it happens, drops the link: the dialog opens on a fresh form.
	const set = (next: boolean) => this.next(() => {
		open = next
		if (!next) mint.reset()
	})

	const submit = async (event: Event) => {
		event.preventDefault()
		const form = new FormData(event.currentTarget as HTMLFormElement)
		const [role, team] = String(form.get('access')).split(':')
		await mint.invoke({ name: form.get('name') ?? '', role, ...(team ? { team: Number(team) } : {}) })
	}

	for (args of this) {
		const token = mint.data?.token
		const teams = args.teams
		yield (
			<Dialog open={open} onOpenChange={set}>
				<DialogTrigger class={buttonVariants()}>
					<span aria-hidden="true" class="i-lucide-user-plus" />
					Invite someone
				</DialogTrigger>
				<DialogContent>
					{token ? (
						<>
							<DialogHeader>
								<DialogTitle>Invitation ready</DialogTitle>
								<DialogDescription>Send this link to the person you invited. It creates their account once, within 24 hours.</DialogDescription>
							</DialogHeader>
							<OneTimeSecret key={token} value={new URL(`/claim/${token}`, location.origin).href}
								copy="Copy link" warning="Copy the link now. You will not see it again." />
							<DialogFooter>
								<DialogClose class={buttonVariants({ variant: 'secondary' })}>Done</DialogClose>
							</DialogFooter>
						</>
					) : (
						<form set:onsubmit={submit} class="contents">
							<DialogHeader>
								<DialogTitle>Invite someone</DialogTitle>
								<DialogDescription>They get a link to create their account with a passkey. It works once, within 24 hours.</DialogDescription>
							</DialogHeader>
							<FieldGroup>
								<Field name="invite-name">
									<FieldLabel>Name</FieldLabel>
									<Input name="name" maxlength={128} autocomplete="off" placeholder="Ada Lovelace" disabled={mint.loading} />
									<FieldDescription>Optional, to tell the invitation apart.</FieldDescription>
								</Field>
								<Field name="invite-access" invalid={!!mint.error}>
									<FieldLabel for="invite-access">Access</FieldLabel>
									{/* A native select: two to a few options, no popup to position. */}
									<div class="relative">
										<select id="invite-access" name="access" required disabled={mint.loading}
											aria-describedby="invite-access-message" aria-invalid={mint.error ? 'true' : undefined}
											class="h-control w-full appearance-none py-1 ps-3 pe-9 text-base playa-field playa-disabled sm:text-sm">
											{teams.length === 0 && <option value="" disabled selected>Choose access</option>}
											{teams.map(crew => (
												<option key={`t${crew.id}`} value={`developer:${crew.id}`}>Developer on {crew.name}</option>
											))}
											<option value="owner">Owner, with access to everything</option>
										</select>
										<span aria-hidden="true" class="i-lucide-chevron-down pointer-events-none absolute end-3 top-1/2 size-4 -translate-y-1/2 opacity-50" />
									</div>
									{mint.error
										? <FieldError id="invite-access-message">{mint.error.message}</FieldError>
										: (
											<FieldDescription id="invite-access-message">
												{teams.length === 0 ? 'Create a team first to invite a developer.' : 'A developer works only on the Apps of their team.'}
											</FieldDescription>
										)}
								</Field>
							</FieldGroup>
							<DialogFooter>
								<DialogClose class={buttonVariants({ variant: 'secondary' })}>Cancel</DialogClose>
								<Button type="submit" loading={mint.loading}>Create invitation</Button>
							</DialogFooter>
						</form>
					)}
				</DialogContent>
			</Dialog>
		)
	}
}

Invite.attrs = { class: 'contents' }

const People: Stateful<PageArgs<Data>> = function* (args) {

	const revoke = action('revoke')
	const found = action<{ id?: number }>('create')
	const claim = action('claim')
	const release = action('release')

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

	for (args of this) {
		// The empty navigation frame is a skeleton, not a flash of zero
		// accounts pretending nobody exists. `!data` alone, deliberately:
		// hydration and navigation both pass frames where loading already
		// reads false while no payload has landed, and an absent payload is
		// never a report the host made.
		if (!args.data) {
			yield (
				<Page title={TITLE} lead={LEAD} busy>
					<Skeleton class="h-48" />
					<Skeleton class="h-40" />
				</Page>
			)
			continue
		}

		const { accounts, invitations, teams } = args.data

		yield (
			<Page title={TITLE} lead={LEAD} action={<Invite teams={teams} />}>
				<Section title="Accounts">
					<Table aria-label="Accounts">
						<TableHeader>
							<TableRow>
								<TableHead>Name</TableHead>
								<TableHead>Role</TableHead>
								<TableHead>Passkeys</TableHead>
								<TableHead>Since</TableHead>
							</TableRow>
						</TableHeader>
						<TableBody>
							{accounts.map(person => (
								<TableRow key={`u${person.id}`}>
									<TableCell>
										<span class="flex flex-col">
											<span class="font-medium">{person.name || person.email}</span>
											<span class="text-muted-foreground">{person.email}</span>
										</span>
									</TableCell>
									<TableCell>
										{person.role
											? <Chip variant={person.role === 'owner' ? 'default' : 'secondary'}>{person.role === 'owner' ? 'Owner' : 'Developer'}</Chip>
											: <Chip variant="outline">No role</Chip>}
									</TableCell>
									<TableCell class={person.passkeys === 0 ? 'text-warning' : undefined}>
										{person.passkeys === 0 ? 'None yet' : person.passkeys}
									</TableCell>
									<TableCell class={person.created ? 'font-mono' : undefined}>{person.created ? day(person.created) : 'Unknown'}</TableCell>
								</TableRow>
							))}
						</TableBody>
					</Table>
				</Section>

				<Section title="Open invitations" lead="Each one holds only its link's hash: nothing here can show a link again. Revoke one that went astray.">
					{invitations.length === 0 ? (
						<TypographyMuted>None open. Invite someone to add one.</TypographyMuted>
					) : (
						<Table aria-label="Open invitations">
							<TableHeader>
								<TableRow>
									<TableHead>For</TableHead>
									<TableHead>Access</TableHead>
									<TableHead>Expires</TableHead>
									<TableHead><span class="sr-only">Actions</span></TableHead>
								</TableRow>
							</TableHeader>
							<TableBody>
								{invitations.map(pending => (
									<TableRow key={pending.id}>
										<TableCell class="font-medium">{pending.name || 'Unnamed'}</TableCell>
										<TableCell>{access(pending.role, pending.team, teams)}</TableCell>
										<TableCell class="font-mono">{minute(pending.expiry)}</TableCell>
										<TableCell class="text-end">
											<Button type="button" size="sm" variant="danger-ghost" disabled={revoke.loading}
												aria-label={`Revoke the invitation for ${pending.name || 'an unnamed person'}`}
												set:onclick={() => void revoke.invoke({ id: pending.id })}>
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

				<Section title="Teams" lead="A team holds Apps. Its developers work on exactly those Apps, production, staging and previews alike, and see nothing else. Removing an App from a team stops their new deploys of it, not what already runs.">
					<form set:onsubmit={gather} class="flex flex-wrap items-end gap-3">
						<div class="w-64 max-w-full">
							<Field name="team-name">
								<FieldLabel>New team</FieldLabel>
								<Input name="team-name" required maxlength={64} placeholder="platform" autocomplete="off" disabled={found.loading} />
							</Field>
						</div>
						<Button type="submit" variant="secondary" loading={found.loading}>Create</Button>
					</form>
					{found.error && <p class="text-sm text-danger" role="alert">{found.error.message}</p>}

					{teams.length === 0 ? (
						<TypographyMuted>No teams yet. The owner needs none; a developer joins one.</TypographyMuted>
					) : (
						<Table aria-label="Teams">
							<TableHeader>
								<TableRow>
									<TableHead>Team</TableHead>
									<TableHead>Members</TableHead>
									<TableHead>Apps</TableHead>
								</TableRow>
							</TableHeader>
							<TableBody>
								{teams.map(crew => (
									<TableRow key={`team${crew.id}`}>
										<TableCell class="align-top">
											<span class="flex flex-col">
												<span class="font-medium">{crew.name}</span>
												<span class="text-muted-foreground">Since {day(crew.created)}</span>
											</span>
										</TableCell>
										<TableCell class="align-top">
											{crew.members.length === 0
												? <span class="text-muted-foreground">Nobody yet. Invite a developer into it.</span>
												: (
													<ul class="flex flex-col">
														{crew.members.map(member => (
															<li key={`m${crew.id}-${member.user}`}>{member.name || member.email}</li>
														))}
													</ul>
												)}
										</TableCell>
										<TableCell class="align-top">
											<span class="flex flex-wrap items-center gap-2">
												{crew.claims.map(subject => {
													const app = subject.startsWith('app:') ? subject.slice(4) : subject
													return (
														<Chip key={`c${crew.id}-${subject}`} variant="secondary" class="gap-1 pe-0.5 font-mono">
															{app}
															<Button type="button" variant="ghost" size="icon-xs" class="rounded-full"
																aria-label={`Remove ${app} from ${crew.name}`} disabled={release.loading}
																set:onclick={() => void release.invoke({ team: crew.id, app })}>
																<span aria-hidden="true" class="i-lucide-x" />
															</Button>
														</Chip>
													)
												})}
												<form set:onsubmit={(event: Event) => void hold(event, crew.id)} class="flex items-center gap-2">
													<Input name="app" size="sm" required maxlength={32} placeholder="App name" autocomplete="off"
														aria-label={`Add an App to ${crew.name}`} disabled={claim.loading} class="w-32 min-w-32 font-mono" />
													<Button type="submit" size="sm" variant="outline" loading={claim.loading}>Add app</Button>
												</form>
											</span>
										</TableCell>
									</TableRow>
								))}
							</TableBody>
						</Table>
					)}
					{(claim.error ?? release.error) && <p class="text-sm text-danger" role="alert">{(claim.error ?? release.error)!.message}</p>}
				</Section>
			</Page>
		)
	}
}

export default People
