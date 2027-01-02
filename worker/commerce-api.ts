import {neon} from '@neondatabase/serverless';
import {json,body,getCookie,validConfig,InputError,type AuthConfig} from './admin-api.ts';
import {tokenHash} from './auth-crypto.ts';
type Data=Record<string,unknown>;
export type CommerceStore=(hash:string,tenant:string,action:string,data:Data)=>Promise<unknown>;
export function commerceStore(connection:string):CommerceStore{const sql=neon(connection);return async(hash,tenant,action,data)=>(await sql`select tailo.v118_commerce(${hash},${tenant}::uuid,${action},${JSON.stringify(data)}::jsonb) result`)[0].result}
const actions=['setup','supplier_list','supplier_save','purchase_list','supplier_summary','purchase_receive','purchase_receive_converted','purchase_detail','supplier_pay','supplier_return','cash_read','cash_close','billing_save','shop_return'];
export async function handleCommerce(request:Request,c:AuthConfig|null,store:CommerceStore|null){
 if(!validConfig(c)||!store)return json({error:'Commerce module is not configured'},503);
 const url=new URL(request.url),m=url.pathname.match(/^\/api\/boutique\/commerce\/([a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12})$/i);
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
 const messages:Record<string,string>={invalid_dates:'Choose today or an earlier date.',invalid_purchase:'Use today’s receipt date, valid due date, unique supplier document and at least one line.',invalid_purchase_line:'Check stock quantity, active SKU and purchase-unit price.',invalid_purchase_conversion:'Check purchase unit, package count and actual received stock quantity. Refresh if the stock unit changed.',invalid_supplier_payment:'Use a positive amount within the outstanding balance and verified reference.',invalid_return:'Select eligible quantities and provide the return reason and any required refund reference.',return_quantity_unavailable:'Returned quantity exceeds the remaining original quantity or available unreserved stock.',return_amount_changed:'The calculated credit or refund has changed. Refresh and review before recording.',cash_changed:'New transactions or close revisions exist. Refresh and review.',cash_reason_required:'Check opening/count amounts; explain a difference or revised close.'};
 if(['22023','22P02','23514','23503','23502','22003'].includes(code))return json({error:Object.entries(messages).sort(([a],[b])=>b.length-a.length).find(([k])=>msg.includes(k))?.[1]||'Check entered purchase, return or cash details.'},400);
 return json({error:'Commerce service temporarily unavailable'},503)}
}
