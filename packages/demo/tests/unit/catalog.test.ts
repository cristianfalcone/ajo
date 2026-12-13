import { expect, test } from 'vitest'
import { instructions, read } from '../../src/data/catalog'

const open = '```ui'
const close = '```'
const block = (...lines: string[]) => [open, ...lines, close].join('\n')
const json = (value: unknown) => JSON.stringify(value)
const root = { id: 'root', type: 'Card', title: 'Plans', children: ['t'] }
const table = { id: 't', type: 'Table', columns: ['Plan', 'Price'], rows: [['Base', '$10'], ['Pro', '$25']] }
const sample = block(json(root), json(table))

test('plain text is verbatim and inline or indented markers are ordinary text', () => {
	for (const text of ['hello', 'hello\r\n\n', 'before ' + open, ' ' + open, open + ' extra', open + '\t', close]) {
		expect(read(text + '\nend', true)).toEqual({ parts: [{ text: text + '\nend' }], errors: [] })
	}
	expect(read('', true)).toEqual({ parts: [], errors: [] })
	expect(read('  \r\n ', true)).toEqual({ parts: [{ text: '  \r\n ' }], errors: [] })
})

test.each(['\n', '\r\n'])('drops blank lines only on the side of prose facing a block (%j)', eol => {
	const before = ['', 'Here are', '', 'the plans:  '].join(eol)
	const after = ['  Want me to book one?', '', '  '].join(eol)
	const reply = [before, '', '   ', '', open + '   ', json(root), '', json(table), close, ' ', '', '  ', after].join(eol)
	expect(read(reply, true)).toEqual({
		parts: [{ text: before }, { ui: [root, table] }, { text: after }], errors: [],
	})
	const blocks = ['', '  ', sample, '', '   ', '', sample, '  ', ''].join(eol)
	expect(read(blocks, true)).toEqual({ parts: [{ ui: [root, table] }, { ui: [root, table] }], errors: [] })
	expect(read([before, '', '  ', '```u'].join(eol), false)).toEqual({ parts: [{ text: before }], errors: [] })
	expect(read(sample + eol + '  \r', false)).toEqual({ parts: [{ ui: [root, table] }], errors: [] })
})

test('a close with trailing spaces ends the block at EOF or before more prose', () => {
	const reply = sample + '   '
	expect(read(reply, true)).toEqual({ parts: [{ ui: [root, table] }], errors: [] })
	expect(read(reply + '\nNext', false)).toEqual({ parts: [{ ui: [root, table] }, { text: 'Next' }], errors: [] })
})

test('only an unfinished possible opener or an unfinished in-block line is held', () => {
	for (const suffix of ['`', '``', '```', '```u', open, open + '  ', open + '  \r']) {
		expect(read('hello\n' + suffix, false).parts).toEqual([{ text: 'hello' }])
	}
	for (const text of ['h', 'hello\n', 'hello\n```ux', 'hello\n  ', 'hello\n' + open + '\t']) {
		expect(read(text, false).parts).toEqual([{ text }])
	}
	expect(read('```u', true).parts).toEqual([{ text: '```u' }])
	expect(read(open + '\n', false)).toEqual({ parts: [], errors: [] })
	expect(read(open + '\n' + json(root), false).parts).toEqual([])
	expect(read(open + '\n' + json(root) + '\n' + json(table), false)).toEqual({ parts: [{ ui: [root] }], errors: [] })
	// A potential close might still grow into an invalid line.
	expect(read(block(json(root)), false)).toEqual({ parts: [{ ui: [root] }], errors: [] })
	expect(read(block(json(root)), true)).toEqual({ parts: [{ ui: [root], failed: true }], errors: [{ line: 2, reason: 'undefined children' }] })
})

test('EOF commits the last line and fails an open block even if all children arrived', () => {
	const text = open + '\n' + json(root) + '\n' + json(table)
	expect(read(text + '\n', false)).toEqual({ parts: [{ ui: [root, table] }], errors: [] })
	expect(read(text, true)).toEqual({ parts: [{ ui: [root, table], failed: true }], errors: [{ line: 2, reason: 'unclosed block' }] })
	expect(read(open, true)).toEqual({ parts: [{ ui: [], failed: true }], errors: [{ line: 1, reason: 'unclosed block' }] })
	expect(read(block(''), true)).toEqual({ parts: [{ ui: [], failed: true }], errors: [{ line: 2, reason: 'missing root' }] })
})

