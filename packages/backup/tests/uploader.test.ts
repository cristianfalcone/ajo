import { describe, expect, it } from 'vitest'
import {
	CONNECTION_SCHEMA,
	encodeRemote,
	offHostState,
	parseConnection,
	parseRemote,
	REMOTE_SCHEMA,
	retire,
} from '../runtime/uploader.js'

const connection = [
	CONNECTION_SCHEMA,
	'client_id\tclient-test-only',
	'client_secret\tsecret-test-only',
	'refresh_token\trefresh-test-only',
	'permission_id\t12345',
	'root_id\troot0folder0id0test0only',
	'',
].join('\n')

describe('connection record', () => {
	it('parses the sealed ceremony record exactly', () => {
		expect(parseConnection(connection)).toEqual({
			clientId: 'client-test-only',
			clientSecret: 'secret-test-only',
			refreshToken: 'refresh-test-only',
			permissionId: '12345',
			rootId: 'root0folder0id0test0only',
		})
	})

	it.each([
		[connection.replace('root_id\troot0folder0id0test0only', 'root_id\tshort'), 'root_id'],
		[connection.replace('refresh_token\trefresh-test-only', 'refresh_token\t'), 'refresh_token'],
		[connection.replace(CONNECTION_SCHEMA, 'ajo.bkp.drive/v2'), 'schema'],
		[connection.replace('permission_id\t12345\n', ''), 'exactly 5 fields'],
		[`${connection}extra\tfield\n`, 'exactly 5 fields'],
	])('names deviation %#', (text, reason) => {
		expect(() => parseConnection(text)).toThrow(reason)
	})
})

describe('remote ledger', () => {
	const bound = {
		source: 'a'.repeat(64),
		generation: 'b'.repeat(32),
		sequence: 3,
		capturedMs: 1700000000000,
		payloadFileId: 'payload0id0test0only',
		descriptorFileId: 'descriptor0id0test0only',
		verified: false,
	}

	it('roundtrips a bound record and a verified record', () => {
		expect(parseRemote(encodeRemote(bound))).toEqual({
			...bound,
			payloadVersion: undefined,
			descriptorVersion: undefined,
		})
		const verified = { ...bound, payloadVersion: '1', descriptorVersion: '2', verified: true }
		expect(parseRemote(encodeRemote(verified))).toEqual(verified)
	})

	it('refuses a verified record without both versions', () => {
		expect(() => encodeRemote({ ...bound, verified: true })).toThrow('both object versions')
		const text = encodeRemote({ ...bound, payloadVersion: '1', descriptorVersion: '2', verified: true })
			.replace('payload_version\t1', 'payload_version\t-')
		expect(() => parseRemote(text)).toThrow('both object versions')
	})

	it('validates identity and numbering', () => {
		expect(() => encodeRemote({ ...bound, payloadFileId: 'short' })).toThrow('file IDs')
		expect(() => encodeRemote({ ...bound, sequence: -1 })).toThrow('numbering')
		const schema = encodeRemote(bound).replace(REMOTE_SCHEMA, 'ajo.bkp.remote/v9')
		expect(() => parseRemote(schema)).toThrow('schema')
	})
})

describe('retention', () => {
	const generation = (id: string, lastMs: number, complete: boolean, current = false) =>
		({ id, lastMs, complete, current })

	it('retires only generations older than the retained complete set', () => {
		const generations = [
			generation('g1', 100, true),
			generation('g2', 200, true),
			generation('g3', 300, true),
			generation('g4', 400, false, true),
		]
		expect(retire({ generations, retain: 1 })).toEqual({ remove: ['g1', 'g2'] })
		expect(retire({ generations, retain: 2 })).toEqual({ remove: ['g1'] })
		expect(retire({ generations, retain: 3 })).toEqual({ remove: [] })
	})

	it('removes nothing without a complete newer generation to cover the history', () => {
		expect(retire({
			generations: [generation('g1', 100, false), generation('g2', 200, false, true)],
			retain: 1,
		})).toEqual({ remove: [] })
	})

	it('never retires the current generation and covers stale incomplete chains', () => {
		const generations = [
			generation('broken', 50, false),
			generation('g2', 200, true),
			generation('current', 100, false, true),
		]
		expect(retire({ generations, retain: 1 })).toEqual({ remove: ['broken'] })
	})

	it('validates its inputs', () => {
		expect(() => retire({ generations: [], retain: 0 })).toThrow('1 through 365')
		expect(() => retire({
			generations: [generation('g1', 100, true), generation('g1', 200, true)],
			retain: 1,
		})).toThrow('repeats')
		expect(() => retire({
			generations: [generation('', 100, true)],
			retain: 1,
		})).toThrow('invalid')
	})
})

describe('off-host health word', () => {
	it('ranks disconnection, reauthorization, failure, degradation, readiness', () => {
		expect(offHostState({ connected: false, reauthRequired: true, anyFailed: true, anyDegraded: true })).toBe('disconnected')
		expect(offHostState({ connected: true, reauthRequired: true, anyFailed: true, anyDegraded: true })).toBe('reauth_required')
		expect(offHostState({ connected: true, reauthRequired: false, anyFailed: true, anyDegraded: true })).toBe('failed')
		expect(offHostState({ connected: true, reauthRequired: false, anyFailed: false, anyDegraded: true })).toBe('degraded')
		expect(offHostState({ connected: true, reauthRequired: false, anyFailed: false, anyDegraded: false })).toBe('ready')
	})
})
