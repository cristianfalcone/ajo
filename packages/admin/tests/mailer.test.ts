// The channel configuration fails closed to "unconfigured": a file that does
// not parse must read as "no mail leaves this host" on the panel, never as a
// refusal thrown at the first incident. The full validation boundary is
// ajo-kit-mail's seal(); parseMailConfig only refuses shapes that could
// never configure.

import { describe, expect, test } from 'vitest'
import { parseMailConfig, post } from '../src/mailer'

const golden = {
	provider: 'resend',
	key: 're_123_abcdef',
	from: 'alerts@ajo.dev',
	to: 'owner@example.com',
}

describe('parseMailConfig', () => {
	test('the golden file parses whole', () => {
		expect(parseMailConfig(JSON.stringify(golden))).toEqual(golden)
	})

	test('an unknown provider is unconfigured, not a guess', () => {
		expect(parseMailConfig(JSON.stringify({ ...golden, provider: 'sendgrid' }))).toBeUndefined()
	})

	test('a missing or empty field is unconfigured', () => {
		expect(parseMailConfig(JSON.stringify({ ...golden, key: '' }))).toBeUndefined()
		const { to, ...rest } = golden
		void to
		expect(parseMailConfig(JSON.stringify(rest))).toBeUndefined()
	})

	// seal() treats a string sender as a bare address, so a display name in
	// the file would fail every send — refuse it at parse, where the panel
	// can say "unconfigured" instead of failing the first incident.
	test('addresses are bare: a display name is refused at parse', () => {
		expect(parseMailConfig(JSON.stringify({ ...golden, from: 'Ajo <alerts@ajo.dev>' }))).toBeUndefined()
		expect(parseMailConfig(JSON.stringify({ ...golden, to: 'not-an-address' }))).toBeUndefined()
	})

	test('non-JSON and non-object shapes are unconfigured', () => {
		expect(parseMailConfig('not json')).toBeUndefined()
		expect(parseMailConfig('"a string"')).toBeUndefined()
		expect(parseMailConfig('null')).toBeUndefined()
	})

	test('a header-injection key never parses', () => {
		expect(parseMailConfig(JSON.stringify({ ...golden, key: 're_123\r\nX-Evil: 1' }))).toBeUndefined()
	})
})

describe('the development channel', () => {
	// No config file in this environment, NODE_ENV is not production: the
	// capture transport stands in, so the whole machinery runs end to end.
	test('post() delivers through capture when nothing is configured', async () => {
		const outcome = await post('[ajo] test: something broke', 'The body.')
		expect(outcome).toEqual({ ok: true })
	})
})
