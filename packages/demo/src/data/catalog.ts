import {
	array, boolean, literal, maxLength, minLength, minValue, number, optional, picklist, pipe, regex,
	safeParse, strictObject, string, type InferOutput,
} from 'ajo-kit/validate'

const id = pipe(string(), regex(/^[a-z0-9-]{1,32}$/))
const name = pipe(string(), regex(/^[a-z][a-z0-9_]{0,31}$/))
const label = pipe(string(), minLength(1), maxLength(200))
const caption = pipe(label, regex(/^\S(?:.*\S)?$/))
const short = pipe(caption, maxLength(32))
const text = pipe(string(), minLength(1), maxLength(2000))
const children = pipe(array(id), maxLength(16))
const tone = picklist(['info', 'success', 'warning', 'danger'])
// A closed list keeps 0 to 100 exact: ajo-kit/validate has no maxValue.
const percent = picklist(Array.from({ length: 101 }, (_, i) => i))

const catalog = [
	{
		schema: strictObject({ id, type: literal('Card'), title: optional(label), description: optional(text), badge: optional(short), tone: optional(tone), children: optional(children) }),
		props: 'title?: label, description?: text, badge?: short, tone?: tone (colors the badge), children?: 0-16 IDs. A Card below the root is a tile.',
	},
	{
		schema: strictObject({ id, type: literal('Section'), title: label, children: pipe(children, minLength(1)) }),
		props: 'title: label, children: 1-16 IDs.',
	},
	{
		schema: strictObject({ id, type: literal('Grid'), columns: picklist([2, 3, 4]), children: pipe(children, minLength(1)) }),
		props: 'columns: 2, 3 or 4, children: 1-16 IDs.',
	},
	{
		schema: strictObject({ id, type: literal('Metric'), label: short, value: short, detail: optional(short), tone: optional(tone) }),
		props: 'label: short, value: short (a number and its unit), detail?: short, tone?: tone (marks the detail).',
	},
	{
		schema: strictObject({ id, type: literal('Progress'), label, value: percent, detail: optional(label), tone: optional(tone) }),
		props: 'label: label, value: integer 0-100, detail?: label, tone?: tone.',
	},
	{
		schema: strictObject({
			id, type: literal('Chart'), label: short,
			labels: pipe(array(short), minLength(2), maxLength(12)), values: pipe(array(pipe(number(), minValue(0))), maxLength(12)),
		}),
		props: 'label: short, labels: 2-12 shorts, values: one number from 0 to 1e12 per label. Draws bars.',
	},
	{
		schema: strictObject({ id, type: literal('Callout'), text, title: optional(short), tone: optional(tone) }),
		props: 'text: text, title?: short, tone?: tone (default "info").',
	},
	{
		schema: strictObject({ id, type: literal('Text'), text, tone: optional(picklist(['default', 'muted'])) }),
		props: 'text: text, tone?: "default" or "muted".',
	},
	{
		schema: strictObject({ id, type: literal('List'), items: pipe(array(label), minLength(1), maxLength(30)), ordered: optional(boolean()) }),
		props: 'items: 1-30 labels, ordered?: boolean.',
	},
	{
		schema: strictObject({
			id, type: literal('Table'), columns: pipe(array(label), minLength(1), maxLength(8)), rows: pipe(array(array(label)), maxLength(50)),
			tones: optional(pipe(array(tone), maxLength(50))),
		}),
		props: 'columns: 1-8 labels, rows: 0-50 arrays of labels, one cell per column, tones?: one tone per row (marks its status).',
	},
	{
		schema: strictObject({ id, type: literal('Button'), label: caption, variant: optional(picklist(['default', 'outline'])) }),
		props: 'label: label, variant?: "default" or "outline". Adjacent buttons share a row.',
	},
	{
		schema: strictObject({ id, type: literal('Input'), name, label: caption, kind: optional(picklist(['text', 'email', 'tel', 'number'])), placeholder: optional(label) }),
		props: 'name, label: label, kind?: "text" (default), "email", "tel" or "number", placeholder?: label.',
	},
	{
		schema: strictObject({ id, type: literal('Select'), name, label: caption, options: pipe(array(caption), minLength(1), maxLength(20)), placeholder: optional(label) }),
		props: 'name, label: label, options: 1-20 labels, placeholder?: label.',
	},
	{ schema: strictObject({ id, type: literal('Checkbox'), name, label: caption }), props: 'name, label: label.' },
]

export type Element = InferOutput<typeof catalog[number]['schema']>
type Block = { ui: Element[]; failed?: true }
export type Part = { text: string } | Block