test.each([
	['bad JSON', '{', 'invalid JSON'],
	['non-object', 'null', 'expected an object'],
	['array', '[]', 'expected an object'],
	['unknown type', '{"id":"t","type":"Link"}', 'unknown or missing type'],
	['missing type', '{"id":"t"}', 'unknown or missing type'],
	['inherited property name', '{"id":"t","type":"constructor"}', 'unknown or missing type'],
	['close with trailing tab', close + '\t', 'invalid JSON'],
])('%s stops this block at the first bad line and resumes prose at its close', (_, bad, reason) => {
	const text = block(json(root), '', bad, json(table)) + '\nNext\n' + sample
	expect(read(text, true)).toEqual({
		parts: [{ ui: [root], failed: true }, { text: 'Next' }, { ui: [root, table] }],
		errors: [{ line: 3, reason }],
	})
})

const card = (id: string, ...children: string[]) => ({ type: 'Card', id, children })
test.each([
	{ before: [], bad: card('root', 'root'), reason: 'child ID is not new' },
	{ before: [], bad: card('root', 'a', 'a'), reason: 'child ID is not new' },
	{ before: [card('root')], bad: card('a'), reason: 'parent did not name this piece' },
	{ before: [card('root', 'a')], bad: card('a', 'root'), reason: 'child ID is not new' },
	{ before: [card('root', 'a', 'b')], bad: card('a', 'b'), reason: 'child ID is not new' },
	{ before: [card('root', 'a', 'b'), card('a')], bad: card('b', 'a'), reason: 'child ID is not new' },
	{ before: [card('root', 'a'), card('a')], bad: card('a'), reason: 'piece already defined' },
])('rejects $reason at the offending piece ($before, $bad)', ({ before, bad, reason }) => {
	expect(read(block(...before.map(json), json(bad)), true)).toEqual({
		parts: [{ ui: before, failed: true }], errors: [{ line: before.length + 1, reason }],
	})
})

test('allows six levels and keeps them when the seventh piece fails', () => {
	const chain = (length: number) => Array.from({ length }, (_, i) =>
		i + 1 === length ? card(String(i)) : card(String(i), String(i + 1)))
	const six = chain(6)
	expect(read(block(...six.map(json)), true)).toEqual({ parts: [{ ui: six }], errors: [] })
	const seven = chain(7)
	expect(read(block(...seven.map(json)), true)).toEqual({
		parts: [{ ui: seven.slice(0, 6), failed: true }], errors: [{ line: 7, reason: 'more than 6 levels' }],
	})
})

test('allows 64 connected pieces and rejects a 65th even when the parent named it', () => {
	const wide = (length: number) => Array.from({ length }, (_, i) => {
		const children = Array.from({ length: 16 }, (_, j) => 16 * i + j + 1).filter(n => n < length)
		return card(String(i), ...children.map(String))
	})
	const full = wide(64)
	expect(read(block(...full.map(json)), true)).toEqual({ parts: [{ ui: full }], errors: [] })
	const overflow = wide(65)
	expect(read(block(...overflow.map(json)), true)).toEqual({
		parts: [{ ui: overflow.slice(0, 64), failed: true }], errors: [{ line: 65, reason: 'more than 64 pieces' }],
	})
})

