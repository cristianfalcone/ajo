import { describe, expect, it } from 'vitest'
import {
	decodeFileName,
	ENGINE_DIRECTORY_ENTRY_LIMIT,
	encodeFileName,
	GENERATION_ENTRY_RESERVE,
	GENERATION_WORKING_ENTRIES,
	glanceChanged,
	isAgeRecipient,
	isAppName,
	isSqliteFile,
	MAXIMUM_UNITS,
	planGeneration,
	planSource,
	planUnit,
	projectionReason,
	sampleClock,
	sequenceName,
	shouldCapture,
	shouldRotate,
	takeRecoveryBreak,
} from '../runtime/logic.js'

describe('App and source discovery grammar', () => {
	it.each([
		'demo',
		'staging.demo',
		'a',
		'a'.repeat(32),
	])('accepts %s', name => expect(isAppName(name)).toBe(true))

	it.each([
		'',
		'.demo',
		'demo.',
		'demo..other',
		'Demo',
		'demo/other',
		'a'.repeat(33),
		'preview.staging.demo',
	])('rejects %s', name => expect(isAppName(name)).toBe(false))

	it('recognizes every direct sqlite suffix and roundtrips unusual filenames safely', () => {
		expect(isSqliteFile('main.sqlite')).toBe(true)
		expect(isSqliteFile('.private.sqlite')).toBe(true)
		expect(isSqliteFile('main.sqlite-wal')).toBe(false)
		const name = 'customer data-ñ.sqlite'
		const encoded = encodeFileName(name)
		expect(encoded).toBe('customer%20data-%C3%B1.sqlite')
		expect(decodeFileName(encoded)).toBe(name)
	})
})

describe('age recipient grammar', () => {
	it('accepts a canonical X25519 recipient', () => {
		expect(isAgeRecipient('age1qs86mc3jzllm2qyxxcrfgzwnzljezxmdfdpqrqkrtq4ej6k8sdvqcxn0l4')).toBe(true)
	})

	it.each([
		'age1qs86mc3jzllm2qyxxcrfgzwnzljezxmdfdpqrqkrtq4ej6k8sdvqcxn0l5',
		'AGE1QD9LNDJ5Z6G2AQ82X2H3T0WEEXKQ4WW6F40YCYHX76JQF9R2L9CQ5PYU6Q',
		'age1short',
	])('rejects invalid recipient %s', recipient => {
		expect(isAgeRecipient(recipient)).toBe(false)
	})
})

describe('glance signatures', () => {
	const first = {
		database: { size: 8192, mtime: 100.25 },
		wal: { size: 4152, mtime: 101.5 },
	}

	it('captures an unseen or changed source', () => {
		expect(glanceChanged(undefined, first)).toBe(true)
		expect(glanceChanged(first, { ...first, wal: { ...first.wal!, size: 8272 } })).toBe(true)
		expect(glanceChanged(first, { ...first, wal: null })).toBe(true)
	})

	it('does no capture work for an identical database and WAL signature', () => {
		expect(glanceChanged(first, {
			database: { ...first.database },
			wal: { ...first.wal! },
		})).toBe(false)
	})

	it('uses data_version as truth and stat only when data_version is unavailable', () => {
		const common = {
			generationDue: false,
			previousDataVersion: 7,
			currentDataVersion: 7,
			statChanged: false,
		}

		expect(shouldCapture(common)).toBe(false)
		expect(shouldCapture({ ...common, currentDataVersion: 8 })).toBe(true)
		expect(shouldCapture({ ...common, statChanged: true })).toBe(false)
		expect(shouldCapture({ ...common, currentDataVersion: undefined, statChanged: true })).toBe(true)
		expect(shouldCapture({ ...common, currentDataVersion: undefined, statChanged: false })).toBe(false)
		expect(shouldCapture({ ...common, generationDue: true })).toBe(true)
		expect(shouldCapture({ ...common, previousDataVersion: undefined })).toBe(true)
	})
})

describe('generation and clock decisions', () => {
	it('keeps every generation listable beneath the engine directory cap', () => {
		const completedEntries = MAXIMUM_UNITS * 2 + 1
		expect(completedEntries + GENERATION_WORKING_ENTRIES + GENERATION_ENTRY_RESERVE)
			.toBeLessThanOrEqual(ENGINE_DIRECTORY_ENTRY_LIMIT)
		expect(MAXIMUM_UNITS).toBe(1800)
	})

	it('rotates on age, object cap, or a backwards wall clock', () => {
		const common = { startedMs: 1000, generationSeconds: 60, maximumUnits: 4096 }
		expect(shouldRotate({ ...common, nowMs: 60_999, units: 8 })).toBe(false)
		expect(shouldRotate({ ...common, nowMs: 61_000, units: 8 })).toBe(true)
		expect(shouldRotate({ ...common, nowMs: 2000, units: 4096 })).toBe(true)
		expect(shouldRotate({ ...common, nowMs: 999, units: 8 })).toBe(true)
	})

	it('consumes a recovered break after requesting one fresh generation', () => {
		const source = 'a'.repeat(64)
		const broken = new Set([source])

		expect(takeRecoveryBreak(broken, source)).toBe(true)
		expect(takeRecoveryBreak(broken, source)).toBe(false)
	})

	it('freezes the lower bound for one discontinuous sample and then recovers', () => {
		const initial = sampleClock(undefined, 10_000, 100)
		const stepped = sampleClock(initial.sample, 30_000, 200)
		const stable = sampleClock(stepped.sample, 30_100, 300)

		expect(initial).toMatchObject({ healthy: true, sample: { lowerBoundMs: 10_000 } })
		expect(stepped).toMatchObject({ healthy: false, sample: { lowerBoundMs: 10_000 } })
		expect(stable).toMatchObject({ healthy: true, sample: { lowerBoundMs: 30_100 } })
	})
})

describe('projection health', () => {
	it('publishes recipient_changed ahead of general source failures', () => {
		expect(projectionReason({
			recoveryDegraded: false,
			recoveryFailed: false,
			sourceFailed: false,
			watcherFailure: false,
			states: [{ recoveryReason: 'recipient_changed' }],
		})).toBe('recipient_changed')
	})
})

describe('spool planning', () => {
	it('builds fixed-width create-only unit names beneath opaque source and generation IDs', () => {
		const source = planSource('/ajo/bkp/spool', 'a'.repeat(64))
		const generation = planGeneration(source, 'b'.repeat(32))

		expect(sequenceName(42)).toBe('00000000000000000042')
		expect(planUnit(generation, 42, 'delta')).toEqual({
			candidate: `${generation}/head-00000000000000000042.sqlite`,
			delta: `${generation}/00000000000000000042.delta.tmp`,
			proof: `${generation}/00000000000000000042.proof.tmp`,
			payload: `${generation}/00000000000000000042.delta.age`,
			descriptor: `${generation}/00000000000000000042.unit.tsv`,
		})
	})
})
