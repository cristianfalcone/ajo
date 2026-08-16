const FILE_ID = /^[A-Za-z0-9_-]{10,128}$/
const SHA256 = /^[0-9a-f]{64}$/
const DECIMAL = /^(0|[1-9][0-9]*)$/

export const CHUNK_BYTES = 262144
export const DRIVE_SCOPE = 'https://www.googleapis.com/auth/drive.file'
export const REMOTE_STATES = ['pending', 'syncing', 'verified', 'degraded', 'failed']

/**
 * Sanity ceiling for one backup object. Transfers move in 256 KiB requests,
 * so this bounds bookkeeping arithmetic, never a request body.
 */
export const MAXIMUM_OBJECT_BYTES = 68719476736

/** @type {(reason: string) => never} */
const fail = reason => { throw new Error(reason) }

/** @param {unknown} value */
export const isFileId = value => typeof value === 'string' && FILE_ID.test(value)

/** @param {unknown} value @param {string} name @returns {number} */
const requireCount = (value, name) => {
	if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) {
		fail(`${name} must be a non-negative safe integer`)
	}
	return value
}

/** @param {unknown} value @param {string} name @returns {number} */
const requireSize = (value, name) => {
	requireCount(value, name)
	if (value === 0 || typeof value !== 'number' || value > MAXIMUM_OBJECT_BYTES) {
		fail(`${name} must be from 1 through ${MAXIMUM_OBJECT_BYTES}`)
	}
	return value
}

/**
 * A resumable session URI is a bearer capability. Only a URI on the exact
 * origin that issued it is followed: no other host, no userinfo, no
 * fragment, no downgrade.
 * @param {unknown} uri @param {string} origin
 */
export const isSessionUri = (uri, origin) => {
	if (typeof uri !== 'string' || !uri || uri.length > 2048) return false
	if (typeof origin !== 'string' || !/^https?:\/\/[^/]+$/.test(origin)) fail('session origin must be scheme://host')
	if (!uri.startsWith(`${origin}/`)) return false
	return !uri.includes('#') && !uri.includes('@') && !/\s/.test(uri)
}

/**
 * The production adapter talks only to Google. A test origin is accepted at
 * exactly two addresses: plain loopback (scripted transports), and
 * 192.0.3.1 -- the one address the harness assigns inside its private
 * network namespace, public-shaped only because the engine's egress
 * boundary refuses every reserved range. The valve still cannot aim the
 * coordinator at an arbitrary host.
 * @param {unknown} override
 */
export const driveOrigin = override => {
	if (override === undefined) return 'https://www.googleapis.com'
	if (typeof override !== 'string' ||
		!/^http:\/\/(127\.0\.0\.1|192\.0\.3\.1):[1-9][0-9]{0,4}$/.test(override)) {
		fail('a Drive origin override must be http://127.0.0.1:<port> or http://192.0.3.1:<port>')
	}
	return override
}

/** @param {unknown} override */
export const accountOrigin = override => override === undefined
	? 'https://oauth2.googleapis.com'
	: driveOrigin(override)

/**
 * Full-jitter truncated exponential backoff. A valid bounded Retry-After
 * takes precedence; anything malformed or oversized falls back to the
 * computed delay so a hostile header cannot park the uploader.
 * @param {{attempt: number, retryAfterSeconds?: unknown, baseDelayMs?: number, capMs?: number, random: number}} options
 */
export const retryDelay = ({ attempt, retryAfterSeconds, baseDelayMs = 1000, capMs = 64000, random }) => {
	requireCount(attempt, 'attempt')
	requireCount(baseDelayMs, 'baseDelayMs')
	requireCount(capMs, 'capMs')
	if (typeof random !== 'number' || !(random >= 0) || random >= 1) fail('random must be in [0, 1)')
	if (typeof retryAfterSeconds === 'number' && Number.isSafeInteger(retryAfterSeconds) &&
		retryAfterSeconds >= 0 && retryAfterSeconds * 1000 <= capMs) {
		return retryAfterSeconds * 1000
	}
	const ceiling = Math.min(capMs, baseDelayMs * 2 ** Math.min(attempt, 20))
	return Math.floor(random * (ceiling + 1))
}

