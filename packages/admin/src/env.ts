import { env as hostEnv, readText, stat, watchDirectory, writeBytesCreate, writePipe } from 'ajo-admin-host'
import { emit } from 'ajo-kit/server'
import { APP, reserved } from './group'
import { join } from './path'

export const REQUESTS = hostEnv.get('AJO_CONFIG_REQUESTS') ?? '/ajo/ops/config/requests'
export const VIEWS = hostEnv.get('AJO_CONFIG_VIEWS') ?? '/ajo/ops/config/views'
export const RESULTS = hostEnv.get('AJO_CONFIG_RESULTS') ?? '/ajo/ops/config/results'
const FIFO = hostEnv.get('AJO_OPS_FIFO') ?? '/ajo/ops/requests'
const HEX = /^[a-f0-9]{32}$/
const NAME = /^[A-Z][A-Z0-9_]{0,63}$/
const PROTECTED = /^(?:APP_URL|NODE_ENV|HOST|PORT|TRUST_PROXY|DATABASE_PATH|AJO_.*)$/
const DETAILS = new Set(['accepted','candidate_removed','configuration_changed','configuration_invalid','container_foreign','container_unreadable','data_prepare_failed','deadline_expired','deadline_invalid','environment_host_port','host_port_unassigned','image_load_failed','image_mismatch','image_state_unreadable','image_tag_failed','image_unknown','import_cleanup_failed','import_failed','import_invalid','interrupted_before_replace','legacy_restored','logs_prepare_failed','port_invalid','port_unavailable','previous_restored','ready','rollback_environment_failed','rollback_environment_mismatch','rollback_failed','rollback_legacy_missing','rollback_legacy_rename_failed','rollback_legacy_start_failed','rollback_remove_failed','rollback_state_unreadable','storage_reserve','target_missing','target_protected','target_stopped','version_collision','workspace_invalid','workspace_unavailable'])

export type View = { schema:'ajo.env.view/v1'; target:string; revision:string; present:boolean; names:string[]; applied:boolean; generated:number }
export type Result = { schema:'ajo.env.result/v1'; id:string; target:string; state:'running'|'succeeded'|'failed'|'refused'|'interrupted'; detail:string; generated:number; finished:number }
export type Read<T> = { kind:'ok'; record:T } | { kind:'missing' } | { kind:'invalid' }
export type Change = { name:string; value:string }
export type RequestData = { actor:string; deadline:number; id:string; remove:string[]; revision:string; schema:'ajo.env.request/v1'; set:Change[]; target:string }

const object = (value:unknown): value is Record<string,unknown> => value !== null && typeof value === 'object' && !Array.isArray(value)
const keys = (value:Record<string,unknown>, expected:string[]) => { const actual=Object.keys(value); return actual.length===expected.length&&expected.every(key=>actual.includes(key)) }
const integer = (value:unknown) => Number.isSafeInteger(value) && Number(value) > 0
export const target = (value:unknown): value is string => typeof value === 'string' && APP.test(value) && !reserved.includes(value)
const listed = (value:unknown): value is string => typeof value === 'string' && NAME.test(value)
/** A name a caller may set or remove: the grammar, minus the platform's protected names. */
export const name = (value:unknown): value is string => listed(value) && !PROTECTED.test(value)
export const id = (value:unknown): value is string => typeof value === 'string' && HEX.test(value)

