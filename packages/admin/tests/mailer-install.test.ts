// The channel's write path, exercised against a real file. This suite sets
// its own AJO_MAIL_FILE BEFORE importing the module (the path is captured at
// import), so it must stay isolated from mailer.test.ts — vitest gives each
// file its own module graph, which is exactly what this depends on.

import { mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, describe, expect, test } from 'vitest'

const dir = mkdtempSync(join(tmpdir(), 'admin-mailer-'))
process.env.AJO_MAIL_FILE = join(dir, 'mail.json')

const { install, view } = await import('../src/mailer')

afterAll(() => {
	rmSync(dir, { recursive: true, force: true })
})

describe('install', () => {
	test('the first install requires a key: there is nothing to keep yet', () => {
		expect(install({ from: 'alerts@mail.ajo.dev', to: 'owner@example.com' }))
			.toEqual({ ok: false, reason: 'a key is required the first time' })
	})

	test('a valid install lands 0600 and the view shows addresses, never the key', () => {
		const outcome = install({ key: 're_secret_123', from: 'alerts@mail.ajo.dev', to: 'owner@example.com' })
		expect(outcome).toEqual({ ok: true })

		// POSIX modes mean nothing on a Windows dev box; the 0600 is asserted
		// where it is real, which includes CI and the host itself.
		if (process.platform !== 'win32') {
			expect(statSync(join(dir, 'mail.json')).mode & 0o777).toBe(0o600)
		}

		const shown = view()
		expect(shown).toEqual({ label: 'resend', from: 'alerts@mail.ajo.dev', to: 'owner@example.com' })
		expect(JSON.stringify(shown)).not.toContain('re_secret_123')
	})

	test('a blank key keeps the configured one: rotation never retypes the secret', () => {
		expect(install({ from: 'alerts@mail.ajo.dev', to: 'other@example.com' })).toEqual({ ok: true })

		const written = readFileSync(join(dir, 'mail.json'), 'utf8')
		expect(written).toContain('re_secret_123')
		expect(written).toContain('other@example.com')
		expect(view().to).toBe('other@example.com')
	})

	test('a display name or a garbage address is refused before anything lands', () => {
		const before = readFileSync(join(dir, 'mail.json'), 'utf8')

		expect(install({ from: 'Ajo <alerts@mail.ajo.dev>', to: 'owner@example.com' }).ok).toBe(false)
		expect(install({ from: 'alerts@mail.ajo.dev', to: 'not-an-address' }).ok).toBe(false)
		expect(readFileSync(join(dir, 'mail.json'), 'utf8')).toBe(before)
	})

	// NODE_ENV is test here, but a CONFIGURED file must win over the dev
	// capture — the view saying `resend` is the choice made visible. (No
	// send is attempted: a test that reaches the real provider is not a
	// unit test, it is an outage waiting for CI.)
	test('a configured channel is chosen over the dev capture', () => {
		expect(view().label).toBe('resend')
	})
})
