import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Bubble, BubbleContent } from 'ajo-ui-playa/bubble'
import { Button } from 'ajo-ui-playa/button'
import { Input } from 'ajo-ui-playa/input'
import { Message, MessageContent, MessageHeader } from 'ajo-ui-playa/message'
import {
	MessageScroller, MessageScrollerButton, MessageScrollerContent, MessageScrollerItem, MessageScrollerViewport,
} from 'ajo-ui-playa/message-scroller'
import type { page } from './handler'

const Assistant: Stateful<PageArgs<ReturnType<typeof page>>> = function* () {
	const send = action('send')
	let draft = ''

	for (const { data } of this) {
		if (!data) {
			yield null
			continue
		}
		const { available, messages, pending } = data
		const busy = pending !== null
		const disabled = !available || busy || send.loading
		const submit = async (event: SubmitEvent) => {
			event.preventDefault()
			// Navigation changes the action URL before the router replaces this form.
			if (!/^\/assistant\/?$/i.test(location.pathname)) return
			if (!disabled && draft.trim() && await send.invoke({ text: draft })) this.next(() => draft = '')
		}
		const rows: typeof messages = busy ? [...messages, {
			id: (messages.at(-1)?.id ?? 0) + 1, role: 'assistant', text: pending || 'Waiting for a reply...',
		}] : messages

		yield (
			<>
				<h1 class="pb-4 text-2xl font-semibold">Assistant</h1>
				<MessageScroller class="flex-1 rounded-xl border bg-card">
					<div class="relative min-h-0 flex-1">
						<MessageScrollerViewport class="p-4">
							<MessageScrollerContent>
								{rows.map(message => (
									<MessageScrollerItem key={message.id} messageId={String(message.id)}>
										<Message align={message.role === 'user' ? 'end' : 'start'}>
											<MessageContent>
												<MessageHeader>{message.role === 'user' ? 'You' : 'Assistant'}</MessageHeader>
												<Bubble variant={message.role === 'user' ? 'default' : 'secondary'}>
													<BubbleContent class="whitespace-pre-wrap">{message.failed
														? 'The reply failed. Send your message again.' : message.text}</BubbleContent>
												</Bubble>
											</MessageContent>
										</Message>
									</MessageScrollerItem>
								))}
							</MessageScrollerContent>
						</MessageScrollerViewport>
						<MessageScrollerButton />
					</div>
					<form set:onsubmit={submit} class="space-y-2 border-t p-4">
						{!available ? <p role="status" class="text-sm text-muted-foreground">Assistant is unavailable. Start the worker and set ASSISTANT_URL and ASSISTANT_TOKEN for the demo.</p>
							: busy && <p role="status" class="text-sm text-muted-foreground">Wait for this reply to finish before sending another message.</p>}
						{send.error && <p role="alert" class="text-sm text-danger">{send.error.message}</p>}
						<div class="flex items-center gap-2">
							<Input name="text" aria-label="Message" placeholder="Type a message..." autocomplete="off"
								maxLength={4000} disabled={disabled} set:value={draft}
								set:oninput={event => this.next(() => draft = (event.target as HTMLInputElement).value)}
							/>
							<Button type="submit" disabled={disabled || !draft.trim()}>Send</Button>
						</div>
					</form>
				</MessageScroller>
			</>
		)
	}
}

Assistant.attrs = { class: 'mx-auto flex h-[calc(100dvh-4rem)] w-full max-w-3xl flex-col py-4' }
export default Assistant