/**
 * One transport-level classification shared by OAuth and Drive: which
 * responses may be retried at all. Whether a retry budget remains is the
 * caller's ledger.
 * @param {number} status
 */
export const retryable = status => {
	requireCount(status, 'status')
	return status === 408 || status === 429 || (status >= 500 && status <= 599)
}

/** @param {unknown} body */
const parsed = body => {
	if (typeof body !== 'string' || body.length > 65536) return undefined
	try {
		const value = JSON.parse(body)
		return value && typeof value === 'object' && !Array.isArray(value)
			? /** @type {Record<string, unknown>} */ (value)
			: undefined
	} catch { return undefined }
}

/** @param {Record<string, unknown> | undefined} payload */
const oauthError = payload => typeof payload?.error === 'string' ? payload.error : ''

/**
 * Protocol A step 2: classify the device-code response. Every field the
 * poll loop depends on is validated for exact type and bounds.
 * @param {{status: number, body: unknown}} response
 */
export const classifyDeviceStart = ({ status, body }) => {
	requireCount(status, 'status')
	if (status !== 200) {
		return retryable(status) ? { action: 'retry' } : { action: 'terminal', reason: `device code request failed with status ${status}` }
	}
	const payload = parsed(body)
	if (!payload) return { action: 'terminal', reason: 'device code response is not a bounded JSON object' }
	const { device_code: device, user_code: user, verification_url: url, expires_in: expires, interval } = payload
	if (typeof device !== 'string' || !device || device.length > 512 ||
		typeof user !== 'string' || !user || user.length > 64) {
		return { action: 'terminal', reason: 'device code response codes are invalid' }
	}
	if (typeof url !== 'string' || !url.startsWith('https://') || url.length > 256 || /\s/.test(url)) {
		return { action: 'terminal', reason: 'device code verification URL is not HTTPS' }
	}
	if (typeof expires !== 'number' || !Number.isSafeInteger(expires) || expires <= 0 ||
		expires > 86400 || typeof interval !== 'number' || !Number.isSafeInteger(interval) ||
		interval <= 0 || interval > 3600) {
		return { action: 'terminal', reason: 'device code response timing is invalid' }
	}
	return {
		action: 'started',
		deviceCode: device,
		userCode: user,
		verificationUrl: url,
		expiresInSeconds: expires,
		intervalSeconds: interval,
	}
}

/**
 * Protocol A step 4-5: classify one token poll. Success commits only a
 * Bearer token pair whose granted scope is exactly drive.file.
 * @param {{status: number, body: unknown}} response
 */
export const classifyDevicePoll = ({ status, body }) => {
	requireCount(status, 'status')
	const payload = parsed(body)
	const error = oauthError(payload)
	if (status === 428 || error === 'authorization_pending') return { action: 'wait' }
	if (error === 'slow_down') return { action: 'slow' }
	if (error === 'access_denied') return { action: 'denied' }
	if (status !== 200) {
		return retryable(status) && !error
			? { action: 'retry' }
			: { action: 'terminal', reason: `device authorization failed: ${error || `status ${status}`}` }
	}
	if (!payload) return { action: 'terminal', reason: 'token response is not a bounded JSON object' }
	const { access_token: access, refresh_token: refresh, token_type: type, scope, expires_in: expires } = payload
	if (type !== 'Bearer') return { action: 'terminal', reason: 'token type is not Bearer' }
	if (typeof access !== 'string' || !access || access.length > 4096 ||
		typeof refresh !== 'string' || !refresh || refresh.length > 4096) {
		return { action: 'terminal', reason: 'token response tokens are invalid' }
	}
	if (typeof scope !== 'string' || scope.split(' ').filter(Boolean).join(' ') !== DRIVE_SCOPE) {
		return { action: 'terminal', reason: 'granted scope is not exactly drive.file' }
	}
	if (typeof expires !== 'number' || !Number.isSafeInteger(expires) || expires <= 0) {
		return { action: 'terminal', reason: 'access token lifetime is invalid' }
	}
	return { action: 'authorized', accessToken: access, refreshToken: refresh, expiresInSeconds: expires }
}

