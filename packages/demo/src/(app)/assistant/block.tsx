import type { Children } from 'ajo'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { Card, CardAction, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { ChartBar, ChartContainer, ChartTooltip } from 'ajo-ui-playa/chart'
import { Checkbox } from 'ajo-ui-playa/checkbox'
import { Chip } from 'ajo-ui-playa/chip'
import { Field, FieldLabel } from 'ajo-ui-playa/field'
import { Input } from 'ajo-ui-playa/input'
import { Progress } from 'ajo-ui-playa/progress'
import { Select, SelectContent, SelectItem, SelectList, SelectTrigger, SelectValue } from 'ajo-ui-playa/select'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyMuted } from 'ajo-ui-playa/typography'
import clsx from 'clsx'
import type { Element } from '/src/data/catalog'

type FieldPiece = Extract<Element, { name: string }>
type Tone = NonNullable<Extract<Element, { type: 'Metric' }>['tone']> | 'none'

// Keep model-chosen names such as "elements" out of the form's own property names.
const fieldName = (field: FieldPiece) => `reply-${field.name}`

// Literal class maps, so UnoCSS sees every class. A missing tone is neutral.
const chip = { none: 'outline', info: 'info', success: 'success', warning: 'warning', danger: 'ghost' } as const
// Playa's danger chip is a saturated fill for counts; a status badge takes the quiet tint.
const chipClass: Record<Tone, string> = { none: '', info: '', success: '', warning: '', danger: 'bg-danger/10 text-danger' }
const toneText: Record<Tone, string> = {
	none: 'text-muted-foreground', info: 'text-info', success: 'text-success', warning: 'text-warning', danger: 'text-danger',
}
// Playa's indicator rule has the same specificity, hence the `!`. A bar without a status recedes behind the toned ones.
const bar: Record<Tone, string> = {
	none: '[&>[data-slot=progress-indicator]]:!bg-muted-foreground',
	info: '[&>[data-slot=progress-indicator]]:!bg-info',
	success: '[&>[data-slot=progress-indicator]]:!bg-success',
	warning: '[&>[data-slot=progress-indicator]]:!bg-warning',
	danger: '[&>[data-slot=progress-indicator]]:!bg-danger',
}
// A tile with a badge is the one the reply singles out, so its edge takes the badge's tone.
const ring: Record<Tone, string> = {
	none: 'inset-ring inset-ring-foreground/25', info: 'inset-ring inset-ring-info/45', success: 'inset-ring inset-ring-success/50',
	warning: 'inset-ring inset-ring-warning/50', danger: 'inset-ring inset-ring-danger/45',
}
const dot = { info: 'bg-info', success: 'bg-success', warning: 'bg-warning', danger: 'bg-danger' }
const icon = { info: 'i-lucide-info', success: 'i-lucide-check-circle', warning: 'i-lucide-alert-triangle', danger: 'i-lucide-alert-circle' }
// An info or success note reads as an aside; only a warning or a danger keeps a tinted fill.
const note = { info: '!bg-transparent !p-0', success: '!bg-transparent !p-0', warning: '!bg-warning/8', danger: '!bg-danger/8' }
// Grid columns follow the block's width, so a narrow window stacks them.
const grid = { 2: 'grid gap-4 @md/grid:grid-cols-2', 3: 'grid gap-4 @2xl/grid:grid-cols-3', 4: 'grid grid-cols-2 gap-4 @2xl/grid:grid-cols-4' }
// The root draws its children apart, with a rule above every Section after the first child.
const flow = 'flex min-w-0 flex-col gap-6 [&>section:not(:first-child)]:border-t [&>section:not(:first-child)]:pt-6'
// The block title is level 2 under the page's h1; each Section or tile below a heading goes one level deeper.
const headings = ['h2', 'h3', 'h4', 'h5', 'h6'] as const

// A column is numeric when some cell has a digit and no cell has a letter, such as "$4.152", "25%" or a lone dash.
const numeric = (cells: string[]) => cells.some(cell => /\d/.test(cell)) && cells.every(cell => !/\p{L}/u.test(cell))
// Only a column with a long cell wraps; short words such as statuses keep their natural width.
const long = (cells: string[]) => cells.some(cell => cell.length > 16)
// Compact and locale-neutral: "800k" reads the same in English and Spanish, where "800,000" and "800.000" swap meaning.
// It also runs the same under Ajo Engine SSR, whose Intl is a frozen subset.
const compact = (value: number) => value >= 1e9 ? `${+(value / 1e9).toPrecision(3)}B`
	: value >= 1e6 ? `${+(value / 1e6).toPrecision(3)}M`
	: value >= 1e3 ? `${+(value / 1e3).toPrecision(3)}k`
	: String(+value.toPrecision(3))

