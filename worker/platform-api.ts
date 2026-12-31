import {neon} from '@neondatabase/serverless';
import {json,body,getCookie,validConfig,InputError,type AuthConfig} from './admin-api.ts';
import {tokenHash} from './auth-crypto.ts';
type Data=Record<string,unknown>;
export type Portal='admin'|'boutique'|'student'|'customer';
export type PlatformStore=(portal:Portal,hash:string,scope:string,action:string,data:Data)=>Promise<unknown>;
export function platformStore(connection:string):PlatformStore{const sql=neon(connection);return async(portal,hash,scope,action,data)=>{
 const d=JSON.stringify(data);
 if(portal==='admin')return (await sql`select tailo.v119_admin(${hash},${action},${d}::jsonb) result`)[0].result;
 if(portal==='boutique')return (await sql`select tailo.v119_workspace(${hash},${scope}::uuid,${action},${d}::jsonb) result`)[0].result;
 if(portal==='student')return (await sql`select tailo.v119_student(${hash},${action},${d}::jsonb) result`)[0].result;
 return (await sql`select tailo.v119_customer(${hash},${scope},${action},${d}::jsonb) result`)[0].result;
}}
const base=['sessions','revoke_others'];
const actions:Record<Portal,string[]>={admin:[...base,'audit'],boutique:[...base,'audit','notice_settings','notice_save'],student:[...base,'notices','read_notice','read_all'],customer:[...base,'notices','read_notice','read_all']};
const cookies:Record<Portal,string>={admin:'__Host-tailo-session',boutique:'__Host-tailo-boutique-session',student:'__Host-tailo-learner-session',customer:'__Host-tailo-customer-session'};
export async function handlePlatform(request:Request,c:AuthConfig|null,store:PlatformStore|null){
 if(!validConfig(c)||!store)return json({error:'Platform service not configured'},503);
 const url=new URL(request.url),m=url.pathname.match(/^\/api\/(admin|boutique|student|customer)\/platform(?:\/([^/]+))?$/);
 if(!m)return json({error:'Not found'},404);
 const portal=m[1] as Portal,scope=m[2]||'';
 if((portal==='admin'||portal==='student')&&scope||portal==='boutique'&&!/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(scope)||portal==='customer'&&!/^[a-z0-9-]{3,80}$/.test(scope))return json({error:'Not found'},404);
 if(request.method!=='POST')return json({error:'Method not allowed'},405);
 if(url.origin!==c.APP_ORIGIN||request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Request origin not allowed'},403);
 const token=getCookie(request,cookies[portal]);if(!token)return json({error:'Sign in required'},401);
 try{
  const d=await body(request),action=d.action;if(typeof action!=='string'||!actions[portal].includes(action))throw new InputError('Invalid action');
  return json(await store(portal,await tokenHash(token),scope,action,d));
 }catch(e){
  if(e instanceof InputError)return json({error:e.message},400);
  const code=e&&typeof e==='object'&&'code'in e?String(e.code):'',msg=e instanceof Error?e.message:'';
  if(['42501','28000'].includes(code))return json({error:'Permission required or session expired. Sign in again if necessary.'},403);
  if(['22023','22P02','22007','22008','22003','23514'].includes(code))return json({error:msg.includes('settings_changed')?'Settings changed. Refresh before saving.':'Check the entered details and date range.'},400);
  return json({error:'Platform service temporarily unavailable'},503);
 }
}