const missing = (error:unknown) => {
 const failure=error as {code?:string;name?:string;message?:string}
 return failure.code==='ENOENT' || (failure.name==='InternalError' && failure.message?.endsWith(': No such file or directory'))
}
const read = (path:string, limit:number) => {
 try { const info=stat(path); if(info.type!=='file'||info.size>limit) return {kind:'invalid'} as const; return {kind:'text',text:readText(path,{maxBytes:limit})} as const }
 catch(error){ return {kind:missing(error)?'missing':'invalid'} as const }
}
export const parseView = (text:string, expected:string):Read<View> => {
 try {
  const value:unknown=JSON.parse(text); if(!object(value)||!keys(value,['schema','target','revision','present','names','applied','generated'])) return {kind:'invalid'}
  if(value.schema!=='ajo.env.view/v1'||value.target!==expected||!target(value.target)||!id(value.revision)||typeof value.present!=='boolean'||typeof value.applied!=='boolean'||!integer(value.generated)||!Array.isArray(value.names)||value.names.length>64||!value.names.every(listed)||new Set(value.names).size!==value.names.length) return {kind:'invalid'}
  return {kind:'ok',record:value as View}
 } catch { return {kind:'invalid'} }
}
export const parseResult = (text:string, expectedId:string, expectedTarget:string):Read<Result> => {
 try {
  const value:unknown=JSON.parse(text); if(!object(value)||!keys(value,['schema','id','target','state','detail','generated','finished'])) return {kind:'invalid'}
  const states=['running','succeeded','failed','refused','interrupted']
  if(value.schema!=='ajo.env.result/v1'||value.id!==expectedId||value.target!==expectedTarget||!id(value.id)||!target(value.target)||!states.includes(String(value.state))||typeof value.detail!=='string'||!DETAILS.has(value.detail)||!integer(value.generated)||!Number.isSafeInteger(value.finished)||Number(value.finished)<0||(value.state==='running'?value.finished!==0:Number(value.finished)<=0)) return {kind:'invalid'}
  return {kind:'ok',record:value as Result}
 } catch { return {kind:'invalid'} }
}
export const view = (value:string):Read<View> => { const found=read(join(VIEWS,`${value}.json`),16_384); return found.kind==='text'?parseView(found.text,value):found }
export const result = (attempt:string,value:string):Read<Result> => { if(!id(attempt)||!target(value)) return {kind:'invalid'}; const found=read(join(RESULTS,`${attempt}.json`),4096); return found.kind==='text'?parseResult(found.text,attempt,value):found }
export const available = () => { try{return stat(REQUESTS).type==='directory'&&stat(VIEWS).type==='directory'&&stat(RESULTS).type==='directory'&&stat(FIFO).type==='fifo'}catch{return false} }

const unicode = (value:string) => { for(let index=0;index<value.length;index++){const code=value.charCodeAt(index);if(code>=0xd800&&code<=0xdbff){const next=value.charCodeAt(++index);if(!(next>=0xdc00&&next<=0xdfff))return false}else if(code>=0xdc00&&code<=0xdfff)return false}return true }
const secret = (value:string) => [...value].length>=32 && /\S/.test(value) && value!=='change-in-production' && value!=='your-secret-key'
export const validate = (request:RequestData, now:number) => {
 if(!/^\d+$/.test(request.actor)||!id(request.id)||!target(request.target)||!id(request.revision)||!Number.isSafeInteger(request.deadline)||request.deadline<=now||request.deadline>now+120||request.schema!=='ajo.env.request/v1'||request.set.length>64||request.remove.length>64) throw new TypeError('Invalid configuration request')
 const changed=[...request.set.map(row=>row.name),...request.remove]
 if(!changed.length||changed.length>64||new Set(changed).size!==changed.length||!request.remove.every(name)) throw new TypeError('Invalid configuration request')
 for(const row of request.set) if(!object(row)||!keys(row,['name','value'])||!name(row.name)||typeof row.value!=='string'||row.value.length===0||!unicode(row.value)||/[\0\r\n]/.test(row.value)||(row.name==='APP_SECRET'&&!secret(row.value))) throw new TypeError('Invalid configuration request')
}
const ascii = (text:string) => text.replace(/[\u007f-\uffff]/g, unit=>`\\u${unit.charCodeAt(0).toString(16).padStart(4,'0')}`)
export const encode = (request:RequestData, now:number) => { validate(request,now); const bytes=new TextEncoder().encode(ascii(JSON.stringify(request))+'\n'); if(bytes.length>65_536) throw new RangeError('Configuration request exceeds 64 KiB'); return bytes }
export const dispatch = (request:RequestData, now:number) => { const bytes=encode(request,now); if(!available()) throw new Error('Configuration operations are unavailable'); writeBytesCreate(join(REQUESTS,`${request.id}.json`),bytes); writePipe(FIFO,`ajo.env.request/v1\t${request.id}\t${request.target}\n`) }

const active=new Set<string>()
const channel={emit}
for(const directory of [VIEWS,RESULTS]) try { watchDirectory(directory,()=>{ for(const value of active) channel.emit(`app-config:${value}`) }) } catch { /* retried on next process start */ }
export const observe = (value:string) => { if(target(value)) active.add(value) }
