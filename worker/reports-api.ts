import {neon} from '@neondatabase/serverless';
import {json,body,getCookie,validConfig,InputError,type AuthConfig} from './admin-api.ts';
import {tokenHash} from './auth-crypto.ts';
export type ReportStore=(hash:string,tenant:string,action:string,data:Record<string,unknown>)=>Promise<unknown>;
export function reportStore(connection:string):ReportStore{const sql=neon(connection);return async(hash,tenant,action,data)=>(await sql`select tailo.v120_reports(${hash},${tenant}::uuid,${action},${JSON.stringify(data)}::jsonb) result`)[0].result}
export async function handleReports(request:Request,c:AuthConfig|null,store:ReportStore|null){
 if(!validConfig(c)||!store)return json({error:'Reporting service is not configured'},503);
 const url=new URL(request.url),m=url.pathname.match(/^\/api\/boutique\/reports\/([a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12})$/i);
 if(!m)return json({error:'Not found'},404);
 if(request.method!=='POST')return json({error:'Method not allowed'},405);
 if(url.origin!==c.APP_ORIGIN||request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Request origin not allowed'},403);
 const token=getCookie(request,'__Host-tailo-boutique-session');if(!token)return json({error:'Sign in required'},401);
 try{const d=await body(request),action=d.action;
 if(action!=='setup'&&action!=='report')throw new InputError('Invalid action');
 if(action==='report'&&!['deadlines','fees','stock','repeat'].includes(String(d.kind)))throw new InputError('Invalid report');
 return json(await store(await tokenHash(token),m[1],action,d));
 }catch(e){if(e instanceof InputError)return json({error:e.message},400);const code=e&&typeof e==='object'&&'code'in e?String(e.code):'';
 if(['42501','28000'].includes(code))return json({error:'Report or branch access required'},403);
 if(['22023','22P02','22007','22008','22003'].includes(code))return json({error:'Check report dates and filters'},400);
 return json({error:'Reporting service temporarily unavailable'},503)}
}
