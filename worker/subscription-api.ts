import {neon} from '@neondatabase/serverless';
import {json,body,getCookie,validConfig,InputError,type AuthConfig} from './admin-api.ts';
import {tokenHash} from './auth-crypto.ts';
type Data=Record<string,unknown>;
export type SubscriptionStore=(hash:string,tenant:string|null,action:string,data:Data)=>Promise<unknown>;
export function subscriptionStore(connection:string,admin:boolean):SubscriptionStore{const sql=neon(connection);return async(hash,tenant,action,data)=>admin?(await sql`select tailo.v112_admin(${hash},${action},${JSON.stringify(data)}::jsonb) result`)[0].result:(await sql`select tailo.v112_boutique(${hash},${tenant}::uuid,${action},${JSON.stringify(data)}::jsonb) result`)[0].result}
const adminActions=['setup','detail','plan_save','assign','payment','template_save','notice_send'], boutiqueActions=['read','mark_read'];
export async function handleSubscription(request:Request,c:AuthConfig|null,store:SubscriptionStore|null,admin:boolean){
 if(!validConfig(c)||!store)return json({error:'Subscription module is not configured'},503);
 const url=new URL(request.url),m=url.pathname.match(/^\/api\/boutique\/subscription\/([a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12})$/i);
 if(admin?url.pathname!=='/api/admin/subscriptions':!m)return json({error:'Not found'},404);
 if(request.method!=='POST')return json({error:'Method not allowed'},405);
 if(url.origin!==c.APP_ORIGIN||request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Request origin not allowed'},403);
 const token=getCookie(request,admin?'__Host-tailo-session':'__Host-tailo-boutique-session');if(!token)return json({error:'Sign in required'},401);
 try{const d=await body(request),action=d.action;if(typeof action!=='string'||!(admin?adminActions:boutiqueActions).includes(action))throw new InputError('Invalid action.');
 return json(await store(await tokenHash(token),admin?null:m![1],action,d));
 }catch(e){if(e instanceof InputError)return json({error:e.message},400);const code=e&&typeof e==='object'&&'code'in e?String(e.code):'',msg=e instanceof Error?e.message:'';
 if(['42501','28000'].includes(code))return json({error:'Permission required for this action.'},403);
 if(code==='23505')return json({error:'Duplicate plan name or record. Refresh before retrying.'},409);
 const messages:Record<string,string>={invalid_plan:'Choose an active plan and valid limits.',trial_not_available:'Trial is available only for the first subscription and when the plan offers it.',invalid_payment:'Record valid confirmed payments/refunds within the subscription fee; non-cash and refunds require a reference.',invalid_template:'Choose an active notice template.',invalid_notice:'Check notice details.'};
 if(['22023','22P02','23514','23503','23502','22003'].includes(code))return json({error:Object.entries(messages).find(([k])=>msg.includes(k))?.[1]||'Check entered subscription details.'},400);
 return json({error:'Subscription service temporarily unavailable'},503)}
}
