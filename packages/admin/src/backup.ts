// Parse the host's local App-backup projection.

import { projection } from './projection'

/** One leaf's outcome: a verified archive, or the fact that there is none. */
export type BackupRow = {
	app: string
	/** Epoch the archive was taken (the attempt's epoch on failure). */
	taken: number
	/** Archive size in bytes; 0 on failure. */
	bytes: number
	/** The archive's sha256; `-` on failure. */
	sha256: string
	status: 'ok' | 'failed'
}

/** The `ajo.backup.state/v1` projection, parsed whole. */
export type BackupState = {
	generated: number
	result: 'ok' | 'failed'
	/** Single-token reason the sweep wrote on failure; empty when ok. */
	reason: string
	backups: BackupRow[]
}

export type BackupRecord =
	| { kind: 'missing' }
	| { kind: 'invalid'; schema: string }
	| { kind: 'ok'; record: BackupState }

export const BACKUP_SCHEMA = 'ajo.backup.state/v1'

const RESULTS = ['ok', 'failed']
const STATUSES = ['ok', 'failed']
const positive = /^[1-9][0-9]*$/
const size = /^(0|[1-9][0-9]*)$/
const REASON = /^[a-z0-9_]{1,64}$/
// The same name shape the leaves are held to: `<app>` or `<env>.<app>`.
const APP = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)?$/
const SHA = /^[0-9a-f]{64}$/

export const parseBackupState = (text: string): BackupRecord => {
	const content = projection(text, BACKUP_SCHEMA)
	if (content.kind === 'invalid') return content
	const { header } = content
	const reject = (): BackupRecord => ({ kind: 'invalid', schema: BACKUP_SCHEMA })

	if (!RESULTS.includes(header.result)) return reject()
	if (header.result === 'ok' && header.reason !== '') return reject()
	if (header.result === 'failed' && !REASON.test(header.reason)) return reject()

	const seen = new Set<string>()
	const backups: BackupRow[] = []
	for (const line of content.rows) {
		const fields = line.split('\t')
		if (fields.length !== 6 || fields[0] !== 'backup') return reject()
		const [, app, taken, bytes, sha256, status] = fields
		if (!APP.test(app)) return reject()
		if (!positive.test(taken)) return reject()
		if (!size.test(bytes)) return reject()
		if (!STATUSES.includes(status)) return reject()
		if (status === 'ok' && (!SHA.test(sha256) || bytes === '0')) return reject()
		if (status === 'failed' && sha256 !== '-') return reject()
		// Two rows for one name is not a report, it is a contradiction.
		if (seen.has(app)) return reject()
		seen.add(app)
		backups.push({
			app,
			taken: Number(taken),
			bytes: Number(bytes),
			sha256,
			status: status as BackupRow['status'],
		})
	}

	return {
		kind: 'ok',
		record: {
			generated: Number(header.generated),
			result: header.result as BackupState['result'],
			reason: header.reason,
			backups,
		},
	}
}
