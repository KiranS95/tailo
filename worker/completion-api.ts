import {neon} from '@neondatabase/serverless';
import {json,getCookie,validConfig,body,InputError,type AuthConfig} from './admin-api.ts';
import {tokenHash} from './auth-crypto.ts';
type Data=Record<string,unknown>;
const uuid=(v:string)=>/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
export interface CompletionStore {manage(token:string,tenant:string,action:string,data:Data):Promise<unknown>;student(token:string,action:string,data:Data):Promise<unknown>;verify(id:string):Promise<unknown>}
export function completionStore(connection:string):CompletionStore{
 const sql=neon(connection);
 return {async manage(t,b,a,d){return (await sql`select tailo.v114_manage(${t},${b}::uuid,${a},${JSON.stringify(d)}::jsonb) result`)[0].result},
 async student(t,a,d){return (await sql`select tailo.v114_student(${t},${a},${JSON.stringify(d)}::jsonb) result`)[0].result},
 async verify(id){return (await sql`select tailo.v114_verify(${id}::uuid) result`)[0].result}};
}
const messages:Record<string,string>={upload_pending:'A practical upload is pending. Refresh or ask your boutique to clean up the unfinished upload.',quiz_automatic_only:'This assessment is an automatically graded quiz.',policy_changed:'Completion criteria changed. Refresh and try again.',certificate_ineligible:'Certificate criteria are not met, or the policy changed. Refresh and review.',certificate_active:'An active certificate exists. Revoke it before changing the assessment.',certificate_changed:'Certificate status changed. Refresh.',submission_changed:'Submission status changed. Refresh and review the latest attempt.',invalid_grade:'Enter a score from 0 to 100 and required feedback.',reason_required:'Enter a reason.',invalid_submission:'Enter your response (maximum 10,000 characters).'};
function fail(e:unknown){if(e instanceof InputError)return json({error:e.message},400);const code=e&&typeof e==='object'&&'code' in e?String(e.code):'',m=e instanceof Error?e.message:'';
 if(['42501','28000'].includes(code))return json({error:'Access denied. Check your enrollment or boutique permissions.'},403);
 if(['22023','22P02','23505','23514','23503','23502','22001','22003'].includes(code))return json({error:Object.entries(messages).find(([k])=>m.includes(k))?.[1]||'Invalid details.'},400);
 return json({error:'Completion service temporarily unavailable.'},503)}
export async function handleCompletion(request:Request,c:AuthConfig|null,s:CompletionStore|null){
 const url=new URL(request.url),path=url.pathname;
 if(!s)return json({error:'Completion service unavailable'},503);
 try{
 const pub=path.match(/^\/api\/certificate\/([^/]+)$/);
 if(pub){if(request.method!=='GET')return json({error:'Method not allowed'},405);if(!uuid(pub[1]))return json({error:'Certificate not found'},404);const v=await s.verify(pub[1]);return v?json(v):json({error:'Certificate not found'},404)}
 if(!validConfig(c)||url.origin!==c.APP_ORIGIN)return json({error:'Completion service not configured'},503);
 if(request.method!=='POST')return json({error:'Method not allowed'},405);
 if(request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Invalid origin'},403);
 const owner=path.match(/^\/api\/boutique\/completion\/([^/]+)$/);
 if(owner){if(!uuid(owner[1]))return json({error:'Not found'},404);const t=getCookie(request,'__Host-tailo-boutique-session');if(!t)return json({error:'Sign in required'},401);const d=await body(request);if(typeof d.action!=='string'||!['policy','policy_save','review','grade','return','manual_review','approval','issue','revoke'].includes(d.action))throw new InputError('Invalid action');return json(await s.manage(await tokenHash(t),owner[1],d.action,d))}
 if(path==='/api/student/completion'){const t=getCookie(request,'__Host-tailo-learner-session');if(!t)return json({error:'Sign in required'},401);const d=await body(request);if(typeof d.action!=='string'||!['summary','submit'].includes(d.action))throw new InputError('Invalid action');return json(await s.student(await tokenHash(t),d.action,d))}
 return json({error:'Not found'},404);
 }catch(e){return fail(e)}
}