const open = '```ui'
const close = '```'
export const instructions = [
	'Use plain text for simple answers. Use a UI block to present information, offer choices or ask for details.',
	`Open with ${open} alone on a line and close with ${close} alone on a line. Inside, write one JSON object per line, with no prose.`,
	'Each object needs an id matching ^[a-z0-9-]{1,32}$ and a type. Use only the types and properties below. A ? marks an optional property.',
	'The first object is the root. Define each later object once, after its parent lists its id in children. Each child ID must be new, even within one list. Define all named children before closing. Maximum 64 objects per block.',
	'With the root at level 1, no object may be deeper than level 6.',
	'Each field name must match ^[a-z][a-z0-9_]{0,31}$ and be unique within its block.',
	'Labels and text are nonempty strings. Labels have at most 200 characters, shorts 32 and text 2000.',
	'Shorts, button and field labels and select options must be single lines with no leading or trailing whitespace.',
	'A tone is "info", "success" (good, done), "warning" (at risk) or "danger" (bad, blocked).',
	...catalog.map(({ schema, props }) => `${schema.entries.type.literal}: ${props}`),
	'Pressing a button sends its label as the next user message, followed by one "label: value" line per filled field in block order (checkboxes always send yes or no).',
	'Use fields only with a button in the same block.',
	'Design: make the root a Card whose title names the answer. Lead with what matters most and never show the same data twice.',
	'Pick by content: 2-4 key numbers as Metrics in a Grid, a series as a Chart, exact records as a Table, completion as Progress, steps as an ordered List, one tip or warning as a Callout.',
	'Split a long answer into Sections. Compare 2-4 options as tiles with the same parts in a Grid; give only the one you recommend a badge.',
	'Use tone only where color carries meaning. Tables: 2-5 short columns, bare numbers.',
	'Put 2 or more short fields in a Grid of 2. End with Buttons for the likely next steps: one default for the main one, the rest outline.',
	"Write every label in the user's language.",
	'Example:', open,
	'{"id":"week","type":"Card","title":"Week in sales","children":["kpis","days"]}',
	'{"id":"kpis","type":"Grid","columns":2,"children":["sales","orders"]}',
	'{"id":"sales","type":"Metric","label":"Sales","value":"$5,144","detail":"8% over last week","tone":"success"}',
	'{"id":"orders","type":"Metric","label":"Orders","value":"1,239"}',
	'{"id":"days","type":"Section","title":"Sales by day","children":["chart"]}',
	'{"id":"chart","type":"Chart","label":"Sales","labels":["Mon","Tue","Wed"],"values":[568,624,596]}',
	close,
].join('\n')

type Tree = Block & { named: Set<string>; missing: Map<string, number> }

function add(tree: Tree, line: string) {
	if (tree.ui.length === 64) return 'more than 64 pieces'
	let value
	try { value = JSON.parse(line) } catch { return 'invalid JSON' }
	if (!value || typeof value !== 'object' || Array.isArray(value)) return 'expected an object'
	const entry = catalog.find(({ schema }) => schema.entries.type.literal === value.type)
	if (!entry) return 'unknown or missing type'
	const result = safeParse(entry.schema, value, { abortEarly: true })
	if (!result.success) {
		const issue = result.issues[0]
		const key = issue.path?.[0]?.key
		// Only names from our schema can appear in diagnostics.
		if (typeof key !== 'string' || !Object.hasOwn(entry.schema.entries, key)) return 'unexpected property'
		return `invalid ${entry.schema.entries.type.literal}.${key} (${issue.type})`
	}
	const piece = result.output
	if (piece.type === 'Table' && piece.rows.some(row => row.length !== piece.columns.length))
		return 'row width differs from column count'
	if (piece.type === 'Table' && piece.tones && piece.tones.length !== piece.rows.length) return 'tone count differs from row count'
	if (piece.type === 'Chart' && piece.values.length !== piece.labels.length) return 'value count differs from label count'
	// JSON.parse turns 1e400 into Infinity, which number() accepts.
	if (piece.type === 'Chart' && piece.values.some(value => value > 1e12)) return 'invalid Chart.values (max_value)'
	const depth = tree.missing.get(piece.id) ?? 1
	if (tree.ui.length && !tree.missing.delete(piece.id))
		return tree.named.has(piece.id) ? 'piece already defined' : 'parent did not name this piece'
	if (depth > 6) return 'more than 6 levels'
	if ('name' in piece && tree.ui.some(other => 'name' in other && other.name === piece.name))
		return 'field name is not unique'
	tree.named.add(piece.id)
	if ('children' in piece) for (const child of piece.children ?? []) {
		if (tree.named.has(child)) return 'child ID is not new'
		tree.named.add(child)
		tree.missing.set(child, depth + 1)
	}
	tree.ui.push(piece)
}

/** Reads the display parts and block errors from a whole reply snapshot. */
export function read(text: string, done: boolean) {
	const parts: Part[] = []
	const errors: { line: number; reason: string }[] = []
	let tree: Tree | undefined
	let start = 0
	let proseEnd = 0
	let line = 0
	const fail = (block: Tree, reason: string) => {
		block.failed = true
		errors.push({ line, reason })
	}
	const finish = ({ ui, failed }: Tree) => {
		if (failed) parts.push({ ui, failed })
		else if (ui.length) parts.push({ ui })
	}
	for (let pos = 0; pos < text.length;) {
		const lf = text.indexOf('\n', pos)
		const end = lf < 0 ? text.length : lf
		const row = text.slice(pos, lf >= 0 && text[end - 1] === '\r' ? end - 1 : end)
		const partial = lf < 0 && !done
		if (tree) {
			line++
			if (partial) break
			if (/^``` *$/.test(row)) {
				if (!tree.failed && !tree.ui.length) fail(tree, 'missing root')
				else if (!tree.failed && tree.missing.size) fail(tree, 'undefined children')
				finish(tree)
				tree = undefined
				start = end + 1
			} else if (!tree.failed && row.trim()) {
				const reason = add(tree, row)
				if (reason) fail(tree, reason)
			}
		} else if (/^```ui *$/.test(row) || (partial && (open.startsWith(row) || /^```ui *\r$/.test(row)))) {
			if (proseEnd > start) parts.push({ text: text.slice(start, proseEnd) })
			start = text.length
			if (partial) break
			tree = { ui: [], named: new Set(), missing: new Map() }
			line = 0
		} else if (/^ *$/.test(row) || (partial && /^ *\r$/.test(row))) {
			// Skip leading blank lines only when this text follows a block.
			if (start > 0 && start === pos) start = end + 1
		} else {
			proseEnd = pos + row.length
		}
		pos = end + 1
	}
	if (tree) {
		if (done && !tree.failed) {
			if (!line || text.endsWith('\n')) line++
			fail(tree, 'unclosed block')
		}
		finish(tree)
	} else if (start < text.length) parts.push({ text: text.slice(start) })
	return { parts, errors }
}
