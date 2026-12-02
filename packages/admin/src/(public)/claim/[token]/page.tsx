// Claiming an invitation: a name, an email, and the registration ceremony.
// The invitation state comes from the loader: an invalid or spent token gets
// prose and a way on, not a form.

import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { Chip } from 'ajo-ui-playa/chip'
import { Field, FieldDescription, FieldGroup, FieldLabel } from 'ajo-ui-playa/field'
import { Input } from 'ajo-ui-playa/input'
import { passkey, register } from '../../../ceremony'
import { PageHeader } from '../../../header'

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

	for (const { data } of this) yield data?.invite ? (
		<>
			<PageHeader title="Claim your invitation" lead={<>
				You were invited as <Chip>{data.invite.role}</Chip>. Create your account with a passkey; there is no password.
			</>} />

			<form set:onsubmit={run} class="flex flex-col gap-6">
				<FieldGroup>
					<Field name="claim-name">
						<FieldLabel>Name</FieldLabel>
						<Input name="name" placeholder="Your name" value={data.invite.name} autocomplete="name" readOnly={ceremony.busy} />
						<FieldDescription>Optional. The admin shows it beside your email.</FieldDescription>
					</Field>
					<Field name="claim-email">
						<FieldLabel>Email</FieldLabel>
						<Input name="email" type="email" required placeholder="you@example.com" autocomplete="email" readOnly={ceremony.busy} />
						<FieldDescription>Your passkey is saved under this address.</FieldDescription>
					</Field>
				</FieldGroup>

				<div class="flex flex-col gap-4">
					<Button type="submit" class="w-full" loading={ceremony.busy}>
						<span aria-hidden="true" class="i-lucide-key-round" />
						Create account with a passkey
					</Button>

					{/* The server's words say what refused; the second line says what
					    to do, whichever refusal it was. */}
					{ceremony.message && (
						<Alert variant="danger">
							<span data-slot="alert-icon" aria-hidden="true" class="i-lucide-triangle-alert" />
							<AlertTitle>Passkey not registered</AlertTitle>
							<AlertDescription>
								<p>{ceremony.message}</p>
								<p>If it keeps failing, the invitation may have expired or been used: ask the person who invited you for a new link.</p>
							</AlertDescription>
						</Alert>
					)}
				</div>
			</form>
		</>
	) : data ? (
		<>
			<PageHeader title="Invitation not available" lead="This link is unknown, has expired, was revoked, or already created an account." />
			<p class="text-sm">Ask the person who invited you for a new link. If you already created your account with this one, sign in instead.</p>
			<Button as="a" href="/login" variant="outline" class="self-start">
				<span aria-hidden="true" class="i-lucide-log-in rtl:-scale-x-100" />
				Go to sign in
			</Button>
		</>
	) : null
}

Claim.attrs = { class: 'flex flex-col gap-6' }

export default Claim
