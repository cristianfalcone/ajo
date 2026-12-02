// Run WebAuthn ceremonies in the browser against the server's wire format.

import type { Host } from 'ajo'
import { action } from 'ajo-kit/client'
import { base64UrlDecode as decode, base64UrlEncode } from 'ajo-kit/platform'

const encode = (value: ArrayBuffer) => base64UrlEncode(new Uint8Array(value))

type Registration = {
	challenge: string
	user: { id: string; name: string; displayName: string }
	excludeCredentials?: { type: 'public-key'; id: string; transports?: string[] }[]
} & Record<string, unknown>

type Authentication = {
	challenge: string
	allowCredentials?: { type: 'public-key'; id: string; transports?: string[] }[]
} & Record<string, unknown>

/** Runs navigator.credentials.create() and returns the wire-format attestation. */
export async function register(options: Registration) {
	const credential = await navigator.credentials.create({
		publicKey: {
			...options,
			challenge: decode(options.challenge),
			user: { ...options.user, id: decode(options.user.id) },
			excludeCredentials: options.excludeCredentials?.map(entry => ({ ...entry, id: decode(entry.id) })),
		} as unknown as PublicKeyCredentialCreationOptions,
	}) as PublicKeyCredential | null

	if (!credential) throw new Error('The ceremony produced no credential')

	const response = credential.response as AuthenticatorAttestationResponse

	return {
		id: credential.id,
		clientDataJSON: encode(response.clientDataJSON),
		attestationObject: encode(response.attestationObject),
		transports: response.getTransports?.(),
	}
}

/** Runs navigator.credentials.get() and returns the wire-format assertion. */
export async function assert(options: Authentication) {
	const credential = await navigator.credentials.get({
		publicKey: {
			...options,
			challenge: decode(options.challenge),
			allowCredentials: options.allowCredentials?.map(entry => ({ ...entry, id: decode(entry.id) })),
		} as unknown as PublicKeyCredentialRequestOptions,
	}) as PublicKeyCredential | null

	if (!credential) throw new Error('The ceremony produced no assertion')

	const response = credential.response as AuthenticatorAssertionResponse

	return {
		id: credential.id,
		clientDataJSON: encode(response.clientDataJSON),
		authenticatorData: encode(response.authenticatorData),
		signature: encode(response.signature),
		userHandle: response.userHandle ? encode(response.userHandle) : undefined,
	}
}

/** True when the person closed or timed out the browser prompt — not an error worth alarming over. */
const dismissed = (error: unknown) =>
	error instanceof DOMException && (error.name === 'NotAllowedError' || error.name === 'AbortError')

/**
 * The page side of a passkey ceremony: the `challenge` action, the browser
 * prompt, then the `verify` action. The server mints the challenge and judges
 * the answer; `busy` also covers the prompt, which has no loading flag of its
 * own, and `message` is the one error to show.
 */
export const passkey = <T>(host: Host<object, unknown>, prompt: (options: T) => Promise<unknown>) => {
	const challenge = action<T>('challenge')
	const verify = action<{ redirect?: string }>('verify')
	let prompting = false
	let failed = ''

	return {
		async run(body?: unknown) {
			failed = ''
			const options = await challenge.invoke(body)
			if (!options) return
			host.next(() => { prompting = true })
			let credential: unknown
			try {
				credential = await prompt(options)
			} catch (error) {
				if (!dismissed(error)) failed = 'The passkey ceremony did not complete. Try again.'
				return
			} finally {
				host.next(() => { prompting = false })
			}
			await verify.invoke(credential)
		},
		get busy() { return challenge.loading || verify.loading || prompting },
		get message() { return failed || (challenge.error ?? verify.error)?.message },
	}
}