const ids = Array.from({ length: 16 }, (_, i) => String(i))
const label = 'a'.repeat(200)
const short = 'S'.repeat(32)
const text = 'b'.repeat(2000)
const columns = Array<string>(8).fill(label)
const list = Array<string>(30).fill(label)
const name = 'a' + '_09'.repeat(10) + 'z'
const tones = ['info', 'success', 'warning', 'danger']
const button = { id: 'b', type: 'Button', label }
const input = { id: 'i', type: 'Input', name, label }
const select = { id: 's', type: 'Select', name, label, options: ['A'] }
const checkbox = { id: 'c', type: 'Checkbox', name, label }
const invalidLines = [' Skip ', ' Skip', 'Skip ', '   ', '\t\u00a0', 'Book\nPlan: Pro', 'Book\r', 'A\r\nB', 'A\u2028B', 'A\u2029B']
test.each([
	{ type: 'Card' },
	{ type: 'Card', children: [] },
	{ type: 'Card', title: label, description: text, children: ids },
	...tones.map(tone => ({ type: 'Card', badge: short, tone })),
	{ type: 'Section', title: label, children: ['0'] }, { type: 'Section', title: 'Steps', children: ids },
	{ type: 'Grid', columns: 2, children: ['0'] }, { type: 'Grid', columns: 3, children: ids }, { type: 'Grid', columns: 4, children: ids },
	{ type: 'Metric', label: short, value: short },
	...tones.map(tone => ({ type: 'Metric', label: 'Sales', value: '$5,144', detail: short, tone })),
	{ type: 'Progress', label, value: 0 }, { type: 'Progress', label: 'Design', value: 100, detail: label, tone: 'success' },
	{ type: 'Chart', label: short, labels: ['Mon', 'Tue'], values: [0, 1e12] },
	{ type: 'Chart', label: 'Sales', labels: Array(12).fill(short), values: Array(12).fill(1.5) },
	{ type: 'Callout', text }, { type: 'Callout', text: 'Bring ID', title: short, tone: 'warning' },
	{ type: 'Text', text }, { type: 'Text', tone: 'muted', text }, { type: 'Text', tone: 'default', text },
	{ type: 'List', items: ['X'] }, { type: 'List', items: list, ordered: true }, { type: 'List', items: list, ordered: false },
	{ type: 'Table', columns: ['X'], rows: [] },
	{ type: 'Table', columns, rows: [columns] },
	{ type: 'Table', columns: ['X'], rows: Array(50).fill([label]) },
	{ type: 'Table', columns: ['X'], rows: [], tones: [] },
	{ type: 'Table', columns: ['X'], rows: tones.map(tone => [tone]), tones },
	button, { ...button, variant: 'default', label: 'Book now' }, { ...button, variant: 'outline', label: 'Skip' },
	input, { ...input, kind: 'text' }, { ...input, kind: 'email', placeholder: label }, { ...input, kind: 'tel' }, { ...input, kind: 'number' },
	select, { ...select, options: Array(20).fill(label), placeholder: label }, { ...select, label: 'Your plan', options: ['Pro plan'] },
	checkbox,
])('accepts $type with its optional fields and inclusive limits', props => {
	const piece = { id: 'a-'.repeat(16), ...props }
	const leaves = 'children' in props && props.children ? props.children.map(id => ({ id, type: 'Text', text: 'x' })) : []
	const ui = [piece, ...leaves]
	expect(read(block(...ui.map(json)), true)).toEqual({ parts: [{ ui }], errors: [] })
})

