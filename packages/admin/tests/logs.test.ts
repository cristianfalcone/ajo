// The k8s-file window parser: fail-closed on the envelope, never on the
// App's text — output that is not conmon's format is shown verbatim, not
// dropped and not attributed to a stream it never named.

import { expect, test } from 'vitest'
import { matchLines, parseLogWindow } from '../src/logs'

const line = (n: number, stream = 'stdout', mark = 'F') =>
	`2026-08-03T10:31:1${n % 10}.000000000+00:00 ${stream} ${mark} line ${n}`

test('a full window parses envelope fields to the letter', () => {
	const view = parseLogWindow(`${line(1)}\n${line(2, 'stderr')}\n`, 2048, true)

	expect(view.kind).toBe('ok')
	if (view.kind !== 'ok') return
	expect(view.lines).toHaveLength(2)
	expect(view.lines[0]).toMatchObject({ stream: 'stdout', partial: false, text: 'line 1' })
	expect(view.lines[1]).toMatchObject({ stream: 'stderr', text: 'line 2' })
	expect(view.lines[0].time).toContain('2026-08-03T')
	expect(view.bytes).toBe(2048)
	expect(view.clipped).toBe(false)
})

test('a mid-file window drops its torn first line and says it clipped', () => {
	const torn = 'T10:31:15.0+00:00 stdout F torn tail of an older write'
	const view = parseLogWindow(`${torn}\n${line(1)}\n`, 4096, false)

	expect(view.kind).toBe('ok')
	if (view.kind !== 'ok') return
	expect(view.clipped).toBe(true)
	expect(view.lines).toHaveLength(1)
	expect(view.lines[0].text).toBe('line 1')
})

test('a partial chunk is marked, never merged or hidden', () => {
	const view = parseLogWindow(`${line(1, 'stdout', 'P')}\n`, 128, true)

	expect(view.kind).toBe('ok')
	if (view.kind !== 'ok') return
	expect(view.lines[0].partial).toBe(true)
	expect(view.lines[0].text).toBe('line 1')
})

test('text outside the envelope is shown verbatim with no fabricated provenance', () => {
	const view = parseLogWindow('not an envelope at all\n', 64, true)

	expect(view.kind).toBe('ok')
	if (view.kind !== 'ok') return
	expect(view.lines[0].text).toBe('not an envelope at all')
	expect(view.lines[0].time).toBe('')
})

test('the line cap drops from the top and reports both the count and the clip', () => {
	const many = Array.from({ length: 510 }, (_, i) => line(i)).join('\n')
	const view = parseLogWindow(`${many}\n`, 65536, true)

	expect(view.kind).toBe('ok')
	if (view.kind !== 'ok') return
	expect(view.lines).toHaveLength(500)
	expect(view.dropped).toBe(10)
	expect(view.clipped).toBe(true)
	expect(view.lines[0].text).toBe('line 10')
	expect(view.lines[499].text).toBe('line 509')
})

test('search filters the view case-insensitively and an empty query is the whole view', () => {
	const view = parseLogWindow(
		'2026-08-03T10:31:15.0+00:00 stdout F GET /healthz 200\n2026-08-03T10:31:16.0+00:00 stderr F Slow LOADER warning\n',
		256, true,
	)
	if (view.kind !== 'ok') throw new Error('fixture failed to parse')

	expect(matchLines(view.lines, 'loader')).toHaveLength(1)
	expect(matchLines(view.lines, 'loader')[0].stream).toBe('stderr')
	expect(matchLines(view.lines, '')).toHaveLength(2)
	expect(matchLines(view.lines, '   ')).toHaveLength(2)
	expect(matchLines(view.lines, 'nothing-like-this')).toHaveLength(0)
	// The envelope is not the App's text: a query matching only timestamps
	// or stream names finds nothing.
	expect(matchLines(view.lines, 'stderr')).toHaveLength(0)
	expect(matchLines(view.lines, '2026-08-03')).toHaveLength(0)
})

test('a torn last line stays visible: it is the newest output there is', () => {
	const view = parseLogWindow(`${line(1)}\n2026-08-03T10:31:16.0+00:00 stdout F half a wri`, 512, true)

	expect(view.kind).toBe('ok')
	if (view.kind !== 'ok') return
	expect(view.lines).toHaveLength(2)
	expect(view.lines[1].text).toBe('half a wri')
})
