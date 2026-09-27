// Claiming an invitation: a name, an email, and the registration ceremony.
// The invitation state comes from the loader — an invalid or spent token gets
// prose, not a form.

import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { Chip } from 'ajo-ui-playa/chip'
import { Input } from 'ajo-ui-playa/input'
import { passkey, register } from '../../../ceremony'

type Data = { invite: { role: string; name: string } | null }

const Claim: Stateful<PageArgs<Data>> = function* () {

	// The account exists once the challenge lands; the invitation stays
	// presentable until a credential does, so trying again is honest.
	const ceremony = passkey(this, register)

	const run = (event: Event) => {
		event.preventDefault()
		const form = new FormData(event.currentTarget as HTMLFormElement)
		void ceremony.run({ name: form.get('name') ?? '', email: form.get('email') ?? '' })
	}

	for (const { data } of this) yield (
		<main class="grid min-h-dvh place-items-center p-6">
			<Card class="w-full max-w-sm">
				{data?.invite ? (
					<>
						<CardHeader class="text-center">
							<CardTitle>Claim your invitation</CardTitle>
							<CardDescription>
								You were invited as <Chip>{data.invite.role}</Chip>. Pick your identity and
								register a passkey — there is no password.
							</CardDescription>
						</CardHeader>
						<CardContent>
							<form set:onsubmit={run} class="grid gap-4">

								<label class="grid gap-1.5 text-sm font-medium" for="name">
									Name
									<Input
										id="name"
										name="name"
										placeholder={data.invite.name || 'Your name'}
										value={data.invite.name}
										autocomplete="name"
										disabled={ceremony.busy}
									/>
								</label>

								<label class="grid gap-1.5 text-sm font-medium" for="email">
									Email
									<Input
										id="email"
										name="email"
										type="email"
										required
										placeholder="you@example.com"
										autocomplete="email"
										disabled={ceremony.busy}
									/>
								</label>

								{ceremony.message && (
									<Alert variant="danger">
										<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
										<AlertTitle>Not registered</AlertTitle>
										<AlertDescription>{ceremony.message}</AlertDescription>
									</Alert>
								)}

								<Button type="submit" class="w-full" disabled={ceremony.busy}>
									{ceremony.busy ? 'Waiting for your passkey…' : 'Create account with a passkey'}
								</Button>

							</form>
						</CardContent>
					</>
				) : (
					<>
						<CardHeader class="text-center">
							<CardTitle>Invitation not available</CardTitle>
						</CardHeader>
						<CardContent>
							<Alert variant="warning">
								<span data-slot="alert-icon" class="i-lucide-ticket-x" />
								<AlertTitle>This link cannot be claimed</AlertTitle>
								<AlertDescription>
									The invitation is unknown, expired, revoked, or already in use by an
									account that finished registering. Ask the owner for a new one.
								</AlertDescription>
							</Alert>
						</CardContent>
					</>
				)}
			</Card>
		</main>
	)
}

export default Claim