// Change one property of an otherwise valid root. Missing properties are omitted by JSON.stringify.
const paragraph = { id: 'r', type: 'Text', text: 'X' }
const section = { id: 'r', type: 'Section', title: 'X', children: ['a'] }
const grid = { id: 'r', type: 'Grid', columns: 2, children: ['a'] }
const metric = { id: 'r', type: 'Metric', label: 'Sales', value: '$5' }
const progress = { id: 'r', type: 'Progress', label: 'Design', value: 50 }
const chart = { id: 'r', type: 'Chart', label: 'Sales', labels: ['Mon', 'Tue'], values: [1, 2] }
const callout = { id: 'r', type: 'Callout', text: 'X' }
const items = { id: 'r', type: 'List', items: ['X'] }
const shortLines = ['S'.repeat(33), ' A', 'A ', 'A\nB', '']
type Case = [{ type: string }, string, unknown[], string?]
const cases: Case[] = [
	[paragraph, 'id', [undefined, false, '', 'x'.repeat(33), 'A', 'a_b', 'a\n', 'a:actions']],
	[paragraph, 'type', [undefined, false, '', 'text', 'Stack', 'Heading', 'Separator'], 'unknown or missing type'],
	[root, 'title', [false, '', label + 'x']],
	[root, 'description', [true, '', text + 'x']],
	[root, 'badge', [false, ...shortLines]],
	[root, 'children', [null, {}, [...ids, 'x'], ['A'], [false]]],
	...[root, metric, progress, callout].map((base): Case => [base, 'tone', [null, 'neutral', 'red', ''], `invalid ${base.type}.tone (picklist)`]),
	[section, 'title', [undefined, '', label + 'x']],
	[section, 'children', [undefined, [], [...ids, 'x'], ['A']]],
	[grid, 'columns', [1, 5, '2', null], 'invalid Grid.columns (picklist)'],
	[grid, 'children', [undefined, [], [...ids, 'x']]],
	[metric, 'label', [undefined, ...shortLines]],
	[metric, 'value', [undefined, 5, ...shortLines]],
	[metric, 'detail', shortLines],
	[progress, 'label', [undefined, '', label + 'x']],
	[progress, 'value', [-1, 101, 1.5, '50', null], 'invalid Progress.value (picklist)'],
	[progress, 'detail', ['', label + 'x']],
	[chart, 'label', [undefined, ...shortLines]],
	[chart, 'labels', [undefined, ['Mon'], Array(13).fill('Mon'), ['Mon', 'S'.repeat(33)], ['Mon', 'A\nB']]],
	[chart, 'values', [[-1, 2]], 'invalid Chart.values (min_value)'],
	[chart, 'values', [['1', 2], [null, 2]], 'invalid Chart.values (number)'],
	[chart, 'values', [Array(13).fill(1)], 'invalid Chart.values (max_length)'],
	[callout, 'text', [undefined, '', text + 'x']],
	[callout, 'title', shortLines],
	[paragraph, 'text', [undefined, '', 7, text + 'x']],
	[paragraph, 'tone', [null, false, 'bright'], 'invalid Text.tone (picklist)'],
	[items, 'items', [undefined, null, 'item', [], [...list, 'x'], [''], [4], [label + 'x']]],
	[items, 'ordered', [1, 'true', null], 'invalid List.ordered (boolean)'],
	[table, 'columns', [undefined, null, 'Plan', [], [...columns, 'x'], [''], [3], [label + 'x']]],
	[table, 'rows', [undefined, null, {}, Array(51).fill(['a', 'b']), [1],
		[['a', '']], [[1, 'a']], [[label + 'x', 'a']]]],
	[table, 'tones', [null, 'danger', [null, 'info'], ['info', 'neutral'], ['info', ''], Array(51).fill('info')]],
	[button, 'variant', ['link', '', null], 'invalid Button.variant (picklist)'],
	[input, 'kind', ['date', '', null], 'invalid Input.kind (picklist)'],
	[input, 'placeholder', [false], 'invalid Input.placeholder (string)'],
	[input, 'placeholder', [''], 'invalid Input.placeholder (min_length)'],
	[input, 'placeholder', [label + 'x'], 'invalid Input.placeholder (max_length)'],
	[select, 'options', [undefined], 'invalid Select.options (strict_object)'],
	[select, 'options', [null, 'one'], 'invalid Select.options (array)'],
	[select, 'options', [[1]], 'invalid Select.options (string)'],
	[select, 'options', [[], ['']], 'invalid Select.options (min_length)'],
	[select, 'options', [Array(21).fill('x'), [label + 'x']], 'invalid Select.options (max_length)'],
	[select, 'options', invalidLines.map(value => ['Base', value]), 'invalid Select.options (regex)'],
	[select, 'placeholder', [false, '', label + 'x']],
]
for (const [base, key, values, reason] of cases) {
	test(`rejects ${reason ?? `invalid ${base.type}.${key}`} before accepting the piece`, () => {
		const expected = reason ?? expect.stringMatching(new RegExp(`^invalid ${base.type}\\.${key} \\(`))
		for (const value of values) {
			const input = { ...base, [key]: value }
			const result = read(block(json(input)), true)
			expect(result.parts).toEqual([{ ui: [], failed: true }])
			expect(result.errors).toEqual([{ line: 1, reason: expected }])
		}
	})
}

