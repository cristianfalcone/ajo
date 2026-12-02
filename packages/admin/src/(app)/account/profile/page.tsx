import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Button } from 'ajo-ui-playa/button'
import { Field, FieldDescription, FieldError, FieldGroup, FieldLabel } from 'ajo-ui-playa/field'
import { Input } from 'ajo-ui-playa/input'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { Page, Section } from '../../../header'
import type { ProfileData } from './handler'

const TITLE = 'Profile'
const LEAD = 'Your account on this server.'

const Profile: Stateful<PageArgs<ProfileData>> = function* (args) {
	const name = action<{ success: boolean; name: string }>('name')

	for (args of this) {
		if (!args.data) {
			yield (
				<Page title={TITLE} lead={LEAD} busy>
					<Skeleton class="h-48 max-w-160" />
				</Page>
			)
			continue
		}
		const { user } = args.data

		yield (
			<Page title={TITLE} lead={LEAD}>
				<Section title="Account" lead="Your name is shown to the people on this server." class="max-w-160">
					<form set:onsubmit={name.submit} class="flex flex-col gap-4">
						<FieldGroup>
							<Field name="profile-name" invalid={!!name.error}>
								<FieldLabel>Name</FieldLabel>
								<Input name="name" value={user.name} maxlength={128} autocomplete="name" disabled={name.loading} />
								{name.error
									? <FieldError>{name.error.message}</FieldError>
									: <FieldDescription>Leave it empty to show your email instead.</FieldDescription>}
							</Field>
						</FieldGroup>
						<div class="flex flex-wrap items-center gap-4">
							<Button type="submit" loading={name.loading}>Save changes</Button>
							{name.data?.success && <p class="text-sm text-success" role="status">Name updated.</p>}
						</div>
					</form>
					<dl class="grid gap-4 text-sm sm:grid-cols-2">
						<div class="flex min-w-0 flex-col gap-1">
							<dt class="text-muted-foreground">Email</dt>
							<dd class="break-all">{user.email}</dd>
						</div>
						<div class="flex flex-col gap-1">
							<dt class="text-muted-foreground">Role</dt>
							<dd>{user.roles.length ? user.roles.map(role => `${role[0]!.toUpperCase()}${role.slice(1)}`).join(', ') : 'No roles assigned'}</dd>
						</div>
					</dl>
				</Section>
			</Page>
		)
	}
}

export default Profile
