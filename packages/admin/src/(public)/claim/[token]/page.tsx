// Claiming an invitation: a name, an email, and the registration ceremony.
// The invitation state comes from the loader — an invalid or spent token gets
// prose, not a form — and the inputs are plain elements on purpose: the input
// families carry budget this screen does not justify.

import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import Button from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import Chip from 'ajo-ui-playa/chip'
import { dismissed, register } from '../../../ceremony'

type Data = { invite: { role: string; name: string } | null }
type Result = { redirect?: string }

const input = 'h-9 w-full rounded-md border border-input bg-transparent px-3 text-sm outline-none focus-visible:ring-2'

const Claim: Stateful<PageArgs<Data>> = function* () {

	const challenge = action<Record<string, unknown>>('challenge')
	const verify = action<Result>('verify')

	let prompting = false
	let failed = ''

	const run = async (event: Event) => {
		event.preventDefault()

		const form = new FormData(event.currentTarget as HTMLFormElement)

		failed = ''
		const options = await challenge.invoke({
			name: form.get('name') ?? '',
			email: form.get('email') ?? '',
		})

		if (!options) return

		prompting = true
		this.next()

		let attestation: Awaited<ReturnType<typeof register>>
		try {
			attestation = await register(options as Parameters<typeof register>[0])
		} catch (error) {
			// The account already exists at this point; the invitation stays
			// presentable until a credential lands, so trying again is the
			// honest instruction.
			if (!dismissed(error)) failed = 'The passkey ceremony did not complete. Try again.'
			return
		} finally {
			prompting = false
			this.next()
		}

		await verify.invoke(attestation)
	}

	const busy = () => challenge.loading || verify.loading || prompting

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
									<input
										id="name"
										name="name"
										type="text"
										placeholder={data.invite.name || 'Your name'}
										value={data.invite.name}
										autocomplete="name"
										disabled={busy()}
										class={input}
									/>
								</label>

								<label class="grid gap-1.5 text-sm font-medium" for="email">
									Email
									<input
										id="email"
										name="email"
										type="email"
										required
										placeholder="you@example.com"
										autocomplete="email"
										disabled={busy()}
										class={input}
									/>
								</label>

								{failed && (
									<Alert variant="danger">
										<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
										<AlertTitle>Not registered</AlertTitle>
										<AlertDescription>{failed}</AlertDescription>
									</Alert>
								)}

								{(challenge.error || verify.error) && (
									<Alert variant="danger">
										<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
										<AlertTitle>Not registered</AlertTitle>
										<AlertDescription>{(challenge.error ?? verify.error)?.message}</AlertDescription>
									</Alert>
								)}

								<Button type="submit" class="w-full" disabled={busy()}>
									{busy() ? 'Waiting for your passkey…' : 'Create account with a passkey'}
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
