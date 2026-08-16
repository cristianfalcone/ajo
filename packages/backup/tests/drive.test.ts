import { describe, expect, it } from 'vitest'
import {
	accountOrigin,
	advanceRemoteState,
	CHUNK_BYTES,
	checkReadResponse,
	classifyChunk,
	classifyDevicePoll,
	classifyDeviceStart,
	classifyInitiate,
	classifyProbe,
	classifyRefresh,
	committedOffset,
	DRIVE_SCOPE,
	driveOrigin,
	finishVerify,
	isFileId,
	isSessionUri,
	MAXIMUM_OBJECT_BYTES,
	planChunk,
	protectedThrough,
	REMOTE_STATES,
	retryable,
	retryDelay,
	verifyMetadata,
} from '../runtime/drive.js'

const started = {
	device_code: 'device-code-test-only',
	user_code: 'ABCD-EFGH',
	verification_url: 'https://www.google.com/device',
	expires_in: 1800,
	interval: 5,
}

const granted = {
	access_token: 'access-test-only',
	refresh_token: 'refresh-test-only',
	token_type: 'Bearer',
	scope: DRIVE_SCOPE,
	expires_in: 3599,
}

describe('origins', () => {
	it('defaults to Google and accepts only the two harness addresses', () => {
		expect(driveOrigin(undefined)).toBe('https://www.googleapis.com')
		expect(accountOrigin(undefined)).toBe('https://oauth2.googleapis.com')
		expect(driveOrigin('http://127.0.0.1:8931')).toBe('http://127.0.0.1:8931')
		expect(driveOrigin('http://192.0.3.1:8931')).toBe('http://192.0.3.1:8931')
	})

	it.each([
		'https://127.0.0.1:8931',
		'http://localhost:8931',
		'http://127.0.0.1:8931/path',
		'http://192.0.3.2:8931',
		'http://evil.example',
		'',
	])('rejects override %s', override => {
		expect(() => driveOrigin(override)).toThrow('a Drive origin override must be')
	})
})

describe('identifiers and session URIs', () => {
	it('accepts a plausible Drive file ID and rejects everything else', () => {
		expect(isFileId('1a2B3c4D5e6F7g8H9i0J-_x')).toBe(true)
		expect(isFileId('short')).toBe(false)
		expect(isFileId('has/slash-and-length')).toBe(false)
		expect(isFileId('a'.repeat(129))).toBe(false)
		expect(isFileId(42)).toBe(false)
	})

	it('binds session URIs to the issuing origin', () => {
		const origin = 'https://www.googleapis.com'
		expect(isSessionUri(`${origin}/upload/drive/v3/files?upload_id=abc`, origin)).toBe(true)
		expect(isSessionUri('https://evil.example/upload', origin)).toBe(false)
		expect(isSessionUri(`${origin}/upload#frag`, origin)).toBe(false)
		expect(isSessionUri(`https://user@www.googleapis.com/upload`, origin)).toBe(false)
		expect(isSessionUri(`${origin}/u p`, origin)).toBe(false)
		expect(isSessionUri(`${origin}/upload`.padEnd(2049, 'a'), origin)).toBe(false)
		expect(isSessionUri(undefined, origin)).toBe(false)
	})
})

describe('retry classification and backoff', () => {
	it('marks only transport statuses retryable', () => {
		expect(retryable(408)).toBe(true)
		expect(retryable(429)).toBe(true)
		expect(retryable(500)).toBe(true)
		expect(retryable(599)).toBe(true)
		expect(retryable(200)).toBe(false)
		expect(retryable(403)).toBe(false)
		expect(retryable(404)).toBe(false)
	})

	it('honors a bounded Retry-After and ignores a hostile one', () => {
		expect(retryDelay({ attempt: 0, retryAfterSeconds: 3, random: 0.5 })).toBe(3000)
		const hostile = retryDelay({ attempt: 0, retryAfterSeconds: 86400, random: 0.5 })
		expect(hostile).toBeLessThanOrEqual(64000)
	})

	it('applies full jitter under a truncated exponential ceiling', () => {
		expect(retryDelay({ attempt: 3, random: 0 })).toBe(0)
		expect(retryDelay({ attempt: 3, random: 0.999 })).toBeLessThanOrEqual(8000)
		expect(retryDelay({ attempt: 50, random: 0.999 })).toBeLessThanOrEqual(64000)
		expect(() => retryDelay({ attempt: 0, random: 1 })).toThrow('random')
	})
})

