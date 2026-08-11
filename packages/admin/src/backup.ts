// Pure parser for the App-data backup projection (`ajo.backup.state/v1`):
// the operator sweep's outcome, republished after every run. Each row is one
// leaf's verified archive — taken epoch, size, checksum — or the word for
// its failure. What the admin watches is the sweep RUNNING and SUCCEEDING:
// a backup that stopped happening must never read as covered data. Same
// rule as every projection parser: no `node:` import; the read lives in
// handler.ts.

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

const HEADER = ['schema', 'generated', 'result', 'reason']
const RESULTS = ['ok', 'failed']
const STATUSES = ['ok', 'failed']
const positive = /^[1-9][0-9]*$/
const size = /^(0|[1-9][0-9]*)$/
const REASON = /^[a-z0-9_]{1,64}$/
// The same name shape the leaves are held to: `<app>` or `<env>.<app>`.
const APP = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)?$/
const SHA = /^[0-9a-f]{64}$/

const split = (line: string): [string, string] | undefined => {
	const at = line.indexOf('\t')
	return at === -1 ? undefined : [line.slice(0, at), line.slice(at + 1)]
}

export const parseBackupState = (text: string): BackupRecord => {
	const lines = text.split('\n')
	if (lines[lines.length - 1] === '') lines.pop()

	const first = lines[0] === undefined ? undefined : split(lines[0])
	const schema = first && first[0] === 'schema' ? first[1] : (lines[0] ?? '')
	const reject = (): BackupRecord => ({ kind: 'invalid', schema })

	if (!first || first[0] !== 'schema' || first[1] !== BACKUP_SCHEMA) return reject()
	if (lines.length < HEADER.length) return reject()

	const header: Record<string, string> = {}
	for (let index = 1; index < HEADER.length; index++) {
		const pair = split(lines[index])
		if (!pair || pair[0] !== HEADER[index]) return reject()
		header[pair[0]] = pair[1]
	}

	if (!positive.test(header.generated)) return reject()
	if (!RESULTS.includes(header.result)) return reject()
	if (header.result === 'ok' && header.reason !== '') return reject()
	if (header.result === 'failed' && !REASON.test(header.reason)) return reject()

	const seen = new Set<string>()
	const backups: BackupRow[] = []
	for (let index = HEADER.length; index < lines.length; index++) {
		const fields = lines[index].split('\t')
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