/**
 * Refresh-token exchange. invalid_grant is the owner-visible reauthorization
 * boundary, never a retry.
 * @param {{status: number, body: unknown}} response
 */
export const classifyRefresh = ({ status, body }) => {
	requireCount(status, 'status')
	const payload = parsed(body)
	if (oauthError(payload) === 'invalid_grant') return { action: 'reauth' }
	if (status !== 200) {
		return retryable(status) ? { action: 'retry' } : { action: 'terminal', reason: `token refresh failed: ${oauthError(payload) || `status ${status}`}` }
	}
	const access = payload?.access_token
	const lifetime = payload?.expires_in
	if (payload?.token_type !== 'Bearer' || typeof access !== 'string' || !access ||
		access.length > 4096 || typeof lifetime !== 'number' ||
		!Number.isSafeInteger(lifetime) || lifetime <= 0) {
		return { action: 'terminal', reason: 'token refresh response is invalid' }
	}
	return { action: 'refreshed', accessToken: access, expiresInSeconds: lifetime }
}

/**
 * Protocol B step 5: one fixed-size chunk. Every non-final chunk is exactly
 * 256 KiB and the caller must already sit on a confirmed offset.
 * @param {{totalBytes: number, offset: number}} options
 */
export const planChunk = ({ totalBytes, offset }) => {
	requireSize(totalBytes, 'totalBytes')
	requireCount(offset, 'offset')
	if (offset >= totalBytes) fail('chunk offset is past the object end')
	if (offset % CHUNK_BYTES !== 0) fail('chunk offset is not 256 KiB aligned')
	const length = Math.min(CHUNK_BYTES, totalBytes - offset)
	const end = offset + length - 1
	return {
		offset,
		length,
		final: end === totalBytes - 1,
		contentRange: `bytes ${offset}-${end}/${totalBytes}`,
	}
}

/**
 * Parse the committed-progress Range of a 308. Progress is only ever a
 * single contiguous prefix; anything else is a protocol violation.
 * @param {unknown} header @param {number} totalBytes
 */
export const committedOffset = (header, totalBytes) => {
	requireSize(totalBytes, 'totalBytes')
	if (header === undefined || header === null) return 0
	if (typeof header !== 'string') fail('committed range must be a string header')
	const match = /^bytes=0-([0-9]{1,15})$/.exec(header)
	if (!match) fail(`committed range is not a contiguous prefix: ${header}`)
	const last = Number(match[1])
	if (!Number.isSafeInteger(last) || last >= totalBytes) fail('committed range is out of bounds')
	return last + 1
}

/**
 * Protocol B step 3: classify session initiation.
 * @param {{status: number, location: unknown, origin: string}} response
 */
export const classifyInitiate = ({ status, location, origin }) => {
	requireCount(status, 'status')
	if (status === 200) {
		if (!isSessionUri(location, origin)) return { action: 'terminal', reason: 'resumable session URI is not on the issuing origin' }
		return { action: 'created', sessionUri: location }
	}
	if (status === 401) return { action: 'refresh' }
	if (retryable(status)) return { action: 'retry' }
	if (status === 409) return { action: 'reconcile' }
	return { action: 'terminal', reason: `resumable initiation failed with status ${status}` }
}

/**
 * Protocol B step 6-7: classify one chunk PUT. Only a validated server
 * confirmation advances the durable offset; everything ambiguous returns
 * to the status query.
 * @param {{status: number, rangeHeader?: unknown, sentEnd: number, totalBytes: number}} response
 */
