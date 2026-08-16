import {
	accountOrigin,
	CHUNK_BYTES,
	checkReadResponse,
	classifyChunk,
	classifyDevicePoll,
	classifyDeviceStart,
	classifyInitiate,
	classifyProbe,
	classifyRefresh,
	driveOrigin,
	DRIVE_SCOPE,
	finishVerify,
	isFileId,
	isSessionUri,
	retryable,
	retryDelay,
	verifyMetadata,
} from './drive.js'

const MAXIMUM_ATTEMPTS = 6
const MAXIMUM_RESPONSE_BYTES = 262144 + 65536

/** @type {(reason: string) => never} */
const fail = reason => { throw new Error(reason) }

/** Reauthorization is an owner ceremony, not a retry the driver may absorb. */
export class ReauthorizationRequired extends Error {}

/** @param {Record<string, string>} fields */
const encodeForm = fields => Object.entries(fields)
	.map(([key, value]) => `${encodeURIComponent(key)}=${encodeURIComponent(value)}`)
	.join('&')

/**
 * The transfer driver. Every effect arrives injected so the whole protocol
 * surface runs under vitest against a scripted transport:
 * - request({url, method, headers, body, maxBody}) -> {status, header(name), body()}
 *   where body() returns a Uint8Array and header() a string or undefined.
 * - now() -> monotonic milliseconds; sleep(ms) -> Promise; random() -> [0, 1).
 * @param {{request: Function, now: () => number, sleep: (ms: number) => Promise<void>, random: () => number, testOrigin?: string}} deps
 */
