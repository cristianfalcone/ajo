// The sign-in screen: one button, because the whole credential lives in the
// authenticator. The ceremony is client glue by necessity — the browser prompt
// only opens from a user gesture — but every decision stays on the server: the
// challenge is minted there and the assertion is judged there.

import type { Stateful } from 'ajo'
import { action } from 'ajo-kit/client'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import Button from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { assert, dismissed } from '../../ceremony'

type Result = { redirect?: string }

const Login: Stateful = function* () {

	const challenge = action<Record<string, unknown>>('challenge')
	const verify = action<Result>('verify')

	// The browser prompt has no loading flag of its own: between the challenge
	// landing and the person answering the authenticator, this is what keeps
	// the button honest.
	let prompting = false
	let failed = ''

	const run = async () => {
		failed = ''
		const options = await challenge.invoke()

		if (!options) return

		prompting = true
		this.next()

		let assertion: Awaited<ReturnType<typeof assert>>
		try {
			assertion = await assert(options as Parameters<typeof assert>[0])
		} catch (error) {
			if (!dismissed(error)) failed = 'The passkey ceremony did not complete. Try again.'
			return
		} finally {
			prompting = false
			this.next()
		}

		await verify.invoke(assertion)
	}

	const busy = () => challenge.loading || verify.loading || prompting

	while (true) yield (
		<main class="grid min-h-dvh place-items-center p-6">
			<Card class="w-full max-w-sm">
				<CardHeader class="text-center">
					<CardTitle>Sign in</CardTitle>
					<CardDescription>
						This panel signs in with a passkey. Your browser will ask for it.
					</CardDescription>
				</CardHeader>
				<CardContent class="grid gap-4">

					{failed && (
						<Alert variant="danger">
							<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
							<AlertTitle>Not signed in</AlertTitle>
							<AlertDescription>{failed}</AlertDescription>
						</Alert>
					)}

					{(challenge.error || verify.error) && (
						<Alert variant="danger">
							<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
							<AlertTitle>Not signed in</AlertTitle>
							<AlertDescription>{(challenge.error ?? verify.error)?.message}</AlertDescription>
						</Alert>
					)}

					<Button type="button" class="w-full" disabled={busy()} set:onclick={run}>
						{busy() ? 'Waiting for your passkey…' : 'Sign in with a passkey'}
					</Button>

				</CardContent>
			</Card>
		</main>
	)
}

export default Login