export const classifyChunk = ({ status, rangeHeader, sentEnd, totalBytes }) => {
	requireCount(status, 'status')
	requireCount(sentEnd, 'sentEnd')
	requireSize(totalBytes, 'totalBytes')
	if (status === 308) {
		let next
		try { next = committedOffset(rangeHeader, totalBytes) } catch (error) {
			return { action: 'terminal', reason: error instanceof Error ? error.message : 'committed range is invalid' }
		}
		if (next > sentEnd + 1) return { action: 'terminal', reason: 'server confirmed more bytes than were sent' }
		return { action: 'advance', nextOffset: next }
	}
	if (status === 200 || status === 201) return { action: 'complete' }
	if (status === 401) return { action: 'refresh' }
	if (retryable(status)) return { action: 'requery' }
	return { action: 'restart', reason: `chunk upload failed with status ${status}` }
}

/**
 * Protocol B step 4: classify the zero-body status probe of a session.
 * @param {{status: number, rangeHeader?: unknown, totalBytes: number}} response
 */
export const classifyProbe = ({ status, rangeHeader, totalBytes }) => {
	requireCount(status, 'status')
	requireSize(totalBytes, 'totalBytes')
	if (status === 200 || status === 201) return { action: 'complete' }
	if (status === 308) {
		let next
		try { next = committedOffset(rangeHeader, totalBytes) } catch (error) {
			return { action: 'terminal', reason: error instanceof Error ? error.message : 'committed range is invalid' }
		}
		return { action: 'resume', nextOffset: next }
	}
	if (status === 404) return { action: 'expired' }
	if (status === 401) return { action: 'refresh' }
	if (retryable(status)) return { action: 'requery' }
	return { action: 'terminal', reason: `session status probe failed with status ${status}` }
}

/**
 * Protocol C step 1: require the exact stored identity before any byte is
 * read back. Every deviation names itself.
 * @param {{id: string, size: number, sha256: string, parent: string}} expected
 * @param {unknown} body
 * @param {string | undefined} previousVersion
 */
export const verifyMetadata = (expected, body, previousVersion) => {
	if (!isFileId(expected.id) || !isFileId(expected.parent)) fail('expected identity is invalid')
	requireSize(expected.size, 'expected.size')
	if (!SHA256.test(expected.sha256)) fail('expected digest is invalid')
	const payload = parsed(body)
	if (!payload) fail('file metadata is not a bounded JSON object')
	if (payload.id !== expected.id) fail('file metadata names a different object')
	if (payload.trashed !== false) fail('remote object is trashed')
	if (payload.isAppAuthorized !== true) fail('remote object is not app-authorized')
	if (typeof payload.size !== 'string' || !DECIMAL.test(payload.size) ||
		Number(payload.size) !== expected.size) {
		fail(`remote size differs: expected ${expected.size}, metadata ${String(payload.size)}`)
	}
	if (typeof payload.sha256Checksum !== 'string' ||
		payload.sha256Checksum.toLowerCase() !== expected.sha256) {
		fail('remote sha256Checksum differs from the local digest')
	}
	if (!Array.isArray(payload.parents) || payload.parents.length !== 1 ||
		payload.parents[0] !== expected.parent) {
		fail('remote object is not solely under the backup root')
	}
	const capabilities = payload.capabilities
	if (!capabilities || typeof capabilities !== 'object' ||
		/** @type {Record<string, unknown>} */ (capabilities).canDownload !== true) {
		fail('remote object is not downloadable')
	}
	const version = payload.version
	if (typeof version !== 'string' || !DECIMAL.test(version)) fail('remote version is invalid')
	if (previousVersion !== undefined && version !== previousVersion) {
		fail(`remote version drifted after verification: ${previousVersion} became ${version}`)
	}
	return { version, sha256: payload.sha256Checksum.toLowerCase() }
}

