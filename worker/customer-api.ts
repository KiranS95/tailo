import {neon} from '@neondatabase/serverless';
import {json,body,getCookie,validConfig,InputError,type AuthConfig} from './admin-api.ts';
import {tokenHash} from './auth-crypto.ts';
const uuid=(v:unknown):v is string=>typeof v==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(v);
const str=(v:unknown,max:number,min=0):v is string=>typeof v==='string'&&v.length<=max&&v.trim().length>=min;
const actions=['list','detail','history','customer_save','customer_status','family_save','templates','template_save','template_status','template_history','measurement_save'];
export type CustomerStore=(hash:string,tenant:string,action:string,data:Record<string,unknown>)=>Promise<unknown>;
export function customerStore(connection:string):CustomerStore {
 const sql=neon(connection);
 return async (hash,tenant,action,data)=>(await sql`select tailo.v104_customers(${hash},${tenant}::uuid,${action},${JSON.stringify(data)}::jsonb) result`)[0].result;
}
export function normalizePhone(value:string){
 let s=value.trim().replace(/[ ()-]/g,'');
 if(/^\d{10}$/.test(s))s='+91'+s;
 if(s!==''&&!/^\+[1-9]\d{7,14}$/.test(s))throw new InputError('Enter a 10-digit Indian number or the full international number with country code.');
 return s;
}
function validate(action:string,d:Record<string,unknown>){
 if(action==='customer_save'){
  if((d.customerId!==null&&!uuid(d.customerId))||!uuid(d.branchId)||!str(d.name,200,1)||!str(d.phone,40)||!str(d.email,254)||!str(d.address,1000)||typeof d.consent!=='boolean')throw new InputError('Check customer details.');
  d.phone=normalizePhone(d.phone);
  if(d.email&&!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(d.email))throw new InputError('Invalid email.');
 }
 if(['detail','history','customer_status','family_save','measurement_save'].includes(action)&&!uuid(d.customerId))throw new InputError('Customer required.');
 if(action==='family_save'&&((d.familyId!==null&&!uuid(d.familyId))||!str(d.name,200,1)||typeof d.relationship!=='string'||typeof d.active!=='boolean'))throw new InputError('Check family member details.');
 if(action==='measurement_save'&&(!uuid(d.familyId)||!uuid(d.templateVersionId)||!str(d.measuredOn,10,10)||!/^\d{4}-\d{2}-\d{2}$/.test(d.measuredOn)||!str(d.notes,2000)||!d.readings||typeof d.readings!=='object'||Array.isArray(d.readings)||Object.keys(d.readings).length>50||!Object.values(d.readings).every(n=>typeof n==='number'&&Number.isFinite(n))))throw new InputError('Check measurement details.');
 if(action==='template_save'&&d.preset==null&&((d.id!==null&&!uuid(d.id))||!str(d.code,40,1)||!str(d.nameEn,100,1)||!str(d.nameKn,100,1)||!Array.isArray(d.fields)||d.fields.length<1||d.fields.length>50))throw new InputError('Check template details.');
 if(['template_status','template_history'].includes(action)&&!uuid(d.id))throw new InputError('Template required.');
 if(action==='list'&&(!str(d.search??'',200)||!Number.isInteger(d.offset??0)))throw new InputError('Invalid search.');
 if(action==='history'&&((d.familyId!==null&&!uuid(d.familyId))||!Number.isInteger(d.offset??0)))throw new InputError('Invalid history filter.');
}
export async function handleCustomers(request:Request,c:AuthConfig|null,store:CustomerStore|null){
 if(!validConfig(c)||!store)return json({error:'Customer module is not configured'},503);
 const url=new URL(request.url),match=url.pathname.match(/^\/api\/boutique\/customers\/([^/]+)$/);
 if(!match||!uuid(match[1]))return json({error:'Not found'},404);
 if(request.method!=='POST')return json({error:'Method not allowed'},405);
 if(url.origin!==c.APP_ORIGIN||request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Request origin not allowed'},403);
 const token=getCookie(request,'__Host-tailo-boutique-session');if(!token)return json({error:'Sign in required'},401);
 try{
  const d=await body(request),action=d.action;if(typeof action!=='string'||!actions.includes(action))throw new InputError('Invalid action.');
  validate(action,d);
  return json(await store(await tokenHash(token),match[1],action,d));
 }catch(e){
  if(e instanceof InputError)return json({error:e.message},400);
  const code=e&&typeof e==='object'&&'code' in e?String(e.code):'';
  const msg=e instanceof Error?e.message:'';
 if(code==='42501'&&e instanceof Error){if(e.message.includes('subscription_expired'))return json({error:'Subscription expired. Renew to start new business; existing work remains accessible.'},403);if(e.message.includes('subscription_feature_unavailable'))return json({error:'This plan does not allow new work in this module.'},403);if(e.message.includes('subscription_branch_limit'))return json({error:'Plan branch limit reached. Contact KiMis Digital.'},403)}
  if(code==='28000'||code==='42501')return json({error:'You do not have access to this customer, branch or action.'},403);
  if(code==='40001')return json({error:'Template changed. Reload the latest version and try again.'},409);
  if(code==='23505')return json({error:'That template code already exists.'},409);
  if(['22023','22P02','22007','22008','23514','23503'].includes(code)){
   const m:Record<string,string>={consent_required:'Record customer consent before saving family members or measurements.',required_measurement:'All required measurements must be entered.',measurement_out_of_range:'Measurement is outside the configured bounds or precision.',invalid_field_definition:'Check field codes, labels and required settings.',invalid_field_bounds:'Check minimum, maximum and decimal precision.',invalid_measurement_date:'Measurement date cannot be in the future.',customer_inactive:'Reactivate the customer before adding details.'};
   return json({error:Object.entries(m).find(([k])=>msg.includes(k))?.[1]||'Invalid customer, template or measurement data.'},400);
  }
  return json({error:'Customer service temporarily unavailable'},503);
 }
}
