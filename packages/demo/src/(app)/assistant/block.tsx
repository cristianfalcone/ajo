import type { Children } from 'ajo'
import { Button } from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { Checkbox } from 'ajo-ui-playa/checkbox'
import { Field, FieldLabel } from 'ajo-ui-playa/field'
import { Input } from 'ajo-ui-playa/input'
import { Select, SelectContent, SelectItem, SelectList, SelectTrigger, SelectValue } from 'ajo-ui-playa/select'
import { Separator } from 'ajo-ui-playa/separator'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyH4, TypographyList, TypographyListItem, TypographyMuted } from 'ajo-ui-playa/typography'
import type { Element } from '/src/data/catalog'

type FieldPiece = Extract<Element, { name: string }>

// Keep model-chosen names such as "elements" out of the form's own property names.
const fieldName = (field: FieldPiece) => `reply-${field.name}`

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
	const children = (ids: string[]) => ids.map(id => {
		const child = pieces.get(id)
		return child && draw(child)
	})
	function draw(piece: Element): Children {
		const { id } = piece
		if ('name' in piece) fields.push(piece)
		switch (piece.type) {
			case 'Stack':
				return <div key={id} class={piece.direction === 'row' ? 'flex min-w-0 flex-wrap gap-3' : 'flex min-w-0 flex-col gap-3'}>{children(piece.children)}</div>
			case 'Card':
				return (
					<Card key={id} size="sm" class="min-w-0 max-w-full">
						{(piece.title || piece.description) && <CardHeader>
							{piece.title && <CardTitle>{piece.title}</CardTitle>}
							{piece.description && <CardDescription>{piece.description}</CardDescription>}
						</CardHeader>}
						{!!piece.children?.some(id => pieces.has(id)) && <CardContent class="min-w-0 space-y-3">{children(piece.children)}</CardContent>}
					</Card>
				)
			case 'Heading':
				return <TypographyH4 key={id}>{piece.text}</TypographyH4>
			case 'Text':
				return piece.tone === 'muted' ? <TypographyMuted key={id}>{piece.text}</TypographyMuted> : <p key={id}>{piece.text}</p>
			case 'List':
				return <TypographyList key={id} ordered={piece.ordered}>
					{piece.items.map((item, i) => <TypographyListItem key={i}>{item}</TypographyListItem>)}
				</TypographyList>
			case 'Separator':
				return <Separator key={id} decorative={false} />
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
						<SelectTrigger class="max-w-full"><SelectValue placeholder="Choose an option" /></SelectTrigger>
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
			case 'Table':
				return (
					<Table key={id} aria-label="Reply table" class="tabular-nums">
						<TableHeader><TableRow>
							{piece.columns.map((column, i) => <TableHead key={i}>{column}</TableHead>)}
						</TableRow></TableHeader>
						<TableBody>{piece.rows.map((row, i) => <TableRow key={i}>
							{row.map((cell, j) => <TableCell key={j}>{cell}</TableCell>)}
						</TableRow>)}</TableBody>
					</Table>
				)
		}
	}
	// An implicit submission must not navigate with field values in the URL.
	return <form key={key} method="dialog" noValidate class="my-1 min-w-0 space-y-2 [overflow-wrap:anywhere]">
		{ui.length > 0 && draw(ui[0])}
		{failed && <p role="status" class="text-sm text-muted-foreground">Part of this reply could not be shown.</p>}
	</form>
}