/**
 * Protocol C step 2: validate one ranged readback response before its bytes
 * feed the running digest.
 * @param {{status: number, contentRange: unknown, bodyLength: number, offset: number, totalBytes: number}} response
 */
export const checkReadResponse = ({ status, contentRange, bodyLength, offset, totalBytes }) => {
	requireCount(status, 'status')
	requireCount(bodyLength, 'bodyLength')
	requireCount(offset, 'offset')
	requireSize(totalBytes, 'totalBytes')
	if (status === 200) {
		if (offset !== 0 || bodyLength !== totalBytes) fail('a whole-object response must be the exact complete object')
		return { final: true }
	}
	if (status !== 206) fail(`readback failed with status ${status}`)
	if (typeof contentRange !== 'string') fail('readback lacks a Content-Range')
	const match = /^bytes ([0-9]{1,15})-([0-9]{1,15})\/([0-9]{1,15})$/.exec(contentRange)
	if (!match) fail(`readback Content-Range is malformed: ${contentRange}`)
	const [start, end, total] = [Number(match[1]), Number(match[2]), Number(match[3])]
	if (total !== totalBytes) fail(`readback total drifted: expected ${totalBytes}, response ${total}`)
	if (start !== offset || end < start || end >= total) fail('readback range does not match the request')
	if (bodyLength !== end - start + 1) fail('readback body length does not match its Content-Range')
	return { final: end === total - 1 }
}

/**
 * Protocol C step 3: the three-way identity. Only exact agreement of local,
 * metadata, and readback size and digest verifies an object.
 * @param {{readBytes: number, localSize: number, readSha256: string, localSha256: string, metadataSha256: string}} evidence
 */
export const finishVerify = ({ readBytes, localSize, readSha256, localSha256, metadataSha256 }) => {
	requireCount(readBytes, 'readBytes')
	requireSize(localSize, 'localSize')
	for (const [name, value] of Object.entries({ readSha256, localSha256, metadataSha256 })) {
		if (typeof value !== 'string' || !SHA256.test(value)) fail(`${name} is not a canonical digest`)
	}
	if (readBytes !== localSize) fail(`readback returned ${readBytes} bytes for a ${localSize}-byte object`)
	if (readSha256 !== localSha256) fail('readback digest differs from the local digest')
	if (metadataSha256 !== localSha256) fail('metadata digest differs from the local digest')
	return true
}

/**
 * Remote unit lifecycle. verified is reachable from degraded (a late
 * success repairs the promise); failed is sticky and only an operator
 * ceremony may clear it.
 * @param {string} current @param {string} next
 */
export const advanceRemoteState = (current, next) => {
	/** @type {Record<string, string[] | undefined>} */
	const transitions = {
		pending: ['syncing'],
		syncing: ['verified', 'degraded', 'failed'],
		degraded: ['verified', 'failed'],
		verified: [],
		failed: [],
	}
	const allowed = transitions[current]
	if (!allowed || !REMOTE_STATES.includes(next)) fail('remote state is unknown')
	if (current === next) return next
	if (!allowed.includes(next)) fail(`remote state cannot move from ${current} to ${next}`)
	return next
}

/**
 * protected_through is the capture time of the newest unit whose payload
 * AND descriptor are both verified with no unverified unit before it. It
 * never moves backwards.
 * @param {Array<{payloadVerified: boolean, descriptorVerified: boolean, capturedAtMs: number}>} units
 * @param {number} previousMs
 */
export const protectedThrough = (units, previousMs) => {
	requireCount(previousMs, 'previousMs')
	let through = previousMs
	let last = 0
	for (const unit of units) {
		requireCount(unit.capturedAtMs, 'capturedAtMs')
		if (unit.capturedAtMs < last) fail('units are not in capture order')
		last = unit.capturedAtMs
		if (unit.payloadVerified !== true || unit.descriptorVerified !== true) break
		if (unit.capturedAtMs > through) through = unit.capturedAtMs
	}
	return through
}

