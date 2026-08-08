// The backup contract, exercised through the exact entry the container runs.
// The source database stays OPEN across the suite on purpose: the claim under
// test is that a live WAL database copies consistently — which `cp` cannot
// promise — and that every verdict is earned on the copy, never assumed from
// the source. Failures are asserted by their reason: a refusal for the wrong
// reason refuses nothing.

import { execFile } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'
import Database from 'better-sqlite3'
import { afterAll, expect, test } from 'vitest'

const app = fileURLToPath(new URL('../', import.meta.url))
const script = `${app}runtime/backup.mjs`
const execute = promisify(execFile)

const dir = mkdtempSync(join(tmpdir(), 'admin-backup-'))
const source = join(dir, 'live.sqlite')

const live = new Database(source)
live.pragma('journal_mode = WAL')
live.exec(`
	create table users (id integer primary key, email text not null);
	create table credentials (id text primary key, user integer not null references users(id));
`)
live.prepare('insert into users (email) values (?)').run('owner@example.dev')

afterAll(() => {
	live.close()
	rmSync(dir, { recursive: true, force: true })
})

type Failure = { code: number; stderr: string }

const run = (args: string[], env: Record<string, string> = {}) =>
	execute(process.execPath, [script, ...args], { env: { ...process.env, ...env } })

const refused = async (work: ReturnType<typeof run>): Promise<Failure> => {
	try {
		await work
	} catch (error) {
		return error as Failure
	}
	throw new Error('expected the command to refuse')
}

test('an export of a live WAL database verifies on the copy and counts what the source holds', async () => {
	// Committed after the connection opened, right before the export: the
	// backup API must see the latest committed state, which is exactly what a
	// bare cp of the main file without its WAL would miss.
	live.prepare('insert into users (email) values (?)').run('second@example.dev')

	const dest = join(dir, 'first.sqlite')
	const { stdout } = await run(['export', dest], { AJO_DB: source })

	expect(stdout).toMatch(/^ajo\.admin\.backup\/v1$/m)
	expect(stdout).toMatch(/^integrity\tok$/m)
	expect(stdout).toMatch(/^rows\tusers\t2$/m)
	expect(stdout).toMatch(/^rows\tcredentials\t0$/m)

	// The printed digest is of the artifact itself — what an off-host copy
	// will be compared against.
	const digest = createHash('sha256').update(readFileSync(dest)).digest('hex')
	expect(stdout).toContain(`sha256\t${digest}`)

	// And the copy opens on its own, away from the source's WAL — in DELETE
	// journal mode, because a WAL artifact demands creating -shm beside it
	// just to be read, and a read-only medium refuses that. Found live: the
	// first container drill's verify mount was :ro and the WAL copy died on
	// it.
	const copy = new Database(dest, { readonly: true })
	try {
		expect(copy.pragma('journal_mode', { simple: true })).toBe('delete')
		expect(copy.prepare('select count(*) as total from users').get()).toEqual({ total: 2 })
	} finally {
		copy.close()
	}
})

test('verify recounts an existing copy with the same receipt', async () => {
	const { stdout } = await run(['verify', join(dir, 'first.sqlite')])

	expect(stdout).toMatch(/^command\tverify$/m)
	expect(stdout).toMatch(/^rows\tusers\t2$/m)
})

test('a destination that exists is refused before anything is written', async () => {
	const failure = await refused(run(['export', join(dir, 'first.sqlite')], { AJO_DB: source }))

	expect(failure.stderr).toContain('destination exists')
})

test('an absent source is refused rather than exported empty', async () => {
	const failure = await refused(run(['export', join(dir, 'never.sqlite')], { AJO_DB: join(dir, 'missing.sqlite') }))

	expect(failure.stderr).toContain('no database at')
})

test('a copy with no tables is refused: it would restore nothing', async () => {
	const empty = join(dir, 'empty.sqlite')
	new Database(empty).close()

	const failure = await refused(run(['verify', empty]))

	expect(failure.stderr).toContain('contains no tables')
})

test('a tampered copy dies by its integrity, not by its counts', async () => {
	const dest = join(dir, 'tampered.sqlite')
	await run(['export', dest], { AJO_DB: source })

	// Corrupt the first byte of page 2 — a btree page type no reader accepts.
	// Page 1 is left alone so the file still opens and the verdict comes from
	// integrity_check itself, the check a torn cp would have to survive.
	const bytes = readFileSync(dest)
	bytes[4096] = 0xff
	writeFileSync(dest, bytes)

	const failure = await refused(run(['verify', dest]))

	expect(failure.stderr).toContain('integrity_check')
})

test('a successful export writes the receipt the watchdog reads', async () => {
	const marker = join(dir, 'receipt.tsv')
	await run(['export', join(dir, 'receipted.sqlite')], { AJO_DB: source, AJO_BACKUP_RECEIPT: marker })

	const receipt = readFileSync(marker, 'utf8')
	expect(receipt.startsWith('ajo.backup.receipt/v1\n')).toBe(true)
	expect(receipt).toMatch(/^taken\t[1-9][0-9]*$/m)
	expect(receipt).toMatch(/^sha256\t[0-9a-f]{64}$/m)
})

test('verify never writes a receipt: judging a copy is not taking one', async () => {
	const marker = join(dir, 'verify-receipt.tsv')
	await run(['verify', join(dir, 'receipted.sqlite')], { AJO_BACKUP_RECEIPT: marker })

	expect(() => readFileSync(marker)).toThrow()
})

test('a failed export leaves no receipt behind', async () => {
	const marker = join(dir, 'failed-receipt.tsv')
	await refused(run(['export', join(dir, 'receipted.sqlite')], { AJO_DB: source, AJO_BACKUP_RECEIPT: marker }))

	expect(() => readFileSync(marker)).toThrow()
})
