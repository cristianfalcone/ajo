// The sign-in screen: one button, because the whole credential lives in the
// authenticator. The ceremony is client glue by necessity (the browser prompt
// only opens from a user gesture), but every decision stays on the server: the
// challenge is minted there and the assertion is judged there.

import type { Stateful } from 'ajo'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { assert, passkey } from '../../ceremony'
import { PageHeader } from '../../header'

const Login: Stateful = function* () {

	const ceremony = passkey(this, assert)

	while (true) yield (
		<>
			<PageHeader title="Sign in" lead="Use the passkey you registered on this panel. Your browser asks for it; there is no password." />

			<div class="flex flex-col gap-4">
				<Button type="button" class="w-full" loading={ceremony.busy} set:onclick={() => void ceremony.run()}>
					<span aria-hidden="true" class="i-lucide-key-round" />
					Sign in with a passkey
				</Button>

				{/* The server's words say what refused; the second line says what
				    to do, whichever refusal it was. */}
				{ceremony.message && (
					<Alert variant="danger">
						<span data-slot="alert-icon" aria-hidden="true" class="i-lucide-triangle-alert" />
						<AlertTitle>Not signed in</AlertTitle>
						<AlertDescription>
							<p>{ceremony.message}</p>
							<p>Try again with a passkey registered on this panel. If you have none, ask the person who runs this host for an invitation.</p>
						</AlertDescription>
					</Alert>
				)}
			</div>
		</>
	)
}

Login.attrs = { class: 'flex flex-col gap-6' }

export default Login