describe('protocol A: device start', () => {
	it('starts from an exact well-formed response', () => {
		const result = classifyDeviceStart({ status: 200, body: JSON.stringify(started) })
		expect(result).toEqual({
			action: 'started',
			deviceCode: started.device_code,
			userCode: started.user_code,
			verificationUrl: started.verification_url,
			expiresInSeconds: started.expires_in,
			intervalSeconds: started.interval,
		})
	})

	it.each([
		[{ ...started, verification_url: 'http://www.google.com/device' }, 'not HTTPS'],
		[{ ...started, device_code: '' }, 'codes are invalid'],
		[{ ...started, user_code: 'x'.repeat(65) }, 'codes are invalid'],
		[{ ...started, expires_in: 0 }, 'timing is invalid'],
		[{ ...started, interval: -1 }, 'timing is invalid'],
		[{ ...started, expires_in: 1.5 }, 'timing is invalid'],
	])('fails closed on deviation %#', (body, reason) => {
		const result = classifyDeviceStart({ status: 200, body: JSON.stringify(body) })
		expect(result.action).toBe('terminal')
		expect(result.reason).toContain(reason)
	})

	it('retries transport failures and terminates the rest', () => {
		expect(classifyDeviceStart({ status: 503, body: '' })).toEqual({ action: 'retry' })
		expect(classifyDeviceStart({ status: 400, body: '' }).action).toBe('terminal')
		expect(classifyDeviceStart({ status: 200, body: '[1]' }).action).toBe('terminal')
		expect(classifyDeviceStart({ status: 200, body: 'x'.repeat(65537) }).action).toBe('terminal')
	})
})

describe('protocol A: device poll', () => {
	it('maps the documented poll statuses', () => {
		expect(classifyDevicePoll({ status: 428, body: '' })).toEqual({ action: 'wait' })
		expect(classifyDevicePoll({ status: 400, body: '{"error":"authorization_pending"}' })).toEqual({ action: 'wait' })
		expect(classifyDevicePoll({ status: 403, body: '{"error":"slow_down"}' })).toEqual({ action: 'slow' })
		expect(classifyDevicePoll({ status: 403, body: '{"error":"access_denied"}' })).toEqual({ action: 'denied' })
		expect(classifyDevicePoll({ status: 500, body: '' })).toEqual({ action: 'retry' })
		expect(classifyDevicePoll({ status: 400, body: '{"error":"expired_token"}' }).action).toBe('terminal')
	})

	it('authorizes only an exact Bearer grant scoped to drive.file', () => {
		const result = classifyDevicePoll({ status: 200, body: JSON.stringify(granted) })
		expect(result).toEqual({
			action: 'authorized',
			accessToken: granted.access_token,
			refreshToken: granted.refresh_token,
			expiresInSeconds: granted.expires_in,
		})
	})

	it.each([
		[{ ...granted, token_type: 'bearer' }, 'not Bearer'],
		[{ ...granted, refresh_token: '' }, 'tokens are invalid'],
		[{ ...granted, scope: `${DRIVE_SCOPE} https://www.googleapis.com/auth/drive` }, 'exactly drive.file'],
		[{ ...granted, scope: 'openid' }, 'exactly drive.file'],
		[{ ...granted, expires_in: 0 }, 'lifetime is invalid'],
	])('rejects grant deviation %#', (body, reason) => {
		const result = classifyDevicePoll({ status: 200, body: JSON.stringify(body) })
		expect(result.action).toBe('terminal')
		expect(result.reason).toContain(reason)
	})
})

describe('protocol A: refresh', () => {
	it('classifies refresh outcomes', () => {
		expect(classifyRefresh({ status: 400, body: '{"error":"invalid_grant"}' })).toEqual({ action: 'reauth' })
		expect(classifyRefresh({ status: 502, body: '' })).toEqual({ action: 'retry' })
		expect(classifyRefresh({ status: 400, body: '{"error":"invalid_client"}' }).action).toBe('terminal')
		const result = classifyRefresh({
			status: 200,
			body: JSON.stringify({ access_token: 'access-test-only', token_type: 'Bearer', expires_in: 3599 }),
		})
		expect(result).toEqual({ action: 'refreshed', accessToken: 'access-test-only', expiresInSeconds: 3599 })
	})

	it('rejects a refresh without a Bearer access token', () => {
		expect(classifyRefresh({ status: 200, body: '{"token_type":"Bearer"}' }).action).toBe('terminal')
		expect(classifyRefresh({ status: 200, body: '{"access_token":"x","token_type":"MAC","expires_in":10}' }).action).toBe('terminal')
	})
})

