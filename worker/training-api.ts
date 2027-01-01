import {neon} from '@neondatabase/serverless';
import {json,body,getCookie,validConfig,InputError,type AuthConfig} from './admin-api.ts';
import {tokenHash} from './auth-crypto.ts';
import {normalizePhone} from './customer-api.ts';
const uuid=(x:string)=>/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(x);
const actions=['setup','students','customers','student_save','student_status','courses','course_create','course_detail','course_save','course_publish','course_archive','course_revise','lesson_save','lesson_delete','batch_create','batch_list','eligible_students','enrollments','enroll','sessions','session_create','attendance_list','attendance_save','enrollment_detail','payment','extend','enrollment_status'];
export type TrainingStore=(hash:string,tenant:string,action:string,data:Record<string,unknown>)=>Promise<unknown>;
export function trainingStore(connection:string):TrainingStore{const sql=neon(connection);return async(hash,tenant,action,data)=>(await sql`select tailo.v106_training(${hash},${tenant}::uuid,${action},${JSON.stringify(data)}::jsonb) result`)[0].result}
export async function handleTraining(request:Request,c:AuthConfig|null,store:TrainingStore|null){
 if(!validConfig(c)||!store)return json({error:'Training module is not configured'},503);
 const url=new URL(request.url),m=url.pathname.match(/^\/api\/boutique\/training\/([^/]+)$/);
 if(!m||!uuid(m[1]))return json({error:'Not found'},404);
 if(request.method!=='POST')return json({error:'Method not allowed'},405);
 if(url.origin!==c.APP_ORIGIN||request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Request origin not allowed'},403);
 const token=getCookie(request,'__Host-tailo-boutique-session');if(!token)return json({error:'Sign in required'},401);
 try{const d=await body(request),action=d.action;if(typeof action!=='string'||!actions.includes(action))throw new InputError('Invalid action.');
 if(d.search!==undefined&&(typeof d.search!=='string'||d.search.length>200))throw new InputError('Search too long.');
 if(action==='student_save'&&!d.customerId){if(typeof d.phone!=='string'||typeof d.email!=='string'||typeof d.name!=='string')throw new InputError('Check student details.');d.phone=normalizePhone(d.phone);if(d.email&&!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(d.email))throw new InputError('Invalid email.')}
 return json(await store(await tokenHash(token),m[1],action,d));
 }catch(e){if(e instanceof InputError)return json({error:e.message},400);
 const code=e&&typeof e==='object'&&'code' in e?String(e.code):'',msg=e instanceof Error?e.message:'';
 if(code==='42501'&&e instanceof Error){if(e.message.includes('subscription_expired'))return json({error:'Subscription expired. Renew to start new business; existing work remains accessible.'},403);if(e.message.includes('subscription_feature_unavailable'))return json({error:'This plan does not allow new work in this module.'},403);if(e.message.includes('subscription_branch_limit'))return json({error:'Plan branch limit reached. Contact KiMis Digital.'},403)}
 if(['28000','42501'].includes(code))return json({error:'You do not have permission for this boutique, branch or action.'},403);
 if(code==='23505')return json({error:'This record already exists. A student cannot enroll twice in the same course version; only one draft version is allowed.'},409);
 const messages:Record<string,string>={consent_required:'Confirm the student has authorized recording their details.',draft_exists:'Edit the existing draft version.',published_immutable:'Published course versions cannot be changed. Create a revision.',lesson_required:'Add at least one lesson before publishing.',quiz_exists:'Remove the draft quiz before changing the assessment type.',lesson_assets_exist:'Remove draft materials and quiz configuration before deleting the lesson.',upload_pending:'Finish or clean up pending media or course materials first.',media_exists:'Remove the draft video and its preview before deleting or changing the lesson type.',video_not_configured:'Finish pending uploads and upload a valid full MP4 and the configured separate preview before publishing.',batch_not_allowed:'Batches are available for published offline, live or hybrid courses.',invalid_batch:'Select a valid batch and an access start date within its dates.',batch_full:'This batch is full.',invalid_access_date:'Select an access start date.',invalid_discount:'Check the discount or request owner approval.',fee_changed:'Course fee changed. Refresh and retry.',invalid_payment:'Check amount, remaining balance and payment reference. Refunds require a reason.',invalid_extension:'Choose a later access expiry date and enter a reason.',invalid_enrollment_status:'A cancelled enrollment cannot reopen. Refund actual receipts before cancellation and enter a reason.',invalid_session_date:'The session date must fall within the batch dates.',attendance_not_allowed:'Attendance is only available for eligible enrolled students on or after the class date.'};
 if(['22023','22P02','22007','22008','23514','23503','23502','22003'].includes(code))return json({error:Object.entries(messages).find(([k])=>msg.includes(k))?.[1]||'Check the training details and entered values.'},400);
 return json({error:'Training service temporarily unavailable'},503)}
}
