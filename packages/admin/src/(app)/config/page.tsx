// Three cards, in decreasing order of what the panel can promise: its own
// settings (with provenance), the mounts it can test, and the host-image
// facts it refuses to quote because nothing projects them yet. The design's
// editable/image/immutable tags become env/default/present/absent — words
// this process can actually stand behind.

import type { Stateful } from 'ajo'
import { action } from 'ajo-kit/client'
import type { PageArgs } from 'ajo-kit'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import Button from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import Chip from 'ajo-ui-playa/chip'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Table, TableBody, TableCaption, TableCell, TableHead, TableHeader, TableRow } from 'ajo-ui-playa/table'
import { TypographyH2, TypographyMuted } from 'ajo-ui-playa/typography'
import type { Mail, Mount, Setting } from './handler'

type Data = { panel: Setting[]; mounts: Mount[]; mail?: Mail }

const cell = 'font-mono text-xs'

const field = 'h-8 w-full max-w-sm rounded-md border border-input bg-transparent px-2 font-mono text-sm outline-none focus-visible:ring-2'

// Facts of the host image, deliberately without values: quoting them from
// this container would be inventing them.
const IMAGE: [string, string][] = [
	['TLS authority', 'Let’s Encrypt production, baked into the host image since 2026-08-03'],
	['public ports', 'the host’s nginx owns 80 and 443; this panel only ever sees loopback'],
	['host image version', 'not written into any projection yet'],
]

// The mail channel: the one thing on this screen that IS editable, because
// its home is the data leaf, not the image. The key crosses the wire only
// on its way IN — the loader never returns it, and a blank key on a later
// save means "keep the configured one", so rotating an address never asks
// the Owner to retype the secret. The probe sends a real mail: "it is set
// up" never has to be taken on faith.
const MailCard: Stateful<{ mail?: Mail }> = function* (args) {

	const save = action<{ mail?: Mail }>('channel')
	const probe = action<{ ok?: boolean; code?: string }>('probe')

	let key = ''
	let from = ''
	let to = ''
	let saved: Mail | undefined
	let probed: { ok?: boolean; code?: string } | undefined

	const input = (set: (value: string) => void) => (event: Event) => {
		set((event.currentTarget as HTMLInputElement).value)
		this.next()
	}

	const submit = async () => {
		probed = undefined
		const result = await save.invoke({ key, from, to })
		if (result?.mail) {
			saved = result.mail
			key = ''
			this.next()
		}
	}

	const test = async () => {
		probed = await probe.invoke({})
		this.next()
	}

	for (args of this) {
		const mail = saved ?? args.mail
		const configured = mail?.label === 'resend'

		yield (
			<Card>
				<CardHeader>
					<CardTitle>Alert mail</CardTitle>
					<CardDescription>
						where incident mail leaves from and arrives to — stored in the data leaf, read fresh on
						every send, never part of the image or the exported backup
					</CardDescription>
				</CardHeader>
				<CardContent class="flex flex-col gap-3">
					<div class="flex flex-wrap items-center gap-2">
						<Chip variant={configured ? 'secondary' : 'outline'}>{mail?.label ?? 'unconfigured'}</Chip>
						{mail?.from && <span class={cell}>{mail.from}</span>}
						{mail?.to && <span class={cell}>→ {mail.to}</span>}
					</div>
					{save.error && (
						<Alert variant="danger">
							<span data-slot="alert-icon" class="i-lucide-triangle-alert" />
							<AlertTitle>Not saved</AlertTitle>
							<AlertDescription>{save.error.message}</AlertDescription>
						</Alert>
					)}
					{probed && (
						<Alert variant={probed.ok ? 'success' : 'danger'}>
							<span data-slot="alert-icon" class={probed.ok ? 'i-lucide-check' : 'i-lucide-triangle-alert'} />
							<AlertTitle>{probed.ok ? 'Test mail sent' : `Test mail failed: ${probed.code ?? 'unknown'}`}</AlertTitle>
							<AlertDescription>
								{probed.ok
									? 'Check the inbox — the proof is the mail itself, not this banner.'
									: 'The classified code above is the transport speaking; the key, the domain records, or the provider are the usual suspects.'}
							</AlertDescription>
						</Alert>
					)}
					<div class="flex flex-col gap-2">
						<input type="password" class={field} value={key} autocomplete="off"
							placeholder={configured ? 'API key — blank keeps the configured one' : 'Resend API key (re_…)'}
							aria-label="Provider API key"
							set:oninput={input(value => { key = value })} />
						<input type="text" class={field} value={from}
							placeholder={mail?.from ?? 'from — alerts@mail.example.dev'}
							aria-label="Sender address"
							set:oninput={input(value => { from = value })} />
						<input type="text" class={field} value={to}
							placeholder={mail?.to ?? 'to — you@example.com'}
							aria-label="Recipient address"
							set:oninput={input(value => { to = value })} />
						<span class="flex gap-2">
							<Button type="button" size="sm" disabled={save.loading || !from || !to}
								set:onclick={submit}>Save</Button>
							<Button type="button" size="sm" variant="outline" disabled={probe.loading}
								set:onclick={test}>Send a test mail</Button>
						</span>
						<TypographyMuted class="text-xs">
							Bare addresses only — the display name is the system’s. The key is written to{' '}
							/ajo/data/mail.json and never shown again, here or anywhere.
						</TypographyMuted>
					</div>
				</CardContent>
			</Card>
		)
	}
}