describe('protocol B: chunk planning', () => {
	it('plans aligned fixed chunks with an exact final remainder', () => {
		expect(planChunk({ totalBytes: CHUNK_BYTES * 2 + 5, offset: 0 })).toEqual({
			offset: 0,
			length: CHUNK_BYTES,
			final: false,
			contentRange: `bytes 0-${CHUNK_BYTES - 1}/${CHUNK_BYTES * 2 + 5}`,
		})
		expect(planChunk({ totalBytes: CHUNK_BYTES * 2 + 5, offset: CHUNK_BYTES * 2 })).toEqual({
			offset: CHUNK_BYTES * 2,
			length: 5,
			final: true,
			contentRange: `bytes ${CHUNK_BYTES * 2}-${CHUNK_BYTES * 2 + 4}/${CHUNK_BYTES * 2 + 5}`,
		})
	})

	it('refuses misaligned or out-of-range offsets and empty objects', () => {
		expect(() => planChunk({ totalBytes: CHUNK_BYTES, offset: 5 })).toThrow('aligned')
		expect(() => planChunk({ totalBytes: CHUNK_BYTES, offset: CHUNK_BYTES })).toThrow('past the object end')
		expect(() => planChunk({ totalBytes: 0, offset: 0 })).toThrow('totalBytes')
		expect(() => planChunk({ totalBytes: MAXIMUM_OBJECT_BYTES + 1, offset: 0 })).toThrow('totalBytes')
	})
})

describe('protocol B: committed progress', () => {
	it('reads absent progress as zero and a prefix as its next offset', () => {
		expect(committedOffset(undefined, 1000)).toBe(0)
		expect(committedOffset('bytes=0-261143', CHUNK_BYTES * 2)).toBe(261144)
	})

	it.each([
		'bytes=5-100',
		'bytes=0-abc',
		'bytes 0-100',
		'bytes=0-100,bytes=200-300',
	])('rejects non-prefix progress %s', header => {
		expect(() => committedOffset(header, 1000)).toThrow('contiguous prefix')
	})

	it('rejects progress beyond the object', () => {
		expect(() => committedOffset('bytes=0-1000', 1000)).toThrow('out of bounds')
	})
})

