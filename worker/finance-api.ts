import {neon} from '@neondatabase/serverless';
import {json,body,getCookie,validConfig,InputError,type AuthConfig} from './admin-api.ts';
import {tokenHash} from './auth-crypto.ts';
type Data=Record<string,unknown>;
export type FinanceStore=(hash:string,tenant:string,action:string,data:Data)=>Promise<unknown>;
export function financeStore(connection:string):FinanceStore{const sql=neon(connection);return async(hash,tenant,action,data)=>(await sql`select tailo.v111_finance(${hash},${tenant}::uuid,${action},${JSON.stringify(data)}::jsonb) result`)[0].result}
const actions=['setup','summary','ledger','obligations','entry','reverse','receipt','bill_issue','bill_read','credit_notes'];
export async function handleFinance(request:Request,c:AuthConfig|null,store:FinanceStore|null){
 if(!validConfig(c)||!store)return json({error:'Finance module is not configured'},503);
 const url=new URL(request.url),m=url.pathname.match(/^\/api\/boutique\/finance\/([a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12})$/i);
 if(!m)return json({error:'Not found'},404);
 if(request.method!=='POST')return json({error:'Method not allowed'},405);
 if(url.origin!==c.APP_ORIGIN||request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Request origin not allowed'},403);
 const token=getCookie(request,'__Host-tailo-boutique-session');if(!token)return json({error:'Sign in required'},401);
 try{const d=await body(request),action=d.action;if(typeof action!=='string'||!actions.includes(action))throw new InputError('Invalid action.');
 return json(await store(await tokenHash(token),m[1],action,d));
 }catch(e){if(e instanceof InputError)return json({error:e.message},400);const code=e&&typeof e==='object'&&'code'in e?String(e.code):'',msg=e instanceof Error?e.message:'';
 if(code==='42501'&&e instanceof Error){if(e.message.includes('subscription_expired'))return json({error:'Subscription expired. Renew to start new business; existing work remains accessible.'},403);if(e.message.includes('subscription_feature_unavailable'))return json({error:'This plan does not allow new work in this module.'},403);if(e.message.includes('subscription_branch_limit'))return json({error:'Plan branch limit reached. Contact KiMis Digital.'},403)}
 if(['42501','28000'].includes(code))return json({error:'Permission required for this boutique, branch or action.'},403);
 if(code==='23505')return json({error:'Duplicate transaction. Refresh before retrying.'},409);
 const messages:Record<string,string>={invalid_dates:'Choose a date range of at most 367 days ending today or earlier.',invalid_entry:'Check the payment date, method and reference.',invalid_reversal:'A reversal cannot itself be reversed.',reason_required:'Enter a correction reason.',bill_not_issued:'No bill has been issued.',bill_not_eligible:'Confirm the order or enrollment, or record the shop payment before issuing a bill.'};
 if(['22023','22P02','23514','23503','23502','22003'].includes(code))return json({error:Object.entries(messages).find(([k])=>msg.includes(k))?.[1]||'Check entered finance details.'},400);
 return json({error:'Finance service temporarily unavailable'},503)}
}
