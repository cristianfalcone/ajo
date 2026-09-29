// Server settings: the mail channel, the one thing here that is editable,
// then the process's own settings and mounts for troubleshooting.

import type { Stateful } from 'ajo'
import { action } from 'ajo-kit/client'
import type { PageArgs } from 'ajo-kit'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { Chip } from 'ajo-ui-playa/chip'
import { Field, FieldDescription, FieldGroup, FieldLabel, FieldRow } from 'ajo-ui-playa/field'
import { Input } from 'ajo-ui-playa/input'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyMuted } from 'ajo-ui-playa/typography'
import type { Mail } from '../../mailer'
import { Page, Section } from '../../header'
import type { Mount, Setting } from './handler'

type Data = { panel: Setting[]; mounts: Mount[]; mail?: Mail }

const TITLE = 'Server settings'
const LEAD = 'Notifications and details for this server.'

/** The channel's state in one chip and one sentence. */
const state = (mail?: Mail) => mail?.label === 'resend'
	? { chip: <Chip variant="success">Sending</Chip>, text: `With Resend, from ${mail.from} to ${mail.to}.` }
	: mail?.label === 'unconfigured' || !mail
		? { chip: <Chip variant="outline">Not set up</Chip>, text: 'Add a Resend API key and both addresses to get alerts by email.' }
		: { chip: <Chip variant="secondary">Development</Chip>, text: 'Mail is written to the panel log, not sent.' }

// The mail channel, whose home is the data leaf, not the image. The key
// crosses the wire only on its way in: the loader never returns it, and a
// blank key on a later save keeps the configured one, so changing an address
// never asks the Owner to retype the secret. The probe sends a real mail:
// "it is set up" never has to be taken on faith.
const Mailer: Stateful<{ mail?: Mail }> = function* (args) {

	const save = action<{ mail?: Mail }>('channel')
	const probe = action<{ ok?: boolean; code?: string }>('probe')

	// The addresses start from the configured channel; the key never does.
	const configured = args.mail?.label === 'resend'
	let key = ''
	let from = configured ? args.mail?.from ?? '' : ''
	let to = configured ? args.mail?.to ?? '' : ''

	const input = (set: (value: string) => void) => (event: Event) => {
		set((event.currentTarget as HTMLInputElement).value)
		this.next()
	}

	const submit = async (event: Event) => {
		event.preventDefault()
		probe.reset()
		if (await save.invoke({ key, from, to })) this.next(() => { key = '' })
	}

	for (args of this) {
		const mail = save.data?.mail ?? args.mail
		const probed = probe.data
		const { chip, text } = state(mail)

		yield (
			<Section title="Email notifications" lead="Get an email when an issue starts or is resolved." class="max-w-160">
				<div class="flex flex-wrap items-center gap-x-3 gap-y-2">
					{chip}
					<TypographyMuted class="break-all">{text}</TypographyMuted>
				</div>
				<form set:onsubmit={submit} class="flex flex-col gap-4">
					<FieldGroup>
						<Field name="mail-key">
							<FieldLabel>API key</FieldLabel>
							<Input type="password" name="key" value={key} autocomplete="off" class="font-mono"
								placeholder={mail?.label === 'resend' ? 'Unchanged' : 're_'} set:oninput={input(value => { key = value })} />
							<FieldDescription>
								{mail?.label === 'resend' ? 'Leave it empty to keep the current key.' : 'Your Resend API key. It is stored on the server and never shown again.'}
							</FieldDescription>
						</Field>
						<FieldRow>
							<Field name="mail-from">
								<FieldLabel>Sender address</FieldLabel>
								<Input type="email" name="from" value={from} autocomplete="off" placeholder="alerts@mail.example.com"
									set:oninput={input(value => { from = value })} />
								<FieldDescription>A bare address on a domain Resend sends for.</FieldDescription>
							</Field>
							<Field name="mail-to">
								<FieldLabel>Recipient address</FieldLabel>
								<Input type="email" name="to" value={to} autocomplete="email" placeholder="you@example.com"
									set:oninput={input(value => { to = value })} />
								<FieldDescription>Where the alerts go.</FieldDescription>
							</Field>
						</FieldRow>
					</FieldGroup>
					<div class="flex flex-wrap gap-2">
						<Button type="submit" loading={save.loading} disabled={!from || !to}>Save</Button>
						<Button type="button" variant="outline" loading={probe.loading} set:onclick={() => void probe.invoke({})}>Send a test mail</Button>
					</div>
				</form>
				{save.error && (
					<Alert variant="danger">
						<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
						<AlertTitle>Not saved</AlertTitle>
						<AlertDescription>{save.error.message}</AlertDescription>
					</Alert>
				)}
				{probed && (
					<Alert variant={probed.ok ? 'success' : 'danger'}>
						<span data-slot="alert-icon" class={probed.ok ? 'i-lucide-circle-check' : 'i-lucide-triangle-alert'} />
						<AlertTitle>{probed.ok ? 'Test mail sent' : `Test mail failed: ${probed.code ?? 'unknown'}`}</AlertTitle>
						<AlertDescription>
							{probed.ok
								? 'Check the recipient inbox for the test message.'
								: 'Check the API key and the sender address, then try again.'}
						</AlertDescription>
					</Alert>
				)}
			</Section>
		)
	}
}