describe('protocol B: initiation and chunk classification', () => {
	const origin = 'https://www.googleapis.com'

	it('creates a session only on the issuing origin', () => {
		const uri = `${origin}/upload/drive/v3/files?upload_id=abc`
		expect(classifyInitiate({ status: 200, location: uri, origin })).toEqual({ action: 'created', sessionUri: uri })
		expect(classifyInitiate({ status: 200, location: 'https://evil.example/x', origin }).action).toBe('terminal')
		expect(classifyInitiate({ status: 401, location: undefined, origin })).toEqual({ action: 'refresh' })
		expect(classifyInitiate({ status: 503, location: undefined, origin })).toEqual({ action: 'retry' })
		expect(classifyInitiate({ status: 409, location: undefined, origin })).toEqual({ action: 'reconcile' })
		expect(classifyInitiate({ status: 400, location: undefined, origin }).action).toBe('terminal')
	})

	it('advances only server-confirmed progress', () => {
		const total = CHUNK_BYTES * 2
		expect(classifyChunk({ status: 308, rangeHeader: `bytes=0-${CHUNK_BYTES - 1}`, sentEnd: CHUNK_BYTES - 1, totalBytes: total }))
			.toEqual({ action: 'advance', nextOffset: CHUNK_BYTES })
		expect(classifyChunk({ status: 200, sentEnd: total - 1, totalBytes: total })).toEqual({ action: 'complete' })
		expect(classifyChunk({ status: 201, sentEnd: total - 1, totalBytes: total })).toEqual({ action: 'complete' })
		expect(classifyChunk({ status: 401, sentEnd: 0, totalBytes: total })).toEqual({ action: 'refresh' })
		expect(classifyChunk({ status: 500, sentEnd: 0, totalBytes: total })).toEqual({ action: 'requery' })
		expect(classifyChunk({ status: 403, sentEnd: 0, totalBytes: total }).action).toBe('restart')
	})

	it('treats impossible confirmations as terminal', () => {
		const impossible = classifyChunk({
			status: 308,
			rangeHeader: `bytes=0-${CHUNK_BYTES * 2 - 1}`,
			sentEnd: CHUNK_BYTES - 1,
			totalBytes: CHUNK_BYTES * 3,
		})
		expect(impossible.action).toBe('terminal')
		expect(impossible.reason).toContain('more bytes than were sent')
		expect(classifyChunk({ status: 308, rangeHeader: 'bytes=9-5', sentEnd: 0, totalBytes: 100 }).action).toBe('terminal')
	})

	it('classifies the status probe', () => {
		expect(classifyProbe({ status: 200, totalBytes: 100 })).toEqual({ action: 'complete' })
		expect(classifyProbe({ status: 308, rangeHeader: undefined, totalBytes: 100 })).toEqual({ action: 'resume', nextOffset: 0 })
		expect(classifyProbe({ status: 308, rangeHeader: 'bytes=0-49', totalBytes: 100 })).toEqual({ action: 'resume', nextOffset: 50 })
		expect(classifyProbe({ status: 404, totalBytes: 100 })).toEqual({ action: 'expired' })
		expect(classifyProbe({ status: 401, totalBytes: 100 })).toEqual({ action: 'refresh' })
		expect(classifyProbe({ status: 429, totalBytes: 100 })).toEqual({ action: 'requery' })
		expect(classifyProbe({ status: 403, totalBytes: 100 }).action).toBe('terminal')
	})
})

describe('protocol C: metadata and readback', () => {
	const expected = {
		id: '1a2B3c4D5e6F7g8H9i0J-_x',
		parent: 'root0folder0id0test0only',
		size: 524293,
		sha256: 'a'.repeat(64),
	}
	const metadata = {
		id: expected.id,
		size: String(expected.size),
		sha256Checksum: expected.sha256,
		version: '3',
		parents: [expected.parent],
		trashed: false,
		isAppAuthorized: true,
		capabilities: { canDownload: true },
	}

	it('accepts the exact stored identity and pins the version', () => {
		expect(verifyMetadata(expected, JSON.stringify(metadata), undefined)).toEqual({ version: '3', sha256: expected.sha256 })
		expect(verifyMetadata(expected, JSON.stringify(metadata), '3')).toEqual({ version: '3', sha256: expected.sha256 })
	})

	it.each([
		[{ ...metadata, id: 'another0file0id0test0x' }, 'different object'],
		[{ ...metadata, trashed: true }, 'trashed'],
		[{ ...metadata, isAppAuthorized: false }, 'not app-authorized'],
		[{ ...metadata, size: String(expected.size + 1) }, 'size differs'],
		[{ ...metadata, size: expected.size }, 'size differs'],
		[{ ...metadata, sha256Checksum: 'b'.repeat(64) }, 'sha256Checksum differs'],
		[{ ...metadata, parents: [] }, 'not solely under the backup root'],
		[{ ...metadata, parents: [expected.parent, 'second0parent0test0only'] }, 'not solely under the backup root'],
		[{ ...metadata, capabilities: { canDownload: false } }, 'not downloadable'],
		[{ ...metadata, version: 3 }, 'version is invalid'],
	])('names deviation %#', (body, reason) => {
		expect(() => verifyMetadata(expected, JSON.stringify(body), undefined)).toThrow(reason)
	})

	it('rejects version drift after a verification', () => {
		expect(() => verifyMetadata(expected, JSON.stringify({ ...metadata, version: '4' }), '3'))
			.toThrow('drifted')
	})

	it('accepts uppercase server digests by normalizing case', () => {
		const upper = { ...metadata, sha256Checksum: expected.sha256.toUpperCase() }
		expect(verifyMetadata(expected, JSON.stringify(upper), undefined)).toEqual({ version: '3', sha256: expected.sha256 })
	})

	it('validates ranged readback exactly', () => {
		expect(checkReadResponse({ status: 206, contentRange: 'bytes 0-262143/524293', bodyLength: 262144, offset: 0, totalBytes: 524293 }))
			.toEqual({ final: false })
		expect(checkReadResponse({ status: 206, contentRange: 'bytes 524288-524292/524293', bodyLength: 5, offset: 524288, totalBytes: 524293 }))
			.toEqual({ final: true })
		expect(checkReadResponse({ status: 200, contentRange: undefined, bodyLength: 524293, offset: 0, totalBytes: 524293 }))
			.toEqual({ final: true })
	})

	it.each([
		[{ status: 200, contentRange: undefined, bodyLength: 100, offset: 262144, totalBytes: 524293 }, 'complete object'],
		[{ status: 206, contentRange: undefined, bodyLength: 100, offset: 0, totalBytes: 524293 }, 'lacks a Content-Range'],
		[{ status: 206, contentRange: 'bytes 0-99/999', bodyLength: 100, offset: 0, totalBytes: 524293 }, 'total drifted'],
		[{ status: 206, contentRange: 'bytes 100-199/524293', bodyLength: 100, offset: 0, totalBytes: 524293 }, 'does not match the request'],
		[{ status: 206, contentRange: 'bytes 0-99/524293', bodyLength: 90, offset: 0, totalBytes: 524293 }, 'body length'],
		[{ status: 302, contentRange: undefined, bodyLength: 0, offset: 0, totalBytes: 524293 }, 'status 302'],
	])('rejects readback deviation %#', (response, reason) => {
		expect(() => checkReadResponse(response)).toThrow(reason)
	})

	it('finishes only on the exact three-way identity', () => {
		const digest = 'c'.repeat(64)
		expect(finishVerify({ readBytes: 10, localSize: 10, readSha256: digest, localSha256: digest, metadataSha256: digest })).toBe(true)
		expect(() => finishVerify({ readBytes: 9, localSize: 10, readSha256: digest, localSha256: digest, metadataSha256: digest }))
			.toThrow('9 bytes for a 10-byte object')
		expect(() => finishVerify({ readBytes: 10, localSize: 10, readSha256: 'd'.repeat(64), localSha256: digest, metadataSha256: digest }))
			.toThrow('readback digest differs')
		expect(() => finishVerify({ readBytes: 10, localSize: 10, readSha256: digest, localSha256: digest, metadataSha256: 'd'.repeat(64) }))
			.toThrow('metadata digest differs')
	})
})

