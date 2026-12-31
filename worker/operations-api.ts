import {neon} from '@neondatabase/serverless';
import {json,getCookie,validConfig,body,InputError,type AuthConfig} from './admin-api.ts';
import {tokenHash} from './auth-crypto.ts';
type Data=Record<string,unknown>;
const uuid=(s:string)=>/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(s);
export interface OpsStore {manage(t:string,b:string,a:string,d:Data):Promise<unknown>;admin(t:string,a:string,d:Data):Promise<unknown>;brand(slug:string):Promise<unknown>}
export function operationsStore(connection:string):OpsStore{
 const sql=neon(connection);
 return {async manage(t,b,a,d){return (await sql`select tailo.v115_manage(${t},${b}::uuid,${a},${JSON.stringify(d)}::jsonb) result`)[0].result},
 async admin(t,a,d){return (await sql`select tailo.v115_admin(${t},${a},${JSON.stringify(d)}::jsonb) result`)[0].result},
 async brand(slug){return (await sql`select tailo.v115_brand_public(${slug}) result`)[0].result}};
}
const reasons:Record<string,string>={branding_changed:'Branding changed. Refresh before saving.',invalid_image:'Use a valid compressed JPEG image.',master_changed:'Template changed. Refresh before using it.',service_exists:'A service with this name already exists. Edit it in Stitching settings.',invalid_import:'Use 1–30 valid CSV data rows.',import_invalid:'Rows failed validation or changed after preview. Preview again.',preview_required:'Preview the same file before importing.',import_conflict:'This import ID was used for different rows. Start a new preview.',ticket_changed:'Ticket status changed. Refresh and review.',invalid_ticket_transition:'This status change is not allowed.',subscription:'Subscription does not permit this new work.'};
export async function handleOperations(request:Request,c:AuthConfig|null,s:OpsStore|null){
 if(!s)return json({error:'Operations service unavailable'},503);
 const url=new URL(request.url),path=url.pathname;
 try{
 const publicBrand=path.match(/^\/api\/storefront\/brand\/([a-z0-9-]{3,80})$/);
 if(publicBrand){if(request.method!=='GET')return json({error:'Method not allowed'},405);return json(await s.brand(publicBrand[1]));}
 if(!validConfig(c)||url.origin!==c.APP_ORIGIN)return json({error:'Operations not configured'},503);
 if(request.method!=='POST')return json({error:'Method not allowed'},405);
 if(request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Invalid origin'},403);
 const admin=path==='/api/admin/operations',owner=path.match(/^\/api\/boutique\/operations\/([^/]+)$/);
 if(!admin&&(!owner||!uuid(owner[1])))return json({error:'Not found'},404);
 const token=getCookie(request,admin?'__Host-tailo-session':'__Host-tailo-boutique-session');
 if(!token)return json({error:'Sign in required'},401);
 const d=await body(request),actions=admin?['masters','master_save','tickets','ticket_detail','ticket_reply']:['branding','branding_save','branding_asset','masters','master_copy','import_preview','import_commit','import_history','tickets','ticket_new','ticket_detail','ticket_reply'];
 if(typeof d.action!=='string'||!actions.includes(d.action))throw new InputError('Invalid action');
 return json(admin?await s.admin(await tokenHash(token),d.action,d):await s.manage(await tokenHash(token),owner![1],d.action,d));
 }catch(e){
 if(e instanceof InputError)return json({error:e.message},400);
 const code=e&&typeof e==='object'&&'code' in e?String(e.code):'',m=e instanceof Error?e.message:'';
 if(['42501','28000'].includes(code))return json({error:'Access denied or subscription does not permit this action.'},403);
 if(['22023','22P02','23505','23514','23503','23502','22001','22003','22021'].includes(code))return json({error:Object.entries(reasons).find(([k])=>m.includes(k))?.[1]||'Invalid details. Review the fields and try again.'},400);
 return json({error:'Operations service temporarily unavailable'},503);
 }
}
