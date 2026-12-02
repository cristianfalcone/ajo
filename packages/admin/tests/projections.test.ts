// The header, result, reason and degraded-row rules every tabular projection
// shares, checked once per schema. Row grammars live in each schema's own file.

import { expect, test } from 'vitest'
import { parseAppsState, APPS_SCHEMA } from '../src/apps'
import { parsePortsState, PORTS_SCHEMA } from '../src/ports'
import { parseCertsState, CERTS_SCHEMA } from '../src/certs'
import { parsePreviewsState, PREVIEWS_SCHEMA } from '../src/previews'
import { parseImagesState, IMAGES_SCHEMA } from '../src/images'
import { parseUsageState, USAGE_SCHEMA } from '../src/usage'
import { parseSecurityState, SECURITY_SCHEMA } from '../src/security'
import { parseContainState, CONTAIN_SCHEMA } from '../src/contain'
import { parseBackupState, BACKUP_SCHEMA } from '../src/backup'
import { parseDomainsState, DOMAINS_SCHEMA } from '../src/domains'

type Reader = {
	schema: string
	parse: (text: string) => { kind: string }
	/** Healthy result, then the unhealthy one when the schema has one. */
	results: [string, string?]
	/** Whether the unhealthy reason is a closed token grammar. */
	token?: boolean
	/** Whether an unhealthy file must list no rows. */
	empty?: boolean
	/** The rows every file carries, and one more valid row when the schema has one. */
	rows: string[]
	row?: string
}

const readers: Reader[] = [
	{ schema: APPS_SCHEMA, parse: parseAppsState, results: ['ready', 'degraded'], empty: true, rows: [], row: 'app\tdemo\tlocalhost/demo:v1\trunning\tcreated\tUp\t1\t2' },
	{ schema: PORTS_SCHEMA, parse: parsePortsState, results: ['ready', 'degraded'], empty: true, rows: [], row: 'port\tdemo\t8081' },
	{ schema: CERTS_SCHEMA, parse: parseCertsState, results: ['ready', 'degraded'], rows: [], row: 'cert\tdemo.example.test\tfailed\tacme_status_1' },
	{ schema: PREVIEWS_SCHEMA, parse: parsePreviewsState, results: ['ready', 'degraded'], rows: [], row: 'preview\tabc.demo\t1\t2' },
	{ schema: IMAGES_SCHEMA, parse: parseImagesState, results: ['ready', 'degraded'], empty: true, rows: [], row: 'dangling\tccc333\t2026-08-18\t5 MB' },
	{ schema: USAGE_SCHEMA, parse: parseUsageState, results: ['ready', 'degraded'], empty: true, rows: [], row: 'data\tdemo\t.\t1\t1\t1\tcomplete' },
	{ schema: SECURITY_SCHEMA, parse: parseSecurityState, results: ['ready', 'degraded'], token: true, empty: true, rows: [], row: 'finding\tmusl\t1.2.5-r0\t1.2.5-r1\tCVE-2025-1' },
	{ schema: CONTAIN_SCHEMA, parse: parseContainState, results: ['ok', 'failed'], token: true, rows: ['contained\t0'] },
	{ schema: BACKUP_SCHEMA, parse: parseBackupState, results: ['ok', 'failed'], token: true, rows: [], row: 'backup\tdemo\t1\t0\t-\tfailed' },
	{ schema: DOMAINS_SCHEMA, parse: parseDomainsState, results: ['ready'], rows: [], row: 'domain\tblog\tblog.example.test\tfalse\ttxt_required' },
]
const unhealthy = readers.filter(reader => reader.results[1] !== undefined)

const file = ({ schema, rows }: Reader, result: string, reason = '', extra: string[] = []) =>
	[`schema\t${schema}`, 'generated\t1786200000', `result\t${result}`, `reason\t${reason}`, ...rows, ...extra].join('\n')

test.each(readers)('$schema accepts one optional final LF without dropping blank rows', reader => {
	const { schema, parse, results } = reader
	const text = file(reader, results[0])
	const parsed = parse(text)
	expect(parsed.kind).toBe('ok')
	expect(parse(text + '\n')).toEqual(parsed)
	expect(parse(text + '\n\n')).toEqual({ kind: 'invalid', schema })
	expect(parse(text.replaceAll('\n', '\r\n')).kind).toBe('invalid')
})

test.each(readers)('$schema rejects truncated, untabbed, reordered or foreign headers', reader => {
	const { schema, parse, results } = reader
	const lines = file(reader, results[0]).split('\n')
	for (let length = 0; length < 4; length++) {
		expect(parse(lines.slice(0, length).join('\n')).kind).toBe('invalid')
	}
	for (let index = 1; index < 4; index++) {
		const malformed = [...lines]
		malformed[index] = malformed[index].replace('\t', ' ')
		expect(parse(malformed.join('\n'))).toEqual({ kind: 'invalid', schema })
	}
	expect(parse([lines[0], lines[2], lines[1], ...lines.slice(3)].join('\n'))).toEqual({ kind: 'invalid', schema })
	expect(parse('schema\tforeign\textra\n')).toEqual({ kind: 'invalid', schema: 'foreign\textra' })
	expect(parse('schema foreign\n')).toEqual({ kind: 'invalid', schema: 'schema foreign' })
})

// Number('') is 0 and Number('012') is 12: neither may become a timestamp.
test.each(readers)('$schema takes generated only as a positive integer', reader => {
	for (const generated of ['', '0', '012', 'now', '-5']) {
		expect(reader.parse(file(reader, reader.results[0]).replace('1786200000', generated)).kind, generated).toBe('invalid')
	}
})

test.each(readers)('$schema has a closed result vocabulary, and the healthy result carries no reason', reader => {
	const { parse, results: [healthy] } = reader
	expect(parse(file(reader, 'unknown', 'why')).kind).toBe('invalid')
	expect(parse(file(reader, healthy, 'leftover')).kind).toBe('invalid')
})

test.each(unhealthy)('$schema requires a reason on its unhealthy result', reader => {
	const { parse, results: [, failed = ''], token } = reader
	expect(parse(file(reader, failed)).kind).toBe('invalid')
	expect(parse(file(reader, failed, 'writer_unavailable')).kind).toBe('ok')
	expect(parse(file(reader, failed, 'two words')).kind).toBe(token ? 'invalid' : 'ok')
})

test.each(unhealthy.filter(reader => reader.row))('$schema lists rows on its unhealthy result only where the writer can know them', reader => {
	const { parse, results: [, failed = ''], empty, row = '' } = reader
	expect(parse(file(reader, failed, 'writer_unavailable', [row])).kind).toBe(empty ? 'invalid' : 'ok')
})

test.each(readers)('$schema rejects the whole file for an unknown row tag or a row of the wrong width', reader => {
	const { parse, results: [healthy], row } = reader
	expect(parse(file(reader, healthy, '', ['bogus\tvalue'])).kind).toBe('invalid')
	if (!row) return
	expect(parse(file(reader, healthy, '', [row])).kind).toBe('ok')
	expect(parse(file(reader, healthy, '', [`${row}\textra`])).kind).toBe('invalid')
	expect(parse(file(reader, healthy, '', [row.slice(0, row.lastIndexOf('\t'))])).kind).toBe('invalid')
})
