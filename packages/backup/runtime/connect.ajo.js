import app from 'runtime:app'
import { createHash, randomBytes, randomUUID } from 'runtime:crypto'
import { readBytes, stat, writeAtomic } from 'runtime:fs'
import { createRemote } from './remote.js'
import { CONNECTION_SCHEMA, parseConnection } from './uploader.js'

const PRIVATE_ROOT = '/ajo/bkp'
const CONNECTION_PATH = `${PRIVATE_ROOT}/drive.tsv`

const fail = reason => { throw new Error(reason) }
const hex = bytes => [...bytes].map(value => value.toString(16).padStart(2, '0')).join('')

const requireToken = name => {
	const value = app.env(name)
	if (typeof value !== 'string' || !value || value.length > 4096 || !/^[\x21-\x7e]+$/.test(value)) {
		fail(`${name} must be printable ASCII`)
	}
	return value
}

const existing = () => {
	let found
	try { found = stat(CONNECTION_PATH) } catch { return undefined }
	if (found.type !== 'file' || found.size <= 0 || found.size > 16384) {
		fail('an existing drive connection record is not a bounded regular file')
	}
	return parseConnection(new TextDecoder().decode(readBytes(CONNECTION_PATH, 0, found.size)))
}

const digest = () => {
	const hasher = createHash('sha256')
	return {
		update: bytes => hasher.update(bytes),
		hex: () => hex(hasher.digest()),
	}
}

const connect = async () => {
	if (app.argv.length) fail('the backup connect ceremony does not accept arguments')
	const [clientId, clientSecret] =
		['AJO_BKP_CLIENT_ID', 'AJO_BKP_CLIENT_SECRET'].map(requireToken)
	let sealed = existing()
	// A fresh host recovering from total loss has no sealed record; the
	// recovery kit's pins take its place, so the account and the root are
	// still required to match what the lost host was bound to.
	const pinnedAccount = app.env('AJO_BKP_PIN_ACCOUNT')
	const pinnedRoot = app.env('AJO_BKP_PIN_ROOT')
	if ((pinnedAccount === undefined) !== (pinnedRoot === undefined)) {
		fail('recovery pins require both AJO_BKP_PIN_ACCOUNT and AJO_BKP_PIN_ROOT')
	}
	if (pinnedAccount !== undefined) {
		if (sealed) fail('recovery pins are for a fresh host; a sealed record already exists')
		const account = requireToken('AJO_BKP_PIN_ACCOUNT')
		const root = requireToken('AJO_BKP_PIN_ROOT')
		sealed = { clientId, clientSecret, refreshToken: '', permissionId: account, rootId: root }
	}
	const driver = createRemote({
		request: async ({ url, method, headers, body, maxBody }) => {
			const response = await fetch(url, { method, headers, body, maxBody, redirect: 'manual' })
			return {
				status: response.status,
				header: name => response.headers.get(name) ?? undefined,
				body: async () => new Uint8Array(await response.arrayBuffer()),
			}
		},
		now: () => performance.now(),
		sleep: ms => new Promise(resolve => setTimeout(resolve, ms)),
		random: () => Math.random(),
		testOrigin: app.env('AJO_BKP_TEST_DRIVE_ORIGIN'),
	})

	const grant = await driver.authorize({
		clientId,
		clientSecret,
		onCode: ({ verificationUrl, userCode, expiresInSeconds }) => {
			console.log(`[ajo] on a trusted browser, open ${verificationUrl}`)
			console.log(`[ajo] sign into the backup Google account and enter code ${userCode}`)
			console.log(`[ajo] the code expires in ${Math.floor(expiresInSeconds / 60)} minutes`)
		},
	})
	const access = grant.accessToken

	// The account fingerprint binds the grant to one Google account forever:
	// a reconnection completed by any other account dies here, before the
	// record and long before an upload.
	const { permissionId } = await driver.fingerprint(access)
	if (sealed && sealed.permissionId !== permissionId) {
		fail(`the consent was completed by a different Google account: expected ${sealed.permissionId}, got ${permissionId}`)
	}

	let rootId
	if (sealed) {
		rootId = sealed.rootId
		await driver.validateFolder({ token: access, fileId: rootId })
	} else {
		rootId = (await driver.generateId(access)).fileId
		await driver.createFolder({
			token: access,
			fileId: rootId,
			name: 'ajo-backups',
			appProperties: { ajo_schema: 'ajo.bkp/v1', ajo_kind: 'root' },
		})
	}

	// OAuth success alone is not target health: one small immutable object
	// must survive the exact upload-then-full-readback path units will use.
	const probe = randomBytes(1024)
	const probeHash = hex(createHash('sha256').update(probe).digest())
	const probeId = (await driver.generateId(access)).fileId
	const token = async () => access
	await driver.upload({
		token,
		fileId: probeId,
		name: `connect-probe-${randomUUID()}.bin`,
		parent: rootId,
		totalBytes: probe.length,
		appProperties: { ajo_schema: 'ajo.bkp/v1', ajo_kind: 'probe' },
		read: (offset, length) => probe.slice(offset, offset + length),
		saveOffset: () => {},
	})
	await driver.verify({
		token,
		expected: { id: probeId, size: probe.length, sha256: probeHash, parent: rootId },
		digest,
	})

	writeAtomic(CONNECTION_PATH, [
		CONNECTION_SCHEMA,
		`client_id\t${clientId}`,
		`client_secret\t${clientSecret}`,
		`refresh_token\t${grant.refreshToken}`,
		`permission_id\t${permissionId}`,
		`root_id\t${rootId}`,
		'',
	].join('\n'))
	console.log(`[ajo] backup target connected\troot=${rootId}\taccount=${permissionId}`)
	console.log('[ajo] restart the backup coordinator to pick up the connection')
}

try {
	await connect()
} catch (error) {
	throw `ajo_backup_connect_error\t${error instanceof Error ? error.message : String(error)}`
}
