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

const readers = [
	{ schema: APPS_SCHEMA, parse: parseAppsState, result: 'ready', rows: [] },
	{ schema: PORTS_SCHEMA, parse: parsePortsState, result: 'ready', rows: [] },
	{ schema: CERTS_SCHEMA, parse: parseCertsState, result: 'ready', rows: [] },
	{ schema: PREVIEWS_SCHEMA, parse: parsePreviewsState, result: 'ready', rows: [] },
	{ schema: IMAGES_SCHEMA, parse: parseImagesState, result: 'ready', rows: [] },
	{ schema: USAGE_SCHEMA, parse: parseUsageState, result: 'ready', rows: [] },
	{ schema: SECURITY_SCHEMA, parse: parseSecurityState, result: 'ready', rows: [] },
	{ schema: CONTAIN_SCHEMA, parse: parseContainState, result: 'ok', rows: ['contained\t0'] },
	{ schema: BACKUP_SCHEMA, parse: parseBackupState, result: 'ok', rows: [] },
]

test.each(readers)('$schema accepts one optional final LF without dropping blank rows', ({ schema, parse, result, rows }) => {
	const text = [`schema\t${schema}`, 'generated\t1786200000', `result\t${result}`, 'reason\t', ...rows].join('\n')
	const parsed = parse(text)
	expect(parsed.kind).toBe('ok')
	expect(parse(text + '\n')).toEqual(parsed)
	expect(parse(text + '\n\n')).toEqual({ kind: 'invalid', schema })
	expect(parse(text.replaceAll('\n', '\r\n')).kind).toBe('invalid')
})

test.each(readers)('$schema rejects truncated or untabbed headers', ({ schema, parse, result, rows }) => {
	const lines = [`schema\t${schema}`, 'generated\t1786200000', `result\t${result}`, 'reason\t', ...rows]
	for (let length = 1; length < 4; length++) {
		expect(parse(lines.slice(0, length).join('\n'))).toEqual({ kind: 'invalid', schema })
	}
	for (let index = 1; index < 4; index++) {
		const malformed = [...lines]
		malformed[index] = malformed[index].replace('\t', ' ')
		expect(parse(malformed.join('\n'))).toEqual({ kind: 'invalid', schema })
	}
	expect(parse('schema\tforeign\textra\n')).toEqual({ kind: 'invalid', schema: 'foreign\textra' })
	expect(parse('schema foreign\n')).toEqual({ kind: 'invalid', schema: 'schema foreign' })
})