test.each([button, input, select, checkbox])('$type requires a label, and every field requires a name', base => {
	const bad: [string, unknown, string][] = [
		['label', undefined, 'strict_object'], ['label', null, 'string'],
		['label', '', 'min_length'], ['label', label + 'x', 'max_length'],
	]
	for (const value of invalidLines) bad.push(['label', value, 'regex'])
	if ('name' in base) {
		bad.push(['name', undefined, 'strict_object'], ['name', 1, 'string'])
		for (const value of ['', '0x', '_x', 'X', 'a-b', 'a\n', name + 'x']) bad.push(['name', value, 'regex'])
	}
	for (const [key, value, reason] of bad) {
		expect(read(block(json({ ...base, [key]: value })), true)).toEqual({
			parts: [{ ui: [], failed: true }], errors: [{ line: 1, reason: `invalid ${base.type}.${key} (${reason})` }],
		})
	}
})

test.each([input, select, checkbox])('$type cannot reuse a field name within its block', field => {
	const parent = card('root', 'i', 'later')
	const bad = { ...field, id: 'later' }
	const reply = block(json(parent), json(input), json(bad)) + '\n' + block(json(field))
	expect(read(reply, true)).toEqual({
		parts: [{ ui: [parent, input], failed: true }, { ui: [field] }],
		errors: [{ line: 3, reason: 'field name is not unique' }],
	})
})

test.each([0, 1, 3])('rejects a row with %i cells under two columns', width => {
	const piece = { ...table, rows: [Array(width).fill('x')] }
	expect(read(block(json(piece)), true)).toEqual({
		parts: [{ ui: [], failed: true }], errors: [{ line: 1, reason: 'row width differs from column count' }],
	})
})

test('rejects Table tones that are not one per row', () => {
	for (const tones of [[], ['info'], ['info', 'danger', 'warning']]) {
		expect(read(block(json({ ...table, tones })), true)).toEqual({
			parts: [{ ui: [], failed: true }], errors: [{ line: 1, reason: 'tone count differs from row count' }],
		})
	}
})

test.each([
	['a value per label', '{"id":"r","type":"Chart","label":"Sales","labels":["Mon","Tue","Wed"],"values":[1,2]}', 'value count differs from label count'],
	['finite values up to 1e12', '{"id":"r","type":"Chart","label":"Sales","labels":["Mon","Tue"],"values":[1e13,1]}', 'invalid Chart.values (max_value)'],
	['finite values up to 1e12', '{"id":"r","type":"Chart","label":"Sales","labels":["Mon","Tue"],"values":[1,1e400]}', 'invalid Chart.values (max_value)'],
])('a Chart needs %s', (_, line, reason) => {
	expect(read(block(line), true)).toEqual({ parts: [{ ui: [], failed: true }], errors: [{ line: 1, reason }] })
})

test('every type has exact keys, and only containers may name children', () => {
	for (const piece of [root, section, grid, metric, progress, chart, callout, paragraph, items, table, button, input, select, checkbox]) {
		for (const key of ['class', '__proto__', 'constructor', ...('children' in piece ? [] : ['children'])]) {
			expect(read(block(json({ ...piece, [key]: [] })), true)).toEqual({
				parts: [{ ui: [], failed: true }], errors: [{ line: 1, reason: 'unexpected property' }],
			})
		}
	}
})

test('the instructions describe each type once and use no dash or arrow glyphs', () => {
	const types = ['Card', 'Section', 'Grid', 'Metric', 'Progress', 'Chart', 'Callout', 'Text', 'List', 'Table', 'Button', 'Input', 'Select', 'Checkbox']
	for (const type of types) expect(instructions.match(new RegExp(`^${type}: `, 'gm'))).toHaveLength(1)
	for (const type of ['Stack', 'Heading', 'Separator']) expect(instructions).not.toContain(type)
	expect(instructions).not.toMatch(/[\u2013\u2014\u2190-\u21ff]/)
})