describe('remote unit lifecycle', () => {
	it('walks the legal path and repairs degraded with a late success', () => {
		expect(REMOTE_STATES).toEqual(['pending', 'syncing', 'verified', 'degraded', 'failed'])
		expect(advanceRemoteState('pending', 'syncing')).toBe('syncing')
		expect(advanceRemoteState('syncing', 'verified')).toBe('verified')
		expect(advanceRemoteState('syncing', 'degraded')).toBe('degraded')
		expect(advanceRemoteState('degraded', 'verified')).toBe('verified')
		expect(advanceRemoteState('syncing', 'syncing')).toBe('syncing')
	})

	it('keeps failed and verified sticky and refuses shortcuts', () => {
		expect(() => advanceRemoteState('pending', 'verified')).toThrow('cannot move')
		expect(() => advanceRemoteState('failed', 'syncing')).toThrow('cannot move')
		expect(() => advanceRemoteState('verified', 'degraded')).toThrow('cannot move')
		expect(() => advanceRemoteState('pending', 'unknown')).toThrow('unknown')
	})
})

describe('protected_through', () => {
	const unit = (capturedAtMs: number, payloadVerified: boolean, descriptorVerified: boolean) =>
		({ capturedAtMs, payloadVerified, descriptorVerified })

	it('advances through the contiguous verified prefix only', () => {
		expect(protectedThrough([unit(10, true, true), unit(20, true, true)], 0)).toBe(20)
		expect(protectedThrough([unit(10, true, true), unit(20, true, false), unit(30, true, true)], 0)).toBe(10)
		expect(protectedThrough([unit(10, false, true)], 0)).toBe(0)
		expect(protectedThrough([], 5)).toBe(5)
	})

	it('never moves backwards and requires capture order', () => {
		expect(protectedThrough([unit(10, true, true)], 50)).toBe(50)
		expect(() => protectedThrough([unit(20, true, true), unit(10, true, true)], 0)).toThrow('capture order')
	})
})