/** The process's own settings and mounts, folded away: they are for troubleshooting. */
const Details = ({ data }: { data: Data }) => (
	<details class="group/details rounded-lg panel">
		<summary class="flex cursor-pointer list-none items-center gap-2 rounded-lg px-4 py-3 text-sm font-medium [&::-webkit-details-marker]:hidden">
			<span aria-hidden="true" class="i-lucide-chevron-right size-4 text-muted-foreground transition-transform group-open/details:rotate-90 motion-reduce:transition-none rtl:-scale-x-100" />
			Technical details
		</summary>
		<div class="flex flex-col gap-6 px-4 pb-4">
			<div class="flex flex-col gap-2">
				<TypographyMuted>This panel's own settings. Set means the deployment gave the value; default means the code's fallback is in effect. The relying party is for life: passkeys belong to it.</TypographyMuted>
				<Table aria-label="Panel settings">
					<TableHeader>
						<TableRow>
							<TableHead>Setting</TableHead>
							<TableHead>Value</TableHead>
							<TableHead>Source</TableHead>
						</TableRow>
					</TableHeader>
					<TableBody>
						{data.panel.map(row => (
							<TableRow key={row.key}>
								<TableCell>{row.key[0]!.toUpperCase()}{row.key.slice(1)}</TableCell>
								<TableCell class="whitespace-normal break-all font-mono">{row.value}</TableCell>
								<TableCell>
									<Chip variant={row.source === 'env' ? 'secondary' : 'outline'}>{row.source === 'env' ? 'Set' : 'Default'}</Chip>
								</TableCell>
							</TableRow>
						))}
					</TableBody>
				</Table>
			</div>
			<div class="flex flex-col gap-2">
				<TypographyMuted>What the host mounted into this container. Absent is a real state: development runs without them.</TypographyMuted>
				<Table aria-label="Mounts">
					<TableHeader>
						<TableRow>
							<TableHead>Path</TableHead>
							<TableHead>State</TableHead>
						</TableRow>
					</TableHeader>
					<TableBody>
						{data.mounts.map(mount => (
							<TableRow key={mount.path}>
								<TableCell class="whitespace-normal break-all font-mono">{mount.path}</TableCell>
								<TableCell>
									<Chip variant={mount.present ? 'success' : 'warning'}>{mount.present ? 'Present' : 'Absent'}</Chip>
								</TableCell>
							</TableRow>
						))}
					</TableBody>
				</Table>
			</div>
		</div>
	</details>
)

// `!data` alone: an absent payload is a loading frame (hydration and
// navigation both pass them with loading already false), never a report of
// absence.
export default ({ data }: PageArgs<Data>) => !data ? (
	<Page title={TITLE} lead={LEAD} busy>
		<Skeleton class="h-72 max-w-160" />
		<Skeleton class="h-12" />
	</Page>
) : (
	<Page title={TITLE} lead={LEAD}>
		<Mailer mail={data.mail} />
		<Details data={data} />
	</Page>
)
