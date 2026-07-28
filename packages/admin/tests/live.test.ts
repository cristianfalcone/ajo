// The live channel is event-driven, not polled: the handler watches the state
// directories and emits when the host publishes into them. This test does what
// the host does — an atomic rename into the watched directory — and expects
// the emit. The fallback interval and the kit's hash gate are the reliability
// layers around this; what must never regress is the event itself.

import { mkdirSync, mkdtempSync, renameSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, expect, test, vi } from 'vitest'

vi.mock('ajo-kit/server', () => ({ emit: vi.fn() }))

const root = mkdtempSync(join(tmpdir(), 'ajo-admin-live-'))
const appsDir = join(root, 'apps')
mkdirSync(appsDir)
process.env.AJO_STATE_FILE = join(root, 'host.tsv')
process.env.AJO_APPS_FILE = join(appsDir, 'apps.tsv')

const { emit } = await import('ajo-kit/server')
await import('../src/handler')

const emitted = () => (emit as unknown as ReturnType<typeof vi.fn>).mock.calls.length

describe('the live channel', () => {
	test('a publish into the apps directory becomes an emit on the host topic', async () => {
		const before = emitted()
		// Publish the way the host does: write a temporary, rename it in.
		writeFileSync(join(appsDir, '.ajo.apps.test'), 'schema\tajo.apps.state/v1\n')
		renameSync(join(appsDir, '.ajo.apps.test'), join(appsDir, 'apps.tsv'))
		await expect.poll(emitted, { timeout: 3000 }).toBeGreaterThan(before)
		expect(emit).toHaveBeenCalledWith('host')
	})

	test('a publish beside host.tsv is watched by the same channel', async () => {
		const before = emitted()
		writeFileSync(join(root, '.ajo.host.test'), 'x')
		renameSync(join(root, '.ajo.host.test'), join(root, 'host.tsv'))
		await expect.poll(emitted, { timeout: 3000 }).toBeGreaterThan(before)
	})
})
