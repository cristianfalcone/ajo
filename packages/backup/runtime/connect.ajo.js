import app from 'runtime:app'
import { randomBytes, randomUUID, sha256 } from 'runtime:crypto'
import { writeAtomic } from 'runtime:fs'
import { isFileId } from './drive.js'
import { digest, driveDeps, hex, readRecord } from './engine.js'
import { encodeConnection, parseConnection } from './records.js'
import { createRemote } from './remote.js'

const PRIVATE_ROOT = '/ajo/bkp'
const CONNECTION_PATH = `${PRIVATE_ROOT}/drive.tsv`

const fail = reason => { throw new Error(reason) }

const requireToken = name => {
	const value = app.env(name)
	if (typeof value !== 'string' || !value || value.length > 4096 || !/^[\x21-\x7e]+$/.test(value)) {
		fail(`${name} must be printable ASCII`)
	}
	return value
}

const connect = async () => {
	if (app.argv.length) fail('the backup connect ceremony does not accept arguments')
	const [clientId, clientSecret] =
		['AJO_BKP_CLIENT_ID', 'AJO_BKP_CLIENT_SECRET'].map(requireToken)
	const record = readRecord(CONNECTION_PATH)
	let sealed = record === undefined ? undefined : parseConnection(record)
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
		// The root is interpolated into Drive URLs that carry the bearer token.
		if (!isFileId(pinnedRoot)) fail('AJO_BKP_PIN_ROOT must be a Drive file ID')
		sealed = { clientId, clientSecret, refreshToken: '', permissionId: account, rootId: pinnedRoot }
	}
	const driver = createRemote(driveDeps(app.env('AJO_BKP_TEST_DRIVE_ORIGIN')))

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
	const probeHash = hex(sha256(probe))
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
	})
	await driver.verify({
		token,
		expected: { id: probeId, size: probe.length, sha256: probeHash, parent: rootId },
		digest,
	})

	writeAtomic(CONNECTION_PATH, encodeConnection({
		clientId,
		clientSecret,
		refreshToken: grant.refreshToken,
		permissionId,
		rootId,
	}))
	console.log(`[ajo] backup target connected\troot=${rootId}\taccount=${permissionId}`)
	console.log('[ajo] restart the backup coordinator to pick up the connection')
}

try {
	await connect()
} catch (error) {
	throw `ajo_backup_connect_error\t${error instanceof Error ? error.message : String(error)}`
}
