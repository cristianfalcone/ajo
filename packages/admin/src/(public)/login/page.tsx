// The sign-in screen: one button, because the whole credential lives in the
// authenticator. The ceremony is client glue by necessity — the browser prompt
// only opens from a user gesture — but every decision stays on the server: the
// challenge is minted there and the assertion is judged there.

import type { Stateful } from 'ajo'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { assert, passkey } from '../../ceremony'
import { PageHeader } from '../../header'

const Login: Stateful = function* () {

	const ceremony = passkey(this, assert)

	while (true) yield (
		<main class="mx-auto flex min-h-dvh w-full max-w-sm flex-col justify-center gap-6 p-6">
			<PageHeader title="Sign in" lead="This panel signs in with a passkey. Your browser will ask for it." />

			{ceremony.message && (
				<Alert variant="danger">
					<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
					<AlertTitle>Not signed in</AlertTitle>
					<AlertDescription>{ceremony.message}</AlertDescription>
				</Alert>
			)}

			<Button type="button" class="w-full" disabled={ceremony.busy} set:onclick={() => void ceremony.run()}>
				{ceremony.busy ? 'Waiting for your passkey…' : 'Sign in with a passkey'}
			</Button>
		</main>
	)
}

export default Login
