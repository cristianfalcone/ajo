import type { Stateful } from 'ajo'
import type { PageArgs } from 'ajo-kit'
import { action } from 'ajo-kit/client'
import { Alert, AlertDescription, AlertTitle } from 'ajo-ui-playa/alert'
import { Button } from 'ajo-ui-playa/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from 'ajo-ui-playa/card'
import { Input } from 'ajo-ui-playa/input'
import { Skeleton } from 'ajo-ui-playa/skeleton'
import { TypographyMuted } from 'ajo-ui-playa/typography'
import type { SecretsData } from './handler'

const fresh=()=>{const bytes=new Uint8Array(16);crypto.getRandomValues(bytes);return [...bytes].map(value=>value.toString(16).padStart(2,'0')).join('')}
const copy=(state:string,detail:string,applied:boolean,deployed?:boolean)=>{
 if(state==='running') return 'The host accepted this attempt and is still applying it. Completion is not confirmed.'
 if(state==='succeeded'&&deployed===false) return 'The host stored this configuration for the App’s first deployment.'
 if(state==='succeeded') return applied?'The host succeeded and the refreshed configuration is verified as applied.':'The host reported success, but the refreshed configuration is not verified as applied.'
 if(state==='refused') return detail==='configuration_changed'?'The host declined it because configuration changed before application.':'The host declined this configuration request.'
 if(state==='failed') return 'Application did not complete. The current view is the authority for what remains verified.'
 return 'Application was interrupted. The current view is the authority for what remains verified.'
}

const Secrets:Stateful<PageArgs<SecretsData>> = function* (args){
 const save=action('save'); let addName=''; let addValue:HTMLInputElement|null=null; let uncertain:string|undefined; let projection:string|undefined; const values=new Map<string,HTMLInputElement>(); const removals=new Set<string>()
 const submit=async(data:SecretsData)=>{
  if(data.view.kind==='invalid') return
  const set=[...values].filter(([,element])=>element.value!=='').map(([name,element])=>({name,value:element.value}))
  if(addName&&addValue?.value) set.push({name:addName,value:addValue.value})
  const remove=[...removals]; const attempt=fresh(); uncertain=attempt
  for(const element of values.values()) element.value=''; if(addValue)addValue.value=''
  await save.invoke({id:attempt,revision:data.view.kind==='ok'?data.view.record.revision:'',set,remove})
 }
 for(args of this){const data=args.data;if(!data){yield <section aria-busy="true" class="flex flex-col gap-6"><Skeleton class="h-8 w-40"/><Skeleton class="h-64"/></section>;continue}
  const view=data.view.kind==='ok'?data.view.record:undefined; const nextProjection=view?`${view.revision}:${view.applied}`:undefined;if(nextProjection!==projection){projection=nextProjection;removals.clear();addName='';for(const element of values.values())element.value='';const added=addValue as HTMLInputElement|null;if(added)added.value=''} const receipt=data.result?.kind==='ok'?data.result.record:undefined; const verified=Boolean(receipt&&view?.applied&&view.generated>=receipt.generated); const disabled=save.loading||!data.available||data.view.kind==='invalid'||view?.applied===false
  yield <section class="flex flex-col gap-6" aria-label="Secrets">
   <header><TypographyMuted>Stored values are never shown.{view&&<> Revision <code>{view.revision}</code>.</>}</TypographyMuted></header>
   {data.deployed===false&&<Alert variant="info"><AlertTitle>Not deployed yet</AlertTitle><AlertDescription>The host keeps these secrets for the App’s first deployment.</AlertDescription></Alert>}
   {(!data.available||data.view.kind==='invalid')&&<Alert variant="warning"><AlertTitle>Configuration unavailable</AlertTitle><AlertDescription>The server has not confirmed that secret changes are available.</AlertDescription></Alert>}
   {view&&!view.applied&&<Alert variant="warning"><AlertTitle>Desired configuration is not verified as applied</AlertTitle><AlertDescription>Replacement is disabled until the host reconciles this App.</AlertDescription></Alert>}
   {data.attempt&&<Alert variant={receipt?.state==='succeeded'&&verified?'success':'info'}><AlertTitle>Configuration attempt</AlertTitle><AlertDescription>{data.result?.kind==='invalid'?'The host result could not be verified.':receipt?copy(receipt.state,receipt.detail,verified,data.deployed):'No result is available yet, or its retention ended. Completion is not confirmed.'}<a class="ml-2 underline" href={`/apps/${data.target}/settings/secrets`}>Dismiss</a></AlertDescription></Alert>}
   {save.error&&<Alert variant="danger"><AlertTitle>Request not confirmed</AlertTitle><AlertDescription>{save.error.message}{uncertain&&<a class="ml-2 underline" href={`/apps/${data.target}/settings/secrets?id=${uncertain}`}>Observe this attempt</a>}</AlertDescription></Alert>}
   <Card><CardHeader><CardTitle>Secret values</CardTitle><CardDescription>Leave a replacement blank to keep its current value. The App’s primary URL is configured during deployment.</CardDescription></CardHeader><CardContent>
    <form key={view?.revision} class="grid gap-4" set:onsubmit={event=>{event.preventDefault();void submit(data)}}>
     {view?.names.map(name=><div key={name} class="grid items-end gap-3 sm:grid-cols-[1fr_2fr_auto]"><label class="grid min-w-0 gap-1 text-sm font-medium">Name<Input class="font-mono" value={name} disabled/></label>{data.locked.includes(name)?<TypographyMuted class="flex h-9 items-center sm:col-span-2">Set by the platform during deployment.</TypographyMuted>:<><label class="grid min-w-0 gap-1 text-sm font-medium">Replacement<Input aria-label={`Replacement for ${name}`} type="password" autocomplete="new-password" class="font-mono" disabled={disabled} ref={element=>element?values.set(name,element):values.delete(name)}/></label><label class="flex h-9 items-center gap-2 text-sm"><input type="checkbox" disabled={disabled} set:onchange={event=>{const checked=(event.currentTarget as HTMLInputElement).checked;checked?removals.add(name):removals.delete(name)}}/>Remove</label></>}{name==='APP_SECRET'&&<p class="text-sm text-warning sm:col-span-3">Replacing APP_SECRET can invalidate prior signed links and proofs.</p>}</div>)}
     <div class="grid gap-3 sm:grid-cols-2"><label class="grid min-w-0 gap-1 text-sm font-medium">New name<Input aria-label="New secret name" class="font-mono" disabled={disabled} set:oninput={event=>addName=(event.currentTarget as HTMLInputElement).value}/></label><label class="grid min-w-0 gap-1 text-sm font-medium">New value<Input aria-label="New secret value" type="password" autocomplete="new-password" class="font-mono" disabled={disabled} ref={element=>addValue=element}/></label></div>
     <Button type="submit" disabled={disabled}>Apply configuration</Button>
    </form>
   </CardContent></Card>
  </section>
 }
}
export default Secrets
