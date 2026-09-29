// The modal layers of the settings pages. A form opens on a dialog, and
// below the sm breakpoint on a bottom drawer, as Playa's Dialog screen
// composes them; a removal asks in an alert dialog. Their content renders
// only while open, so a closed layer holds no field and a reopened one starts
// empty.

import type { Children, Stateful } from 'ajo'
import { AlertDialog, AlertDialogAction, AlertDialogCancel, AlertDialogContent, AlertDialogDescription, AlertDialogFooter, AlertDialogHeader, AlertDialogTitle } from 'ajo-ui-playa/alert-dialog'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from 'ajo-ui-playa/dialog'
import { Drawer, DrawerContent, DrawerDescription, DrawerFooter, DrawerHeader, DrawerTitle } from 'ajo-ui-playa/drawer'
import { Input } from 'ajo-ui-playa/input'

// Whether a layer is open, whether it took the phone's drawer, and the
// control that opened it, which takes focus back when it closes: these
// layers open from buttons that are not their dialog's trigger. Mutate it
// inside the component's `next`.
export const layer = () => {
	let opener: HTMLElement | null = null
	const view = {
		open: false,
		drawer: false,
		show() {
			opener = document.activeElement instanceof HTMLElement ? document.activeElement : null
			view.drawer = matchMedia('(width < 40rem)').matches
			view.open = true
		},
		hide() {
			if (!view.open) return
			view.open = false
			const back = opener
			opener = null
			queueMicrotask(() => { if (back?.isConnected) back.focus() })
		},
	}
	return view
}

type Layer = ReturnType<typeof layer>

const DIALOG = [Dialog, DialogContent, DialogHeader, DialogTitle, DialogDescription, DialogFooter] as const
const DRAWER = [Drawer, DrawerContent, DrawerHeader, DrawerTitle, DrawerDescription, DrawerFooter] as const

// A form on its layer: the title and one sentence, the fields, then Cancel and the primary action.
export const Sheet = ({ layer, title, description, fields, actions, submit, close }: {
	layer: Layer
	title: Children
	description: Children
	fields: Children
	actions: Children
	submit: (event: Event) => void
	close: () => void
}) => {
	const [Root, Content, Header, Title, Description, Footer] = (layer.drawer ? DRAWER : DIALOG) as unknown as typeof DIALOG
	return (
		<Root {...layer.drawer && { side: 'bottom' }} open={layer.open} onOpenChange={(open: boolean) => { if (!open) close() }}>
			<Content>
				{layer.open && (
					<form class="contents" novalidate set:onsubmit={submit}>
						<Header>
							<Title>{title}</Title>
							<Description>{description}</Description>
						</Header>
						{/* The drawer's header and footer carry their padding; its fields take the same. */}
						<div class={`flex flex-col gap-4 ${layer.drawer ? 'px-4' : ''}`}>{fields}</div>
						<Footer>{actions}</Footer>
					</form>
				)}
			</Content>
		</Root>
	)
}

// A removal's question; with `typed`, the action waits for that exact text, as the host does.
export const Confirm: Stateful<{
	layer: Layer
	title: Children
	description: Children
	action: string
	typed?: string
	disabled: boolean
	confirm: () => void
	close: () => void
}> = function* (args) {
	let value = ''
	for (args of this) {
		if (!args.layer.open) value = ''
		yield (
			<AlertDialog open={args.layer.open} onOpenChange={(open: boolean) => { if (!open) args.close() }}>
				<AlertDialogContent>
					{args.layer.open && <>
						<AlertDialogHeader>
							<AlertDialogTitle>{args.title}</AlertDialogTitle>
							<AlertDialogDescription>{args.description}</AlertDialogDescription>
						</AlertDialogHeader>
						{args.typed && (
							<Input dir="ltr" class="font-mono" placeholder={args.typed} aria-label={`Type ${args.typed} to confirm`} autocomplete="off" autofocus
								set:oninput={(event: Event) => this.next(() => { value = (event.currentTarget as HTMLInputElement).value })} />
						)}
						<AlertDialogFooter>
							<AlertDialogCancel>Cancel</AlertDialogCancel>
							<AlertDialogAction variant="danger" disabled={args.disabled || (args.typed !== undefined && value !== args.typed)} set:onclick={args.confirm}>{args.action}</AlertDialogAction>
						</AlertDialogFooter>
					</>}
				</AlertDialogContent>
			</AlertDialog>
		)
	}
}

Confirm.attrs = { class: 'contents' }