export const createRemote = ({ request, now, sleep, random, testOrigin }) => {
	const drive = driveOrigin(testOrigin)
	const account = accountOrigin(testOrigin)

	/** @param {{body: () => Promise<Uint8Array>}} response */
	const text = async response => {
		const bytes = await response.body()
		let decoded = ''
		for (const byte of bytes) decoded += String.fromCharCode(byte)
		return decoded
	}

	/**
	 * Bounded classify-retry loop shared by every call: the classifier maps
	 * one response to an action; transport errors and retryable statuses
	 * consume attempts with jittered backoff inside an absolute deadline.
	 * A classifier returning undefined asks for another attempt.
	 * @param {string} label
	 * @param {() => Promise<any>} send
	 * @param {(response: any) => any} classify
	 * @returns {Promise<any>}
	 */
	const attempt = async (label, send, classify) => {
		const deadline = now() + 120000
		for (let turn = 0; turn < MAXIMUM_ATTEMPTS; turn++) {
			if (now() > deadline) fail(`${label} exceeded its operation deadline`)
			let response
			try {
				response = await send()
			} catch (error) {
				if (turn === MAXIMUM_ATTEMPTS - 1) throw error
				await sleep(retryDelay({ attempt: turn, random: random() }))
				continue
			}
			const outcome = await classify(response)
			if (outcome !== undefined) return outcome
			const seconds = Number(response.header('retry-after'))
			await sleep(retryDelay({
				attempt: turn,
				retryAfterSeconds: Number.isSafeInteger(seconds) && seconds >= 0 ? seconds : undefined,
				random: random(),
			}))
		}
		fail(`${label} exhausted its retry budget`)
	}

	/**
	 * Protocol A. onCode receives the verification URL and user code for the
	 * owner; polling then follows the server interval until the deadline.
	 * @param {{clientId: string, clientSecret: string, onCode: (details: {verificationUrl: string, userCode: string, expiresInSeconds: number}) => void}} options
	 */
	const authorize = async ({ clientId, clientSecret, onCode }) => {
		const started = await attempt('device code request',
			() => request({
				url: `${account}/device/code`,
				method: 'POST',
				headers: { 'content-type': 'application/x-www-form-urlencoded' },
				body: encodeForm({ client_id: clientId, scope: DRIVE_SCOPE }),
				maxBody: MAXIMUM_RESPONSE_BYTES,
			}),
			async response => {
				const result = classifyDeviceStart({ status: response.status, body: await text(response) })
				if (result.action === 'retry') return undefined
				if (result.action === 'terminal') fail(result.reason ?? 'unnamed terminal failure')
				return result
			})
		onCode({
			verificationUrl: started.verificationUrl,
			userCode: started.userCode,
			expiresInSeconds: started.expiresInSeconds,
		})
		const deadline = now() + started.expiresInSeconds * 1000
		let interval = started.intervalSeconds
		for (;;) {
			if (now() > deadline) fail('device authorization expired before the owner completed consent')
			await sleep(interval * 1000)
			const response = await request({
				url: `${account}/token`,
				method: 'POST',
				headers: { 'content-type': 'application/x-www-form-urlencoded' },
				body: encodeForm({
					client_id: clientId,
					client_secret: clientSecret,
					device_code: started.deviceCode,
					grant_type: 'urn:ietf:params:oauth:grant-type:device_code',
				}),
				maxBody: MAXIMUM_RESPONSE_BYTES,
			})
			const result = classifyDevicePoll({ status: response.status, body: await text(response) })
			if (result.action === 'authorized') return result
			if (result.action === 'denied') fail('the owner denied the authorization request')
			if (result.action === 'terminal') fail(result.reason ?? 'unnamed terminal failure')
			if (result.action === 'slow') interval += 5
		}
	}

	/** @param {{clientId: string, clientSecret: string, refreshToken: string}} options */
	const refresh = ({ clientId, clientSecret, refreshToken }) => attempt('token refresh',
		() => request({
			url: `${account}/token`,
			method: 'POST',
			headers: { 'content-type': 'application/x-www-form-urlencoded' },
			body: encodeForm({
				client_id: clientId,
				client_secret: clientSecret,
				refresh_token: refreshToken,
				grant_type: 'refresh_token',
			}),
			maxBody: MAXIMUM_RESPONSE_BYTES,
		}),
		async response => {
			const result = classifyRefresh({ status: response.status, body: await text(response) })
			if (result.action === 'retry') return undefined
			if (result.action === 'reauth') throw new ReauthorizationRequired('the stored grant is no longer valid')
			if (result.action === 'terminal') fail(result.reason ?? 'unnamed terminal failure')
			return result
		})

	/** @param {string} token */
	const fingerprint = token => attempt('account fingerprint',
		() => request({
			url: `${drive}/drive/v3/about?fields=user(me,permissionId)`,
			method: 'GET',
			headers: { authorization: `Bearer ${token}` },
			maxBody: MAXIMUM_RESPONSE_BYTES,
		}),
		async response => {
			if (retryable(response.status)) return undefined
			if (response.status !== 200) fail(`about.get failed with status ${response.status}`)
			let payload
			try { payload = JSON.parse(await text(response)) } catch { fail('about.get returned invalid JSON') }
			const user = payload?.user
			if (user?.me !== true || typeof user.permissionId !== 'string' || !user.permissionId ||
				user.permissionId.length > 128) {
				fail('about.get did not identify the authorized account')
			}
			return { permissionId: user.permissionId }
		})

	/** @param {string} token */
	const generateId = token => attempt('id allocation',
		() => request({
			url: `${drive}/drive/v3/files/generateIds?count=1&space=drive&type=files`,
			method: 'GET',
			headers: { authorization: `Bearer ${token}` },
			maxBody: MAXIMUM_RESPONSE_BYTES,
		}),
		async response => {
			if (retryable(response.status)) return undefined
			if (response.status !== 200) fail(`generateIds failed with status ${response.status}`)
			let payload
			try { payload = JSON.parse(await text(response)) } catch { fail('generateIds returned invalid JSON') }
			const ids = payload?.ids
			if (!Array.isArray(ids) || ids.length !== 1 || !isFileId(ids[0])) {
				fail('generateIds did not return exactly one bounded ID')
			}
			return { fileId: ids[0] }
		})

	/**
	 * Protocol A step 6: create the exclusive metadata-only root folder with
	 * a pre-generated ID. A conflict means the folder already exists and the
	 * caller validates it instead.
	 * @param {{token: string, fileId: string, name: string, appProperties: Record<string, string>}} options
	 */
	const createFolder = ({ token, fileId, name, appProperties }) => {
		if (!isFileId(fileId)) fail('folder identity is invalid')
		return attempt('root folder creation',
			() => request({
				url: `${drive}/drive/v3/files?fields=id,mimeType,appProperties,isAppAuthorized`,
				method: 'POST',
				headers: {
					authorization: `Bearer ${token}`,
					'content-type': 'application/json; charset=UTF-8',
				},
				body: JSON.stringify({
					id: fileId,
					name,
					mimeType: 'application/vnd.google-apps.folder',
					appProperties,
				}),
				maxBody: MAXIMUM_RESPONSE_BYTES,
			}),
			async response => {
				if (retryable(response.status)) return undefined
				if (response.status === 409) return { existing: true }
				if (response.status !== 200) fail(`root folder creation failed with status ${response.status}`)
				let payload
				try { payload = JSON.parse(await text(response)) } catch { fail('root folder creation returned invalid JSON') }
				if (payload?.id !== fileId ||
					payload.mimeType !== 'application/vnd.google-apps.folder' ||
					payload.isAppAuthorized !== true) {
					fail('created root folder identity does not match')
				}
				return { existing: false }
			})
	}

	/**
	 * Protocol D step 3: validate the sealed root directly by ID. A missing
	 * or unauthorized root is recovery_blocked, never an empty backup.
	 * @param {{token: string, fileId: string}} options
	 */
	const validateFolder = ({ token, fileId }) => {
		if (!isFileId(fileId)) fail('folder identity is invalid')
		return attempt('root folder validation',
			() => request({
				url: `${drive}/drive/v3/files/${fileId}?fields=id,mimeType,trashed,isAppAuthorized,appProperties`,
				method: 'GET',
				headers: { authorization: `Bearer ${token}` },
				maxBody: MAXIMUM_RESPONSE_BYTES,
			}),
			async response => {
				if (retryable(response.status)) return undefined
				if (response.status !== 200) fail(`sealed root folder is not reachable: status ${response.status}`)
				let payload
				try { payload = JSON.parse(await text(response)) } catch { fail('root folder validation returned invalid JSON') }
				if (payload?.id !== fileId ||
					payload.mimeType !== 'application/vnd.google-apps.folder' ||
					payload.trashed !== false || payload.isAppAuthorized !== true) {
					fail('sealed root folder identity does not match')
				}
				return true
			})
	}

	/**
	 * Protocol D step 4: enumerate the complete catalog under one parent.
	 * Every continuation token is consumed and an incomplete search is
	 * failure, so the result is either the whole catalog or an error.
	 * @param {{token: string, parent: string}} options
	 */
	const list = async ({ token, parent }) => {
		if (!isFileId(parent)) fail('listing parent is invalid')
		const catalog = []
		let pageToken
		for (let page = 0; page < 1000; page++) {
			const query = new URLSearchParams({
				q: `'${parent}' in parents and trashed = false`,
			})
			if (pageToken !== undefined) query.set('pageToken', pageToken)
			const listing = await attempt('catalog listing',
				() => request({
					url: `${drive}/drive/v3/files?${query}`,
					method: 'GET',
					headers: { authorization: `Bearer ${token}` },
					maxBody: MAXIMUM_RESPONSE_BYTES,
				}),
				async response => {
					if (retryable(response.status)) return undefined
					if (response.status !== 200) fail(`catalog listing failed with status ${response.status}`)
					let payload
					try { payload = JSON.parse(await text(response)) } catch { fail('catalog listing returned invalid JSON') }
					if (payload?.incompleteSearch !== false || !Array.isArray(payload.files)) {
						fail('catalog listing is not a complete search')
					}
					return payload
				})
			for (const file of listing.files) {
				if (!isFileId(file?.id)) fail('catalog listing carries an invalid file ID')
				catalog.push(file)
			}
			pageToken = listing.nextPageToken
			if (pageToken === undefined) return catalog
			if (typeof pageToken !== 'string' || !pageToken) fail('catalog listing returned an invalid page token')
		}
		fail('catalog listing exceeded its page budget')
	}

	/**
	 * Retire one immutable object. 404 counts as already gone so an
	 * interrupted retirement pass is idempotent.
	 * @param {{token: string, fileId: string}} options
	 */
	const remove = ({ token, fileId }) => {
		if (!isFileId(fileId)) fail('removal identity is invalid')
		return attempt('object removal',
			() => request({
				url: `${drive}/drive/v3/files/${fileId}`,
				method: 'DELETE',
				headers: { authorization: `Bearer ${token}` },
				maxBody: MAXIMUM_RESPONSE_BYTES,
			}),
			response => {
				if (retryable(response.status)) return undefined
				if (response.status === 204 || response.status === 404) return true
				fail(`object removal failed with status ${response.status}`)
			})
	}

	/**
	 * Protocol B. read(offset, length) supplies exact ciphertext bytes; the
	 * saved session hooks persist confirmed progress before it is trusted.
	 * @param {{token: () => Promise<string>, fileId: string, name: string, parent: string, totalBytes: number, appProperties: Record<string, string>, read: (offset: number, length: number) => Uint8Array, session?: {uri: string, save: (uri: string) => void, clear: () => void}, saveOffset: (offset: number) => void}} options
	 */
	const upload = async ({ token, fileId, name, parent, totalBytes, appProperties, read, session, saveOffset }) => {
		if (!isFileId(fileId) || !isFileId(parent)) fail('upload identity is invalid')
		let sessionUri = session?.uri
		let offset
		const initiate = async () => {
			const created = await attempt('resumable initiation',
				async () => request({
					url: `${drive}/upload/drive/v3/files?uploadType=resumable&fields=id`,
					method: 'POST',
					headers: {
						authorization: `Bearer ${await token()}`,
						'content-type': 'application/json; charset=UTF-8',
						'x-upload-content-type': 'application/octet-stream',
						'x-upload-content-length': String(totalBytes),
					},
					body: JSON.stringify({
						id: fileId,
						name,
						mimeType: 'application/octet-stream',
						parents: [parent],
						appProperties,
					}),
					maxBody: MAXIMUM_RESPONSE_BYTES,
				}),
				response => {
					const result = classifyInitiate({
						status: response.status,
						location: response.header('location'),
						origin: drive,
					})
					if (result.action === 'retry') return undefined
					if (result.action === 'refresh') return undefined
					if (result.action === 'reconcile') return { existing: true }
					if (result.action === 'terminal') fail(result.reason ?? 'unnamed terminal failure')
					return { sessionUri: result.sessionUri }
				})
			if (created.existing) return false
			const uri = created.sessionUri
			if (typeof uri !== 'string') fail('resumable initiation returned no session URI')
			sessionUri = uri
			session?.save(uri)
			offset = 0
			saveOffset(0)
			return true
		}
		// Content-Length belongs to the engine, which derives it from the
		// exact body it sends; a caller-supplied copy is a reserved header.
		const probe = () => attempt('session status probe',
			async () => request({
				url: sessionUri,
				method: 'PUT',
				headers: {
					authorization: `Bearer ${await token()}`,
					'content-range': `bytes */${totalBytes}`,
				},
				body: new Uint8Array(0),
				maxBody: MAXIMUM_RESPONSE_BYTES,
			}),
			response => {
				const result = classifyProbe({
					status: response.status,
					rangeHeader: response.header('range'),
					totalBytes,
				})
				if (result.action === 'requery' || result.action === 'refresh') return undefined
				if (result.action === 'terminal') fail(result.reason ?? 'unnamed terminal failure')
				return result
			})

		if (sessionUri && !isSessionUri(sessionUri, drive)) {
			session?.clear()
			sessionUri = undefined
		}
		if (!sessionUri && !await initiate()) return { existing: true }
		let restarts = 0
		const restart = async () => {
			if (++restarts > 2) fail('resumable upload exceeded its session restart budget')
			session?.clear()
			sessionUri = undefined
			offset = undefined
			return initiate()
		}
		for (;;) {
			if (offset === undefined) {
				const status = await probe()
				if (status.action === 'complete') return { existing: false }
				if (status.action === 'expired') {
					if (!await restart()) return { existing: true }
					continue
				}
				offset = status.nextOffset
				saveOffset(offset)
			}
			if (offset >= totalBytes) fail('confirmed offset is past the object end')
			const start = offset
			const length = Math.min(CHUNK_BYTES, totalBytes - start)
			const bytes = read(start, length)
			if (!(bytes instanceof Uint8Array) || bytes.length !== length) {
				fail('ciphertext read returned the wrong chunk')
			}
			let response
			try {
				response = await request({
					url: sessionUri,
					method: 'PUT',
					headers: {
						authorization: `Bearer ${await token()}`,
						'content-range': `bytes ${start}-${start + length - 1}/${totalBytes}`,
					},
					body: bytes,
					maxBody: MAXIMUM_RESPONSE_BYTES,
				})
			} catch {
				offset = undefined
				continue
			}
			const result = classifyChunk({
				status: response.status,
				rangeHeader: response.header('range'),
				sentEnd: start + length - 1,
				totalBytes,
			})
			if (result.action === 'complete') return { existing: false }
			if (result.action === 'advance') {
				if (typeof result.nextOffset !== 'number') fail('advance without a confirmed offset')
				offset = result.nextOffset
				saveOffset(offset)
				continue
			}
			if (result.action === 'terminal') fail(result.reason ?? 'unnamed terminal failure')
			if (result.action === 'restart') {
				if (!await restart()) return { existing: true }
				continue
			}
			offset = undefined
			await sleep(retryDelay({ attempt: 1, random: random() }))
		}
	}

	/**
	 * Protocol C. digest() is an incremental SHA-256 factory so readback
	 * never retains the object.
	 * @param {{token: () => Promise<string>, expected: {id: string, size: number, sha256: string, parent: string}, previousVersion?: string, digest: () => {update: (bytes: Uint8Array) => void, hex: () => string}}} options
	 */
	const verifyObject = async ({ token, expected, previousVersion, digest }) => {
		const metadata = await attempt('verification metadata',
			async () => request({
				url: `${drive}/drive/v3/files/${expected.id}?fields=id,size,md5Checksum,sha256Checksum,version,parents,trashed,isAppAuthorized,appProperties,capabilities(canDownload)`,
				method: 'GET',
				headers: { authorization: `Bearer ${await token()}` },
				maxBody: MAXIMUM_RESPONSE_BYTES,
			}),
			async response => {
				if (retryable(response.status) || response.status === 401) return undefined
				if (response.status !== 200) fail(`file metadata failed with status ${response.status}`)
				return verifyMetadata(expected, await text(response), previousVersion)
			})
		const hasher = digest()
		let read = 0
		while (read < expected.size) {
			const start = read
			const end = Math.min(start + CHUNK_BYTES, expected.size) - 1
			const outcome = await attempt('verification readback',
				// The engine always negotiates identity encoding itself.
				async () => request({
					url: `${drive}/drive/v3/files/${expected.id}?alt=media`,
					method: 'GET',
					headers: {
						authorization: `Bearer ${await token()}`,
						range: `bytes=${start}-${end}`,
					},
					maxBody: MAXIMUM_RESPONSE_BYTES,
				}),
				async response => {
					if (retryable(response.status) || response.status === 401) return undefined
					const bytes = await response.body()
					const checked = checkReadResponse({
						status: response.status,
						contentRange: response.header('content-range'),
						bodyLength: bytes.length,
						offset: start,
						totalBytes: expected.size,
					})
					return { bytes, final: checked.final }
				})
			hasher.update(outcome.bytes)
			read += outcome.bytes.length
			if (outcome.final && read !== expected.size) fail('readback finished before the object end')
		}
		finishVerify({
			readBytes: read,
			localSize: expected.size,
			readSha256: hasher.hex(),
			localSha256: expected.sha256,
			metadataSha256: metadata.sha256,
		})
		return { version: metadata.version }
	}

	return {
		authorize,
		refresh,
		fingerprint,
		generateId,
		createFolder,
		validateFolder,
		list,
		remove,
		upload,
		verify: verifyObject,
	}
}