export function Block({ key, ui, failed, send }: { key: number; ui: Element[]; failed?: true; send?: (text: string) => void }) {
	const pieces = new Map(ui.map(piece => [piece.id, piece]))
	const fields: FieldPiece[] = []
	const disabled = !send || !!failed
	const choose = (event: MouseEvent) => {
		if (disabled) return
		const button = event.currentTarget as HTMLButtonElement
		const values = new FormData(button.form!)
		const lines = [button.textContent]
		for (const field of fields) {
			const value = values.get(fieldName(field))
			if (field.type === 'Checkbox') lines.push(`${field.label}: ${value === null ? 'no' : 'yes'}`)
			else if (value) lines.push(`${field.label}: ${field.type === 'Select' ? field.options[Number(value)] : value}`)
		}
		send(lines.join('\n'))
	}
	// Draws the children that have arrived, in declared order, with adjacent Buttons in one row.
	const children = (ids: string[], level: number) => {
		const drawn = ids.flatMap(id => pieces.get(id) ?? [])
		return drawn.map((piece, i) => {
			if (piece.type !== 'Button') return draw(piece, level)
			if (drawn[i - 1]?.type === 'Button') return null
			let end = i
			while (drawn[end + 1]?.type === 'Button') end++
			// ":" cannot appear in a model id, so this key never collides with a piece.
			return <div key={`${piece.id}:actions`} data-slot="block-actions" class="flex flex-wrap items-center gap-2">
				{drawn.slice(i, end + 1).map(button => draw(button, level))}
			</div>
		})
	}
	const arrived = (ids?: string[]) => !!ids?.some(id => pieces.has(id))
	function draw(piece: Element, level: number): Children {
		const { id } = piece
		const Heading = headings[Math.min(level, 6) - 2]
		if ('name' in piece) fields.push(piece)
		switch (piece.type) {
			case 'Card': {
				const tone = piece.tone ?? 'none'
				if (piece === ui[0]) return (
					<Card key={id} class="min-w-0 max-w-full">
						{(piece.title || piece.description || piece.badge) && <CardHeader>
							{piece.title && <CardTitle role="heading" aria-level={level} class="text-xl leading-7 !font-semibold tracking-tight text-balance">{piece.title}</CardTitle>}
							{piece.badge && <CardAction><Chip variant={chip[tone]} class={chipClass[tone]}>{piece.badge}</Chip></CardAction>}
							{piece.description && <CardDescription class="max-w-prose text-pretty">{piece.description}</CardDescription>}
						</CardHeader>}
						{arrived(piece.children) && <CardContent class={flow}>{children(piece.children!, level + 1)}</CardContent>}
					</Card>
				)
				// Below the root a Card is a tile: a muted fill, never a second hairline. Its badge straddles the top edge,
				// so the title keeps the full width and tiles with the same parts line up across a Grid.
				return (
					<div key={id} data-slot="block-tile" class={clsx('relative flex min-w-0 flex-col gap-3 rounded-lg bg-muted/50 p-4 [&_[data-slot=block-value]]:text-xl', piece.badge && ring[tone])}>
						{piece.badge && <span class="absolute -top-2.5 right-4 rounded-full bg-card">
							<Chip variant={chip[tone]} class={chipClass[tone]}>{piece.badge}</Chip>
						</span>}
						{piece.title && <Heading class="text-base font-semibold text-balance">{piece.title}</Heading>}
						{piece.description && <p class="text-sm text-muted-foreground text-pretty">{piece.description}</p>}
						{arrived(piece.children) && <div class="flex flex-1 flex-col gap-3 [&>[data-slot=block-actions]:last-child]:mt-auto">
							{children(piece.children!, level + 1)}
						</div>}
					</div>
				)
			}
			case 'Section':
				return <section key={id} class="flex min-w-0 flex-col gap-3 [&>[data-slot=block-progress]+[data-slot=block-progress]]:mt-2">
					<Heading class="text-base font-semibold text-balance">{piece.title}</Heading>
					{children(piece.children, level + 1)}
				</section>
			case 'Grid':
				return <div key={id} class="@container/grid min-w-0"><div class={grid[piece.columns]}>{children(piece.children, level)}</div></div>
			case 'Metric':
				return <div key={id} data-slot="block-metric" class="flex min-w-0 flex-col gap-1">
					<span class="text-sm text-muted-foreground text-balance">{piece.label}</span>
					<span data-slot="block-value" class="text-2xl leading-tight font-semibold tracking-tight tabular-nums">{piece.value}</span>
					{piece.detail && <span class={`flex items-center gap-1 text-xs ${toneText[piece.tone ?? 'none']}`}>
						{piece.tone && <span aria-hidden="true" class={`size-3.5 shrink-0 ${icon[piece.tone]}`} />}
						{piece.detail}
					</span>}
				</div>
			case 'Progress':
				return <div key={id} data-slot="block-progress" class="grid min-w-0 gap-1.5">
					<div class="flex items-baseline justify-between gap-3">
						<span class="font-medium text-pretty">{piece.label}</span>
						<span class={`shrink-0 tabular-nums ${toneText[piece.tone ?? 'none']}`}>{piece.value}%</span>
					</div>
					<Progress value={piece.value} aria-label={piece.label} class={bar[piece.tone ?? 'none']} />
					{piece.detail && <span class="text-xs text-muted-foreground text-pretty">{piece.detail}</span>}
				</div>
			case 'Chart':
				// One series in Playa's second chart color: bronze rather than the ink, which glares at night.
				// The left margin fits five characters of compact ticks, such as "12.5k", 8 px left of the plot.
				return <ChartContainer key={id} type="bar" label={piece.label} config={{ value: { label: piece.label, color: 'var(--chart-2)' } }}
					series={['value']} data={piece.labels.map((x, i) => ({ x, value: piece.values[i] }))} xKey="x"
					formatValue={compact} margin={{ left: 48 }} class="h-60">
					<ChartBar />
					<ChartTooltip />
				</ChartContainer>
			case 'Callout': {
				const tone = piece.tone ?? 'info'
				// A note, not an alert: streamed static text must not interrupt a screen reader.
				return <Alert key={id} variant={tone} role="note" class={`!inset-ring-transparent ${note[tone]}`}>
					<span data-slot="alert-icon" aria-hidden="true" class={icon[tone]} />
					{piece.title && <AlertTitle>{piece.title}</AlertTitle>}
					<AlertDescription class="max-w-prose">{piece.text}</AlertDescription>
				</Alert>
			}
			case 'Text':
				return piece.tone === 'muted' ? <TypographyMuted key={id}>{piece.text}</TypographyMuted> : <p key={id}>{piece.text}</p>
			case 'List':
				return piece.ordered ? (
					<ol key={id} role="list" class="grid gap-3">
						{piece.items.map((item, i) => <li key={i} class="grid grid-cols-[1.5rem_1fr] items-start gap-3">
							<span aria-hidden="true" class="flex size-6 items-center justify-center rounded-full bg-muted text-xs font-semibold tabular-nums">{i + 1}</span>
							<span class="max-w-prose pt-0.5 text-pretty">{item}</span>
						</li>)}
					</ol>
				) : (
					<ul key={id} class="ms-6 grid list-disc gap-2">
						{piece.items.map((item, i) => <li key={i} class="text-pretty">{item}</li>)}
					</ul>
				)
			case 'Button':
				return <Button key={id} type="button" set:onclick={choose} variant={piece.variant} disabled={disabled}
					size="none" class="min-h-control max-w-full rounded-md px-4 py-2 !whitespace-normal">{piece.label}</Button>
			case 'Input':
				return <Field key={id} disabled={disabled}>
					<FieldLabel>{piece.label}</FieldLabel>
					<Input name={fieldName(piece)} type={piece.kind} placeholder={piece.placeholder} maxLength={200} disabled={disabled}
						set:oninput={piece.kind === 'number' ? event => {
							// Number inputs ignore maxlength.
							const input = event.currentTarget as HTMLInputElement
							if (input.value.length > 200) input.value = input.value.slice(0, 200)
						} : undefined} />
				</Field>
			case 'Select':
				return <Field key={id} disabled={disabled}>
					<FieldLabel>{piece.label}</FieldLabel>
					<Select name={fieldName(piece)} disabled={disabled}>
						<SelectTrigger class="w-full"><SelectValue placeholder={piece.placeholder} /></SelectTrigger>
						<SelectContent><SelectList>
							{piece.options.map((option, i) => <SelectItem key={i} value={String(i)} textValue={option}>{option}</SelectItem>)}
						</SelectList></SelectContent>
					</Select>
				</Field>
			case 'Checkbox':
				return <Field key={id} orientation="horizontal" disabled={disabled}>
					<Checkbox name={fieldName(piece)} disabled={disabled} />
					<FieldLabel>{piece.label}</FieldLabel>
				</Field>
			case 'Table': {
				const columns = piece.columns.map((_, j) => piece.rows.map(row => row[j]))
				const right = columns.map(numeric)
				const wrap = columns.map(long)
				return (
					<Table key={id} aria-label="Reply table">
						<TableHeader><TableRow>
							{piece.columns.map((column, j) => <TableHead key={j} data-align={right[j] ? 'right' : undefined}>{column}</TableHead>)}
						</TableRow></TableHeader>
						<TableBody>{piece.rows.map((row, i) => <TableRow key={i}>
							{row.map((cell, j) => <TableCell key={j} data-align={right[j] ? 'right' : undefined}
								class={clsx(!right[j] && wrap[j] && '!whitespace-normal min-w-32 text-pretty', !j && 'font-medium')}>
								{/* The status dot only repeats in color what the row says in words, so it stays out of the accessible text. */}
								{!j && piece.tones && <span aria-hidden="true" class={`me-2 inline-block size-2 rounded-full align-middle ${dot[piece.tones[i]]}`} />}
								{cell}
							</TableCell>)}
						</TableRow>)}</TableBody>
					</Table>
				)
			}
		}
	}
	const root = ui[0]
	// An implicit submission must not navigate with field values in the URL.
	return <form key={key} method="dialog" noValidate class="my-1 min-w-0 break-words">
		{root && (root.type === 'Card' ? draw(root, 2)
			: <Card key="frame" class="min-w-0 max-w-full"><CardContent class={flow}>{draw(root, 2)}</CardContent></Card>)}
		{failed && <p role="status" class="mt-2 text-sm text-muted-foreground">Part of this reply could not be shown.</p>}
	</form>
}
