import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import Button from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { TypographyH2, TypographyMuted } from 'ajo-ui-playa/typography'
import type { SecretsData } from './handler'

const input='h-9 rounded-md border border-input bg-transparent px-3 font-mono text-sm outline-none focus-visible:ring-2'
const fresh=()=>{const bytes=new Uint8Array(16);crypto.getRandomValues(bytes);return [...bytes].map(value=>value.toString(16).padStart(2,'0')).join('')}
const copy=(state:string,detail:string,applied:boolean)=>{
 if(state==='running') return 'The host accepted this attempt and is still applying it. Completion is not confirmed.'
 if(state==='succeeded') return applied?'The host succeeded and the refreshed configuration is verified as applied.':'The host reported success, but the refreshed configuration is not verified as applied.'
 if(state==='refused') return detail==='configuration_changed'?'The host declined it because configuration changed before application.':'The host declined this configuration request.'
 if(state==='failed') return 'Application did not complete. The current view is the authority for what remains verified.'
 return 'Application was interrupted. The current view is the authority for what remains verified.'
}

const Secrets:Stateful<PageArgs<SecretsData>> = function* (args){
 const save=action('save'); let addName=''; let addValue:HTMLInputElement|null=null; let uncertain:string|undefined; let projection:string|undefined; const values=new Map<string,HTMLInputElement>(); const removals=new Set<string>()
 const submit=async(data:SecretsData)=>{
  if(data.view.kind!=='ok') return
  const set=[...values].filter(([,element])=>element.value!=='').map(([name,element])=>({name,value:element.value}))
  if(addName&&addValue?.value) set.push({name:addName,value:addValue.value})
  const remove=[...removals]; const attempt=fresh(); uncertain=attempt
  for(const element of values.values()) element.value=''; if(addValue)addValue.value=''
  await save.invoke({id:attempt,revision:data.view.record.revision,set,remove})
 }
 for(args of this){const data=args.data;if(!data){yield <main aria-busy="true" class="mx-auto flex max-w-4xl flex-col gap-6 px-6 py-8"><Skeleton class="h-8 w-40"/><Skeleton class="h-64"/></main>;continue}
  const view=data.view.kind==='ok'?data.view.record:undefined; const nextProjection=view?`${view.revision}:${view.applied}`:undefined;if(nextProjection!==projection){projection=nextProjection;removals.clear();addName='';for(const element of values.values())element.value='';const added=addValue as HTMLInputElement|null;if(added)added.value=''} const receipt=data.result?.kind==='ok'?data.result.record:undefined; const verified=Boolean(receipt&&view?.applied&&view.generated>=receipt.finished); const disabled=save.loading||!data.available||!view?.applied
  yield <main class="mx-auto flex max-w-4xl flex-col gap-6 px-6 py-8">
   <header><TypographyH2 class="border-b-0">Secrets · {data.target}</TypographyH2><TypographyMuted>Names are visible; stored values never leave the host.{view&&<> Revision <code>{view.revision}</code>.</>}</TypographyMuted></header>
   {(!data.available||data.view.kind!=='ok')&&<Alert variant="warning"><AlertTitle>Configuration unavailable</AlertTitle><AlertDescription>The fixed request, view, or result capability cannot be verified on this admin.</AlertDescription></Alert>}
   {view&&!view.applied&&<Alert variant="warning"><AlertTitle>Desired configuration is not verified as applied</AlertTitle><AlertDescription>Replacement is disabled until the host reconciles this App.</AlertDescription></Alert>}
   {data.attempt&&<Alert variant={receipt?.state==='succeeded'&&verified?'success':'info'}><AlertTitle>Configuration attempt</AlertTitle><AlertDescription>{data.result?.kind==='invalid'?'The host result could not be verified.':receipt?copy(receipt.state,receipt.detail,verified):'No result is available yet, or its retention ended. Completion is not confirmed.'}<a class="ml-2 underline" href={`/apps/${data.target}/secrets`}>Dismiss</a></AlertDescription></Alert>}
   {save.error&&<Alert variant="danger"><AlertTitle>Request not confirmed</AlertTitle><AlertDescription>{save.error.message}{uncertain&&<a class="ml-2 underline" href={`/apps/${data.target}/secrets?id=${uncertain}`}>Observe this attempt</a>}</AlertDescription></Alert>}
   <Card><CardHeader><CardTitle>Environment names</CardTitle><CardDescription>Empty replacement fields preserve existing values. APP_URL is managed with Domains and cannot be edited here.</CardDescription></CardHeader><CardContent>
    <form key={view?.revision} class="grid gap-4" set:onsubmit={event=>{event.preventDefault();void submit(data)}}>
     {view?.names.map(name=><div key={name} class="grid grid-cols-[1fr_2fr_auto] items-end gap-3"><label class="grid gap-1 text-sm font-medium">Name<input class={input} value={name} disabled/></label><label class="grid gap-1 text-sm font-medium">Replacement<input aria-label={`Replacement for ${name}`} type="password" autocomplete="new-password" class={input} disabled={disabled} ref={element=>element?values.set(name,element):values.delete(name)}/></label><label class="flex h-9 items-center gap-2 text-sm"><input type="checkbox" disabled={disabled} set:onchange={event=>{const checked=(event.currentTarget as HTMLInputElement).checked;checked?removals.add(name):removals.delete(name)}}/>Remove</label>{name==='APP_SECRET'&&<p class="col-span-3 text-sm text-warning">Replacing APP_SECRET can invalidate prior signed links and proofs.</p>}</div>)}
     <div class="grid grid-cols-2 gap-3"><label class="grid gap-1 text-sm font-medium">New name<input aria-label="New secret name" class={input} disabled={disabled} set:oninput={event=>addName=(event.currentTarget as HTMLInputElement).value}/></label><label class="grid gap-1 text-sm font-medium">New value<input aria-label="New secret value" type="password" autocomplete="new-password" class={input} disabled={disabled} ref={element=>addValue=element}/></label></div>
     <p class="text-sm text-warning">Replacing APP_SECRET can invalidate prior signed links and proofs.</p><Button type="submit" disabled={disabled}>Apply configuration</Button>
    </form>
   </CardContent></Card>
  </main>
 }
}
export default Secrets
