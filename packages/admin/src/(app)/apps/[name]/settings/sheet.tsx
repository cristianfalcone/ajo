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

// Whether the event that closed a layer came from the keyboard: Escape's
// cancel, a key press, or a click without a pointer (Enter or Space on a
// button); false for a pointer, undefined when the event cannot tell.
const keyboard = (event?: Event) => {
	if (event?.type === 'cancel' || event instanceof KeyboardEvent) return true
	if (event instanceof MouseEvent) return !event.detail && !(event as PointerEvent).pointerType
}

// Whether a layer is open, whether it took the phone's drawer, and the
// control that opened it, which takes focus back when it closes: these
// layers open from buttons that are not their dialog's trigger. The control
// wears the focus ring after a keyboard close and not after a pointer one,
// as a trigger does. Mutate it inside the component's `next`.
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
		hide(event?: Event) {
			if (!view.open) return
			view.open = false
			const back = opener
			opener = null
			const focusVisible = keyboard(event)
			// After the dialog's native close, which runs in a microtask and may
			// already have focused it with the other ring, and before the next paint.
			requestAnimationFrame(() => {
				if (!back?.isConnected) return
				if (focusVisible !== undefined && back === document.activeElement && back.matches(':focus-visible') !== focusVisible) back.blur()
				back.focus({ focusVisible })
			})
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
	close: (event?: Event) => void
}) => {
	const [Root, Content, Header, Title, Description, Footer] = (layer.drawer ? DRAWER : DIALOG) as unknown as typeof DIALOG
	return (
		<Root {...layer.drawer && { side: 'bottom' }} open={layer.open} onOpenChange={(open: boolean, event?: Event) => { if (!open) close(event) }}>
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
	close: (event?: Event) => void
}> = function* (args) {
	let value = ''
	for (args of this) {
		if (!args.layer.open) value = ''
		yield (
			<AlertDialog open={args.layer.open} onOpenChange={(open: boolean, event?: Event) => { if (!open) args.close(event) }}>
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
