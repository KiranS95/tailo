import {neon} from '@neondatabase/serverless';
import {json,body,getCookie,validConfig,InputError,type AuthConfig} from './admin-api.ts';
import {tokenHash} from './auth-crypto.ts';
const uuid=(x:string)=>/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(x);
const actions=['setup','service_save','policy_save','customers','members','list','create','detail','confirm','payment','readiness','advance','cancel'];
export type OrderStore=(hash:string,tenant:string,action:string,data:Record<string,unknown>)=>Promise<unknown>;
export function orderStore(connection:string):OrderStore{const sql=neon(connection);return async(hash,tenant,action,data)=>(await sql`select tailo.v105_orders(${hash},${tenant}::uuid,${action},${JSON.stringify(data)}::jsonb) result`)[0].result}
export async function handleOrders(request:Request,c:AuthConfig|null,store:OrderStore|null){
 if(!validConfig(c)||!store)return json({error:'Order module is not configured'},503);
 const url=new URL(request.url),m=url.pathname.match(/^\/api\/boutique\/orders\/([^/]+)$/);
 if(!m||!uuid(m[1]))return json({error:'Not found'},404);
 if(request.method!=='POST')return json({error:'Method not allowed'},405);
 if(url.origin!==c.APP_ORIGIN||request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Request origin not allowed'},403);
 const token=getCookie(request,'__Host-tailo-boutique-session');if(!token)return json({error:'Sign in required'},401);
 try{const d=await body(request),action=d.action;if(typeof action!=='string'||!actions.includes(action))throw new InputError('Invalid action.');
 if(d.search!==undefined&&(typeof d.search!=='string'||d.search.length>200))throw new InputError('Search too long.');
 return json(await store(await tokenHash(token),m[1],action,d));
 }catch(e){if(e instanceof InputError)return json({error:e.message},400);
 const code=e&&typeof e==='object'&&'code' in e?String(e.code):'',msg=e instanceof Error?e.message:'';
 if(code==='42501'&&e instanceof Error){if(e.message.includes('subscription_expired'))return json({error:'Subscription expired. Renew to start new business; existing work remains accessible.'},403);if(e.message.includes('subscription_feature_unavailable'))return json({error:'This plan does not allow new work in this module.'},403);if(e.message.includes('subscription_branch_limit'))return json({error:'Plan branch limit reached. Contact KiMis Digital.'},403)}
 if(['28000','42501'].includes(code))return json({error:'You do not have permission for this boutique, branch or action.'},403);
 if(code==='23505')return json({error:'Duplicate request or conflicting reference. Refresh before retrying.'},409);
 const messages:Record<string,string>={price_changed:'Service price changed. Close this form and create the order again using current prices.',capacity_exceeded:'Capacity is full for this date. Select another date.',readiness_required:'Complete the required fabric, design, measurement and advance checklist.',advance_required:'Record the required advance before confirmation.',invalid_due_date:'Check the promised date and minimum lead days.',measurement_mismatch:'Choose a matching measurement for this family member and service.',invalid_payment:'Check amount, balance and payment reference. Refunds require a reason.',invalid_transition:'Confirm the order and refresh its current stage.',invalid_discount:'Discount cannot exceed the order value.',already_started:'Readiness cannot be changed after stitching starts.',cancel_not_allowed:'Only the owner may cancel an unstarted order with zero net payments and a reason.',order_cancelled:'This order is cancelled.',invalid_policy:'Check the capacity, stages and payment policy.',service_inactive:'Choose an active stitching service.'};
 if(['22023','22P02','22007','22008','23514','23503','23502','22003'].includes(code))return json({error:Object.entries(messages).find(([k])=>msg.includes(k))?.[1]||'Check the order details and entered values.'},400);
 return json({error:'Order service temporarily unavailable'},503)}
}
