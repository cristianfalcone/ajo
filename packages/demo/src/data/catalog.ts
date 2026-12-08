import {
	array, boolean, literal, maxLength, minLength, optional, picklist, pipe, regex,
	safeParse, strictObject, string, type InferOutput,
} from 'ajo-kit/validate'

const id = pipe(string(), regex(/^[a-z0-9-]{1,32}$/))
const name = pipe(string(), regex(/^[a-z][a-z0-9_]{0,31}$/))
const label = pipe(string(), minLength(1), maxLength(200))
const caption = pipe(label, regex(/^\S(?:.*\S)?$/))
const text = pipe(string(), minLength(1), maxLength(2000))
const children = pipe(array(id), maxLength(16))

const catalog = [
	{
		schema: strictObject({ id, type: literal('Stack'), direction: optional(picklist(['row', 'column'])), children: pipe(children, minLength(1)) }),
		props: 'children: 1-16 IDs, direction?: "row" or "column" (default "column").',
	},
	{
		schema: strictObject({ id, type: literal('Card'), title: optional(label), description: optional(text), children: optional(children) }),
		props: 'title?: label, description?: text, children?: 0-16 IDs.',
	},
	{
		schema: strictObject({ id, type: literal('Heading'), text: label }),
		props: 'text: label.',
	},
	{
		schema: strictObject({ id, type: literal('Text'), text, tone: optional(picklist(['default', 'muted'])) }),
		props: 'text: text, tone?: "default" or "muted".',
	},
	{
		schema: strictObject({ id, type: literal('List'), items: pipe(array(label), minLength(1), maxLength(30)), ordered: optional(boolean()) }),
		props: 'items: 1-30 labels, ordered?: boolean.',
	},
	{ schema: strictObject({ id, type: literal('Separator') }), props: 'no other properties.' },
	{
		schema: strictObject({ id, type: literal('Table'), columns: pipe(array(label), minLength(1), maxLength(8)), rows: pipe(array(array(label)), maxLength(50)) }),
		props: 'columns: 1-8 labels, rows: 0-50 arrays of labels, one cell per column.',
	},
	{
		schema: strictObject({ id, type: literal('Button'), label: caption, variant: optional(picklist(['default', 'outline'])) }),
		props: 'label: label, variant?: "default" or "outline".',
	},
	{
		schema: strictObject({ id, type: literal('Input'), name, label: caption, kind: optional(picklist(['text', 'email', 'number'])), placeholder: optional(label) }),
		props: 'name, label: label, kind?: "text" (default), "email" or "number", placeholder?: label.',
	},
	{
		schema: strictObject({ id, type: literal('Select'), name, label: caption, options: pipe(array(caption), minLength(1), maxLength(20)) }),
		props: 'name, label: label, options: 1-20 labels.',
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
	'Labels and text are nonempty strings. Labels have at most 200 characters and text at most 2000.',
	'Button and field labels and select options must be single lines with no leading or trailing whitespace.',
	...catalog.map(({ schema, props }) => `${schema.entries.type.literal}: ${props}`),
	'Pressing a button sends its label as the next user message, followed by one "label: value" line per filled field in block order (checkboxes always send yes or no).',
	'Use fields only with a button in the same block.',
	'Example:', open, '{"id":"plans","type":"Card","title":"Plans","children":["list"]}',
	'{"id":"list","type":"List","items":["Base","Pro"]}', close,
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
