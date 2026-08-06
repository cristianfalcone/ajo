// The relying party's default travels the one road every other use of the
// name travels: the host projection. These hold the derivation pure —
// wares.ts computes `party` once at import, so the branches are proven here.

import { expect, test } from 'vitest'
import { appUrlOf, partyOf } from '../src/wares'

const state = (hostname: string) => [
	'schema\tajo.hostimage.state/v1',
	'result\tready',
	'host_key_type\tssh-ed25519',
	'host_key_fingerprint\tSHA256:abc',
	'dmi_vendor\tDigitalOcean',
	`hostname\t${hostname}`,
	'authorized_key_count\t1',
	'growth_occurred\tno',
	'filesystem_size_bytes\t10736349184',
	'reason\t',
	'',
].join('\n')

test('a projected public name becomes the relying party, served over https', () => {
	expect(partyOf(state('canary.ajo.dev'), {})).toEqual({
		rpId: 'canary.ajo.dev',
		origins: ['https://canary.ajo.dev'],
	})
})

test('a dotless hostname stays on the tunnel: the browser would refuse it anyway', () => {
	expect(partyOf(state('ajo-server'), {})).toEqual({
		rpId: 'localhost',
		origins: ['http://localhost:8080'],
	})
})

test('no projection, an unreadable one, or a foreign schema all fall back', () => {
	for (const text of [undefined, '', 'schema\tsomething/else\n']) {
		expect(partyOf(text, {}), String(text)).toEqual({
			rpId: 'localhost',
			origins: ['http://localhost:8080'],
		})
	}
})

test('env overrides the projection in both fields, deliberately', () => {
	expect(partyOf(state('canary.ajo.dev'), { rpId: 'drill.example', origins: 'https://drill.example,http://localhost:8080' })).toEqual({
		rpId: 'drill.example',
		origins: ['https://drill.example', 'http://localhost:8080'],
	})
})

// The kit's origin(req) wants APP_URL in production; the projection supplies
// it through the same derivation, and the tunnel's localhost never does —
// the kit already trusts local hosts without it.
test('a real party yields its https APP_URL, localhost yields none', () => {
	expect(appUrlOf({ rpId: 'canary.ajo.dev' })).toBe('https://canary.ajo.dev')
	expect(appUrlOf({ rpId: 'localhost' })).toBeUndefined()
})

test('a hostname that is not a clean dns name never becomes an rpId', () => {
	for (const bad of ['evil..name', '-x.ajo.dev', 'x.ajo.dev-', 'a b.ajo.dev', 'UPPER.ajo.dev']) {
		expect(partyOf(state(bad), {}).rpId, bad).toBe('localhost')
	}
})
