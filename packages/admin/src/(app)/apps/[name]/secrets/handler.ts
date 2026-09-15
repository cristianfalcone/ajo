import type { Head, Request } from 'ajo-kit'
import { Failure } from 'ajo-kit'
import * as auth from 'ajo-kit-auth'
import * as config from '../../../../env'
import { domainApp } from '../../../../domains'

export const browser = (req:Request) => {
 auth.authorize(req,'config:manage')
 if(!req.session||req.token||/^\s*Bearer(?:\s|$)/i.test(req.headers.authorization??'')) throw new Failure(403,'Use your browser session to manage App secrets')
}
const app = (req:Request) => { const value=String(req.params.name??''); if(!domainApp(value)) throw new Failure(404,'No such App'); return value }
export type SecretsData={target:string;available:boolean;view:config.Read<config.View>;attempt?:string;result?:config.Read<config.Result>}
export const page=(req:Request):SecretsData=>{
 browser(req); const target=app(req); config.observe(target); req.track?.(`app-config:${target}`)
 const attempt=req.query?.id
 if(attempt!==undefined&&!config.id(attempt)) throw new Failure(400,'Invalid configuration attempt')
 return {target,available:config.available(),view:config.view(target),...(typeof attempt==='string'&&{attempt,result:config.result(attempt,target)})}
}
export const head=(req:Request):Head=>{browser(req); return {title:`${app(req)} · Secrets`}}
export const actions={save:(req:Request)=>{
 browser(req); const target=app(req); const body=req.body??{}; const current=config.view(target)
 if(current.kind!=='ok'||!current.record.applied) throw new Failure(409,'Configuration is not verified as applied')
 if(body.revision!==current.record.revision) throw new Failure(409,'Configuration changed before application')
 if(!config.id(body.id)||!Array.isArray(body.set)||!Array.isArray(body.remove)) throw new Failure(400,'Invalid configuration change')
 const set=body.set.map((row:unknown)=>{ if(!row||typeof row!=='object') throw new Failure(400,'Invalid configuration change'); const value=row as Record<string,unknown>; return {name:value.name,value:value.value} }) as config.Change[]
 const remove=[...body.remove] as string[]
 const resulting=new Set(current.record.names.filter(name=>!remove.includes(name)));for(const row of set)resulting.add(row.name);if(resulting.size>64)throw new Failure(400,'Invalid configuration change')
 const now=Math.floor(Date.now()/1000)
 const request:config.RequestData={actor:String(req.user!.id),deadline:now+120,id:body.id,remove,revision:body.revision,schema:'ajo.env.request/v1',set,target}
 browser(req)
 try{config.dispatch(request,now)}catch(error){if(error instanceof TypeError||error instanceof RangeError) throw new Failure(400,'Invalid configuration change'); throw new Failure(503,'Configuration request was not confirmed sent. Observe this attempt before retrying.')}
 return {redirect:`/apps/${target}/secrets?id=${request.id}`}
}}