// `!data` alone: an absent payload is a loading frame (hydration and
// navigation both pass them with loading already false — live 2026-08-06),
// never a report of absence.
export default ({ data }: PageArgs<Data>) => !data ? (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8" aria-busy="true">
		<div class="flex flex-col gap-2">
			<Skeleton class="h-8 w-48" />
			<Skeleton class="h-4 w-96" />
		</div>
		<Skeleton class="h-56" />
		<Skeleton class="h-40" />
		<Skeleton class="h-48" />
	</main>
) : (
	<main class="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
		<header>
			<TypographyH2 class="border-b-0">Configuration</TypographyH2>
			<TypographyMuted>
				Almost everything is read-only. What is immutable shows as immutable: changing it means
				replacing the host image, not editing a field.
			</TypographyMuted>
		</header>

		<Card>
			<CardHeader>
				<CardTitle>Panel</CardTitle>
				<CardDescription>This process's own settings, with where each value came from</CardDescription>
			</CardHeader>
			<CardContent>
				<Table>
					<TableHeader>
						<TableRow>
							<TableHead>Setting</TableHead>
							<TableHead>Value</TableHead>
							<TableHead>Source</TableHead>
						</TableRow>
					</TableHeader>
					<TableBody>
						{(data?.panel ?? []).map(row => (
							<TableRow key={row.key}>
								<TableCell>{row.key}</TableCell>
								<TableCell class={`${cell} whitespace-normal break-all`}>{row.value}</TableCell>
								<TableCell>
									<Chip variant={row.source === 'env' ? 'secondary' : 'outline'}>{row.source}</Chip>
								</TableCell>
							</TableRow>
						))}
					</TableBody>
					<TableCaption>
						env means the deployment set it; default means the code's fallback is in effect. The
						relying party is for life — see the passkey re-registration note in People when it changes.
					</TableCaption>
				</Table>
			</CardContent>
		</Card>

		<Card>
			<CardHeader>
				<CardTitle>Mounts</CardTitle>
				<CardDescription>What the host actually bind-mounted into this container</CardDescription>
			</CardHeader>
			<CardContent>
				<Table>
					<TableHeader>
						<TableRow>
							<TableHead>Path</TableHead>
							<TableHead>State</TableHead>
						</TableRow>
					</TableHeader>
					<TableBody>
						{(data?.mounts ?? []).map(mount => (
							<TableRow key={mount.path}>
								<TableCell class={`${cell} whitespace-normal break-all`}>{mount.path}</TableCell>
								<TableCell>
									<Chip variant={mount.present ? 'success' : 'warning'}>
										{mount.present ? 'present' : 'absent'}
									</Chip>
								</TableCell>
							</TableRow>
						))}
					</TableBody>
					<TableCaption>
						Absent is a real deployment state, not an error: dev runs without the state mounts and
						the screen must say so plainly.
					</TableCaption>
				</Table>
			</CardContent>
		</Card>

		<MailCard mail={data?.mail} />

		<Card>
			<CardHeader>
				<CardTitle>Host image</CardTitle>
				<CardDescription>Facts that belong to the host, not to this panel</CardDescription>
			</CardHeader>
			<CardContent>
				<Table>
					<TableHeader>
						<TableRow>
							<TableHead>Fact</TableHead>
							<TableHead>Why there is no value here</TableHead>
							<TableHead>State</TableHead>
						</TableRow>
					</TableHeader>
					<TableBody>
						{IMAGE.map(([fact, why]) => (
							<TableRow key={fact}>
								<TableCell>{fact}</TableCell>
								<TableCell class="whitespace-normal text-xs text-muted-foreground">{why}</TableCell>
								<TableCell><Chip variant="outline">not projected</Chip></TableCell>
							</TableRow>
						))}
					</TableBody>
					<TableCaption>
						Quoting these from inside a tenant container would be inventing them. They gain values
						when the host projects them, the same way the boot record arrived.
					</TableCaption>
				</Table>
			</CardContent>
		</Card>
	</main>
)
