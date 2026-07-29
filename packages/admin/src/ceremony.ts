// Browser-side WebAuthn glue: the server speaks base64url strings, the
// credentials API speaks ArrayBuffers. Pure conversion in both directions —
// every decision about what is acceptable stays on the server, which validates
// its own ceremony. Imported only by client components; nothing here may touch
// a server module.

const decode = (value: string): Uint8Array =>
	Uint8Array.from(atob(value.replace(/-/g, '+').replace(/_/g, '/')), character => character.charCodeAt(0))

const encode = (value: ArrayBuffer): string =>
	btoa(String.fromCharCode(...new Uint8Array(value)))
		.replace(/\+/g, '-')
		.replace(/\//g, '_')
		.replace(/=+$/, '')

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
export const dismissed = (error: unknown) =>
	error instanceof DOMException && (error.name === 'NotAllowedError' || error.name === 'AbortError')
