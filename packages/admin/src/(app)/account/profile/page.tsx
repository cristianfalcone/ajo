import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Button } from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { Input } from 'ajo-ui-playa/input'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import type { ProfileData } from './handler'

const Profile: Stateful<PageArgs<ProfileData>> = function* (args) {
	const name = action<{ success: boolean; name: string }>('name')

	for (args of this) {
		if (!args.data) {
			yield <section aria-busy="true"><Skeleton class="h-64" /></section>
			continue
		}
		const { user } = args.data

		yield (
			<Card>
				<CardHeader>
					<CardTitle>Account details</CardTitle>
					<CardDescription>Choose the name shown in the panel.</CardDescription>
				</CardHeader>
				<CardContent class="space-y-6">
					<form set:onsubmit={name.submit} class="flex flex-wrap items-end gap-4">
						<label for="profile-name" class="grid w-full max-w-md gap-1.5 text-sm font-medium">
							Name
							<Input id="profile-name" name="name" value={user.name} maxlength={128}
								autocomplete="name" disabled={name.loading} />
						</label>
						<Button type="submit" size="sm" disabled={name.loading}>{name.loading ? 'Saving…' : 'Save name'}</Button>
					</form>
					{name.error && <p class="text-sm text-danger" role="alert">{name.error.message}</p>}
					{name.data?.success && <p class="text-sm text-success" role="status">Name updated.</p>}
					<dl class="grid gap-4 text-sm sm:grid-cols-2">
						<div><dt class="text-muted-foreground">Email</dt><dd class="mt-1 break-all">{user.email}</dd></div>
						<div><dt class="text-muted-foreground">Roles</dt><dd class="mt-1">{user.roles.length ? user.roles.join(', ') : 'No roles assigned'}</dd></div>
					</dl>
				</CardContent>
			</Card>
		)
	}
}

export default Profile
