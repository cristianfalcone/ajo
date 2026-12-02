// Parse the host's local App-backup projection.

import { LISTED } from './group'
import { table, type Projection, type Table } from './projection'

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

/** The `ajo.backup.state/v1` projection, parsed whole: result `ok` or
 * `failed`, with a single-token reason on failure. */
export type BackupState = Table<BackupRow>
export type BackupRecord = Projection<BackupState>

export const BACKUP_SCHEMA = 'ajo.backup.state/v1'

const STATUSES = ['ok', 'failed']
const positive = /^[1-9][0-9]*$/
const size = /^(0|[1-9][0-9]*)$/
const SHA = /^[0-9a-f]{64}$/

export const parseBackupState = (text: string): BackupRecord => {
	const seen = new Set<string>()
	return table(text, BACKUP_SCHEMA, {
		results: ['ok', 'failed'],
		reason: /^[a-z0-9_]{1,64}$/,
		fields: { backup: 6 },
		row: ([, app, taken, bytes, sha256, status]) => {
			if (!LISTED.test(app) || !positive.test(taken) || !size.test(bytes) || !STATUSES.includes(status)) return undefined
			if (status === 'ok' ? !SHA.test(sha256) || bytes === '0' : sha256 !== '-') return undefined
			// Two rows for one name is not a report, it is a contradiction.
			if (seen.has(app)) return undefined
			seen.add(app)
			return { app, taken: Number(taken), bytes: Number(bytes), sha256, status: status as BackupRow['status'] }
		},
	})
}
