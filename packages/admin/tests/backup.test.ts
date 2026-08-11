// The App-data backup projection parser: the sweep publishes after every
// run, and the one thing the parser must never do is turn a broken or
// foreign file into "covered data" — an invalid record is a visible
// incident, never a pass.

import { describe, expect, test } from 'vitest'
import { parseBackupState } from '../src/backup'

const SHA = 'a'.repeat(64)

const record = (rows: string[], over: Partial<Record<string, string>> = {}) => [
	`schema\t${over.schema ?? 'ajo.backup.state/v1'}`,
	`generated\t${over.generated ?? '1786200000'}`,
	`result\t${over.result ?? 'ok'}`,
	`reason\t${over.reason ?? ''}`,
	...rows,
	'',
].join('\n')

describe('the backup projection', () => {
	test('a clean sweep parses whole, rows and all', () => {
		const parsed = parseBackupState(record([
			`backup\tdemo\t1786199000\t20480\t${SHA}\tok`,
			`backup\tstaging.demo\t1786199010\t4096\t${SHA}\tok`,
		]))
		expect(parsed).toEqual({
			kind: 'ok',
			record: {
				generated: 1786200000,
				result: 'ok',
				reason: '',
				backups: [
					{ app: 'demo', taken: 1786199000, bytes: 20480, sha256: SHA, status: 'ok' },
					{ app: 'staging.demo', taken: 1786199010, bytes: 4096, sha256: SHA, status: 'ok' },
				],
			},
		})
	})

	test('an idle host with no leaves is a legal empty report', () => {
		expect(parseBackupState(record([])).kind).toBe('ok')
	})

	test('a failed leaf carries the attempt epoch, no size, no checksum', () => {
		const parsed = parseBackupState(record([
			'backup\tdemo\t1786199000\t0\t-\tfailed',
		]))
		expect(parsed.kind).toBe('ok')
		if (parsed.kind === 'ok') {
			expect(parsed.record.backups[0]).toEqual({ app: 'demo', taken: 1786199000, bytes: 0, sha256: '-', status: 'failed' })
		}
	})

	test('a failed sweep carries its reason', () => {
		const parsed = parseBackupState(record([], { result: 'failed', reason: 'container_listing_failed' }))
		expect(parsed.kind).toBe('ok')
		if (parsed.kind === 'ok') expect(parsed.record.reason).toBe('container_listing_failed')
	})

	test('a foreign schema is invalid, named', () => {
		expect(parseBackupState(record([], { schema: 'ajo.backup.state/v9' })))
			.toEqual({ kind: 'invalid', schema: 'ajo.backup.state/v9' })
	})

	test('ok with a reason is a contradiction, not a report', () => {
		expect(parseBackupState(record([], { reason: 'leftover' })).kind).toBe('invalid')
	})

	test('failed without a reason is refusal, not tolerance', () => {
		expect(parseBackupState(record([], { result: 'failed', reason: '' })).kind).toBe('invalid')
	})

	test('an ok row cannot be empty or unhashed — that would be a backup that never happened', () => {
		expect(parseBackupState(record([`backup\tdemo\t1786199000\t0\t${SHA}\tok`])).kind).toBe('invalid')
		expect(parseBackupState(record(['backup\tdemo\t1786199000\t20480\t-\tok'])).kind).toBe('invalid')
		expect(parseBackupState(record(['backup\tdemo\t1786199000\t20480\tnot-a-hash\tok'])).kind).toBe('invalid')
	})

	test('a failed row cannot smuggle a checksum', () => {
		expect(parseBackupState(record([`backup\tdemo\t1786199000\t0\t${SHA}\tfailed`])).kind).toBe('invalid')
	})

	test('two rows for one leaf is a contradiction', () => {
		expect(parseBackupState(record([
			`backup\tdemo\t1786199000\t20480\t${SHA}\tok`,
			`backup\tdemo\t1786199111\t4096\t${SHA}\tok`,
		])).kind).toBe('invalid')
	})

	test('a name outside the leaf grammar never becomes a row', () => {
		expect(parseBackupState(record([`backup\t../demo\t1786199000\t20480\t${SHA}\tok`])).kind).toBe('invalid')
		expect(parseBackupState(record([`backup\ta.b.c\t1786199000\t20480\t${SHA}\tok`])).kind).toBe('invalid')
	})
})
