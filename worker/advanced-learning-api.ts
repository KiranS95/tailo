import {neon} from '@neondatabase/serverless';
import {json,getCookie,validConfig,body,InputError,type AuthConfig} from './admin-api.ts';
import {tokenHash} from './auth-crypto.ts';
import type {MediaBucket} from './learner-api.ts';
type Data=Record<string,unknown>;
const uuid=(v:string)=>/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
const keyValid=(v:unknown)=>typeof v==='string'&&/^training\/files\/[0-9a-f-]{36}\/[0-9a-f-]{36}$/.test(v);
const MAX=5*1024*1024;
export interface AdvancedLearningStore {manage(t:string,b:string,a:string,d:Data):Promise<any>;student(t:string,a:string,d:Data):Promise<any>}
export function advancedLearningStore(connection:string):AdvancedLearningStore {
 const sql=neon(connection);return {
  async manage(t,b,a,d){return (await sql`select tailo.v117_manage(${t},${b}::uuid,${a},${JSON.stringify(d)}::jsonb) result`)[0].result},
  async student(t,a,d){return (await sql`select tailo.v117_student(${t},${a},${JSON.stringify(d)}::jsonb) result`)[0].result}
 };
}
const errors:Record<string,string>={
 quota_exceeded:'Shared private learning storage quota reached. Contact the platform administrator.',
 file_limit:'Maximum five course materials per lesson.',
 invalid_file:'Choose a PDF, JPEG or PNG file up to 5 MiB.',
 upload_pending:'An upload or deletion is pending. Refresh and finish cleanup before retrying.',
 invalid_quiz:'Check questions, choices, answer key and attempt limit.',
 invalid_quiz_answers:'Choose exactly one answer for every question.',
 quiz_changed:'Quiz changed. Refresh before editing.',
 quiz_attempt_limit:'This quiz is graded or its attempt limit has been reached. Contact your trainer.',
 quiz_automatic_only:'This assessment uses automatic quiz grading.',
 invalid_meeting:'Choose a future session time on its scheduled date and an HTTPS Google Meet, Zoom or Microsoft Teams link.',
 meeting_changed:'Meeting changed. Refresh and retry.',
 reason_required:'Enter a reason.',
 template_changed:'Certificate template changed. Refresh.',
 invalid_template:'Check certificate title, style and signatory details.',
 certificate_active:'An active certificate has locked assessment changes.',
 submission_changed:'Submission changed. Refresh before sending another attempt.',
};
function fail(e:unknown){if(e instanceof InputError)return json({error:e.message},400);const code=e&&typeof e==='object'&&'code'in e?String(e.code):'',msg=e instanceof Error?e.message:'';
 if(['28000','42501'].includes(code))return json({error:'Access denied. Check the boutique, branch, course or enrollment.'},403);
 if(['22023','22P02','23505','23514','23503','23502','22001','22003','22007','22008'].includes(code))return json({error:Object.entries(errors).find(([k])=>msg.includes(k))?.[1]||'Check the entered details.'},400);
 return json({error:'Advanced learning service temporarily unavailable.'},503);
}
async function form(request:Request){
 const contentType=request.headers.get('Content-Type')||'';
 if(!contentType.toLowerCase().startsWith('multipart/form-data;')||!request.body)throw new InputError('Choose a file.');
 const max=MAX+65536;
 if(Number(request.headers.get('Content-Length'))>max)throw new InputError('Maximum file size is 5 MiB.');
 const reader=request.body.getReader(),chunks:Uint8Array[]=[];let size=0;
 try{for(;;){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>max){await reader.cancel();throw new InputError('Maximum file size is 5 MiB.')}chunks.push(value)}}finally{reader.releaseLock()}
 const bytes=new Uint8Array(size);let p=0;for(const c of chunks){bytes.set(c,p);p+=c.length}
 try{return await new Response(bytes,{headers:{'Content-Type':contentType}}).formData()}catch{throw new InputError('Invalid upload form.')}
}
function textField(data:FormData,k:string,max:number){const v=data.get(k);if(typeof v!=='string'||v.length>max||data.getAll(k).length!==1)throw new InputError('Invalid upload details.');return v}
export function fileType(bytes:ArrayBuffer,mime:string,name:string){
 const b=new Uint8Array(bytes);if(b.length<8||b.length>MAX||!name||name.length>160||/[\u0000-\u001f\u007f/\\]/.test(name))throw new InputError('Invalid file name or size.');
 const match=(start:number,signature:number[])=>signature.every((x,i)=>b[start+i]===x);
 const tail=new TextDecoder().decode(b.subarray(Math.max(0,b.length-2048)));
 if(mime==='application/pdf'&&/\.pdf$/i.test(name)&&match(0,[37,80,68,70,45])&&/%%EOF[\u0009\u000a\u000d\u0020]*$/.test(tail))return mime;
 if(mime==='image/jpeg'&&/\.jpe?g$/i.test(name)&&match(0,[255,216,255])&&match(b.length-2,[255,217]))return mime;
 if(mime==='image/png'&&/\.png$/i.test(name)&&match(0,[137,80,78,71,13,10,26,10])&&match(b.length-8,[73,69,78,68,174,66,96,130]))return mime;
 throw new InputError('Choose a genuine PDF, JPEG or PNG file with the correct extension.');
}
async function readUpload(request:Request){
 const d=await form(request),file=d.get('file');
 if(!(file instanceof File)||d.getAll('file').length!==1||file.size<1||file.size>MAX)throw new InputError('Choose one file up to 5 MiB.');
 const bytes=await file.arrayBuffer(),name=file.name.trim(),mime=fileType(bytes,file.type,name);
 return {d,bytes,name,mime};
}
type Call=(a:string,d:Data)=>Promise<any>;
async function removeObject(bucket:MediaBucket,call:Call,action:string,done:string,data:Data){
 const result=await call(action,data);if(!keyValid(result?.key))throw Error('Invalid object reference');
 await bucket.delete(result.key);await call(done,data);
}
async function upload(request:Request,bucket:MediaBucket,call:Call,lessonId:string,student:boolean,enrollmentId?:string) {
 const {d,bytes,name,mime}=await readUpload(request);
 const fileId=crypto.randomUUID(),prefix=student?'submission':'material';
 const payload:Data={fileId,lessonId,name,mime,bytes:bytes.byteLength};
 if(student){const submissionId=textField(d,'submissionId',36);if(!uuid(submissionId))throw new InputError('Invalid submission identifier.');const response=textField(d,'response',10000).trim();if(!response)throw new InputError('Describe your practical work.');Object.assign(payload,{enrollmentId,submissionId,response})}
 const reserved=await call(prefix+'_reserve',payload);
 if(!keyValid(reserved?.key))throw Error('Invalid object reference');
 try{await bucket.put(reserved.key,bytes);await call(prefix+'_ready',payload)}
 catch(e){ // Only delete after DB confirms this file is still pending. Never remove a committed object on an uncertain response.
  try{await removeObject(bucket,call,prefix+'_abort',student?'submission_deleted':'material_deleted',payload)}catch{/* Retain metadata for authorized cleanup. */}
  throw e;
 }
 return json({ok:true,fileId});
}
async function download(request:Request,bucket:MediaBucket,info:any){
 if(!keyValid(info?.key)||!Number.isSafeInteger(info.bytes)||info.bytes<1||info.bytes>MAX||typeof info.name!=='string')throw Error('Invalid object reference');
 const head=await bucket.head(info.key);if(!head||head.size!==info.bytes)return json({error:'File unavailable'},404);
 const name=info.name.replace(/[^A-Za-z0-9_. -]/g,'_').slice(0,160)||'attachment';
 const headers=new Headers({'Content-Type':'application/octet-stream','Content-Disposition':"attachment; filename=\""+name+"\"; filename*=UTF-8''"+encodeURIComponent(info.name).replace(/['()*]/g,c=>'%'+c.charCodeAt(0).toString(16).toUpperCase()),'Content-Length':String(info.bytes),'Cache-Control':'private, no-store','X-Content-Type-Options':'nosniff','Cross-Origin-Resource-Policy':'same-origin','Referrer-Policy':'no-referrer','Content-Security-Policy':"sandbox; default-src 'none'",'X-Robots-Tag':'noindex, nofollow'});
 if(request.method==='HEAD')return new Response(null,{headers});
 const file=await bucket.get(info.key);if(!file||file.size!==info.bytes)return json({error:'File unavailable'},404);
 return new Response(file.body,{headers});
}
export async function handleAdvancedLearning(request:Request,c:AuthConfig|null,s:AdvancedLearningStore|null,bucket:MediaBucket|null){
 const url=new URL(request.url),path=url.pathname,method=request.method;
 if(!s||!validConfig(c)||url.origin!==c.APP_ORIGIN)return json({error:'Advanced learning is not configured.'},503);
 if(method==='POST'&&request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Invalid origin'},403);
 try{
 const owner=path.match(/^\/api\/boutique\/advanced-learning\/([^/]+)(?:\/(material|file|delete|cleanup)\/([^/]+))?$/);
 const learner=path.match(/^\/api\/student\/advanced-learning(?:\/(submission|file)\/([^/]+)\/([^/]+))?$/);
 if(!owner&&!learner)return json({error:'Not found'},404);
 const student=!!learner,token=getCookie(request,student?'__Host-tailo-learner-session':'__Host-tailo-boutique-session');
 if(!token)return json({error:'Sign in required'},401);
 const hash=await tokenHash(token);
 if(owner&&(!uuid(owner[1])||(owner[3]&&!uuid(owner[3])))||learner&&learner[2]&&(!uuid(learner[2])||!uuid(learner[3])))return json({error:'Not found'},404);
 const call:Call=student?(a,d)=>s.student(hash,a,d):(a,d)=>s.manage(hash,owner![1],a,d);
 const kind=student?learner![1]:owner![2];
 if(!kind){
  if(method!=='POST')return json({error:'Method not allowed'},405);
  const d=await body(request),actions=student?['lesson_assets','quiz_get','quiz_submit','schedule']:['course_assets','quiz_get','quiz_save','quiz_delete','template_get','template_save','batch_schedule','meeting_save','meeting_cancel','report'];
  if(typeof d.action!=='string'||!actions.includes(d.action))throw new InputError('Invalid action');
  const result=await call(d.action,d);
  return json(d.action==='course_assets'?{...result,storageConfigured:!!bucket}:result);
 }
 if(!bucket)return json({error:'Private R2 storage is not configured.'},503);
 if(kind==='file'&&['GET','HEAD'].includes(method))return await download(request,bucket,await call('file_download',student?{enrollmentId:learner![2],fileId:learner![3]}:{fileId:owner![3]}));
 if(method!=='POST')return json({error:'Method not allowed'},405);
 if(kind==='material')return await upload(request,bucket,call,owner![3],false);
 if(kind==='submission')return await upload(request,bucket,call,learner![3],true,learner![2]);
 if(kind==='delete'||kind==='cleanup'){await removeObject(bucket,call,kind==='delete'?'material_delete':'submission_cleanup',kind==='delete'?'material_deleted':'submission_cleaned',{fileId:owner![3]});return json({ok:true})}
 return json({error:'Not found'},404);
 }catch(e){return fail(e)}
}
