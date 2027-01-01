import {neon} from '@neondatabase/serverless';
import {json,redirect,cookie,getCookie,validConfig,body,InputError,type AuthConfig} from './admin-api.ts';
import {base64url,sha256,tokenHash,randomToken,verifiedGoogleIdentity} from './auth-crypto.ts';
const SESSION='__Host-tailo-learner-session',OAUTH='__Host-tailo-learner-oauth';
const uuid=(v:string)=>/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
type Data=Record<string,unknown>;
export interface MediaBucket {put(key:string,value:ArrayBuffer):Promise<unknown>;head(key:string):Promise<{size:number}|null>;get(key:string,opts?:{range:{offset:number;length:number}}):Promise<{body:ReadableStream;size:number}|null>;delete(key:string):Promise<void>}
export interface LearnerStore {start(a:string,b:string,c:string,d:string):Promise<void>;consume(a:string,b:string):Promise<{verifier:string;nonce:string}|null>;begin(a:string,b:string,c:string,d:string):Promise<boolean>;logout(a:string):Promise<void>;manage(a:string,b:string,c:string,d:Data):Promise<any>;learner(a:string|null,b:string,c:Data):Promise<any>}
export function learnerStore(connection:string):LearnerStore {
 const sql=neon(connection);return {
 async start(a,b,c,d){await sql`select tailo.v107_oauth_start(${a},${b},${c},${d})`},
 async consume(a,b){return (await sql`select tailo.v107_oauth_consume(${a},${b}) result`)[0].result},
 async begin(a,b,c,d){return (await sql`select tailo.v107_begin(${a},${b},${c},${d}) result`)[0].result===true},
 async logout(a){await sql`select tailo.v107_logout(${a})`},
 async manage(a,b,c,d){return (await sql`select tailo.v107_manage(${a},${b}::uuid,${c},${JSON.stringify(d)}::jsonb) result`)[0].result},
 async learner(a,b,c){return (await sql`select tailo.v107_learner(${a},${b},${JSON.stringify(c)}::jsonb) result`)[0].result}};
}
function failure(e:unknown){if(e instanceof InputError)return json({error:e.message},400);const code=e&&typeof e==='object'&&'code'in e?String(e.code):'',msg=e instanceof Error?e.message:'';
 if(['42501','28000'].includes(code))return json({error:'Access denied. Check your invitation, enrollment or owner permissions.'},403);
 const errors:Data={invalid_preview:'Upload the full video first and a separate preview within the configured duration.',quota_exceeded:'Storage quota reached. Replacements need room for both files until cleanup finishes.',media_changed:'Video changed. Refresh and try again.',media_conflict:'Video is no longer in the expected state. Refresh.',upload_pending:'An upload is in progress. Refresh or clean it up after 15 minutes.',confirmation_required:'Confirm removal first.',media_exists:'This slot already has an upload. Create a new lesson or revision.',revoke_first:'Revoke the existing accepted invitation before replacing it.'};
 if(['22023','22P02','23505','23514','23503'].includes(code))return json({error:Object.entries(errors).find(([k])=>msg.includes(k))?.[1]||'Invalid details.'},400);
 return json({error:'Learning service temporarily unavailable.'},503);
}
const MAX=25*1024*1024;
export function durationMs(buffer:ArrayBuffer){const v=new DataView(buffer),n=v.byteLength;
 const boxes=(start:number,end:number)=>{const out:{type:string;start:number;end:number}[]=[];for(let p=start;p+8<=end;){let size=v.getUint32(p),h=8;const type=String.fromCharCode(...new Uint8Array(buffer,p+4,4));if(size===1){if(p+16>end)throw new InputError('Invalid MP4');size=Number(v.getBigUint64(p+8));h=16}else if(size===0)size=end-p;if(size<h||p+size>end||!Number.isSafeInteger(size))throw new InputError('Invalid MP4');out.push({type,start:p+h,end:p+size});p+=size;}return out};
 const top=boxes(0,n),moov=top.find(x=>x.type==='moov');if(!moov||!top.some(x=>x.type==='ftyp')||!top.some(x=>x.type==='mdat'))throw new InputError('Upload a complete MP4 file.');
 const children=boxes(moov.start,moov.end),mvhd=children.find(x=>x.type==='mvhd');if(!mvhd||!children.some(x=>x.type==='trak'))throw new InputError('Invalid MP4 movie.');
 const p=mvhd.start,ver=v.getUint8(p),offset=ver===0?12:ver===1?20:-1;if(offset<0||p+offset+(ver===1?12:8)>mvhd.end)throw new InputError('Invalid MP4 duration.');
 const scale=v.getUint32(p+offset),duration=ver===0?v.getUint32(p+offset+4):Number(v.getBigUint64(p+offset+4)),ms=Math.ceil(duration/scale*1000);
 if(!Number.isFinite(ms)||ms<1||ms>14400000)throw new InputError('Invalid MP4 duration.');return ms;
}
async function bounded(request:Request){const len=Number(request.headers.get('Content-Length'));if(len>MAX)throw new InputError('Maximum file size is 25 MiB.');const reader=request.body?.getReader();if(!reader)throw new InputError('Select a video.');const chunks:Uint8Array[]=[];let size=0;for(;;){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>MAX){await reader.cancel();throw new InputError('Maximum file size is 25 MiB.')}chunks.push(value)}if(!size)throw new InputError('Select a video.');const result=new Uint8Array(size);let p=0;for(const c of chunks){result.set(c,p);p+=c.length}return result.buffer}
export async function mediaResponse(request:Request,bucket:MediaBucket|null,info:{key:string;bytes:number}){
 if(!bucket)return json({error:'Private storage is not configured.'},503);
 const size=info.bytes;if(!Number.isSafeInteger(size)||size<=0||!info.key.startsWith('training/'))return json({error:'Media unavailable'},503);
 const head=await bucket.head(info.key);if(!head||head.size!==size)return json({error:'Media unavailable'},404);
 const headers=new Headers({'Cache-Control':'private, no-store','Content-Type':'video/mp4','Accept-Ranges':'bytes','X-Content-Type-Options':'nosniff','Cross-Origin-Resource-Policy':'same-origin','Content-Disposition':'inline','Referrer-Policy':'no-referrer','X-Robots-Tag':'noindex, nofollow'});
 let start=0,end=size-1,status=200;const range=request.headers.get('Range');
 if(range){const m=/^bytes=(\d*)-(\d*)$/.exec(range);let valid=!!m;if(m){if(!m[1]&&!m[2])valid=false;else if(!m[1]){const suffix=Number(m[2]);valid=Number.isSafeInteger(suffix)&&suffix>0;start=Math.max(0,size-suffix)}else{start=Number(m[1]);end=m[2]?Math.min(size-1,Number(m[2])):size-1;valid=Number.isSafeInteger(start)&&Number.isSafeInteger(end)&&start>=0&&start<=end&&start<size}}if(!valid){headers.set('Content-Range','bytes */'+size);return new Response(null,{status:416,headers})}status=206;headers.set('Content-Range',`bytes ${start}-${end}/${size}`)}
 headers.set('Content-Length',String(end-start+1));if(request.method==='HEAD')return new Response(null,{status,headers});
 const obj=await bucket.get(info.key,status===206?{range:{offset:start,length:end-start+1}}:undefined);if(!obj)return json({error:'Media unavailable'},404);return new Response(obj.body,{status,headers});
}
function ownedKey(tenant:string,id:string,entry:any,lessonId?:string):string{
 if(!entry||entry.id!==id||!uuid(id)||typeof entry.lessonId!=='string'||!uuid(entry.lessonId)||(lessonId&&entry.lessonId!==lessonId)||entry.key!==`training/${tenant}/${entry.lessonId}/${id}.mp4`)throw Error('Invalid storage reference');
 return entry.key;
}
async function purge(store:LearnerStore,bucket:MediaBucket,hash:string,tenant:string,id:string,action='video_cleanup_prepare'){
 const entry=await store.manage(hash,tenant,action,{mediaId:id}),key=ownedKey(tenant,id,entry);
 await bucket.delete(key);
 if(await bucket.head(key))throw Error('Storage deletion not confirmed');
 await store.manage(hash,tenant,'video_cleanup_complete',{mediaId:id});
}
async function cleanRetired(store:LearnerStore,bucket:MediaBucket,hash:string,tenant:string,result:any){
 if(!Array.isArray(result.cleanupIds)||result.cleanupIds.length>2)throw Error('Invalid cleanup response');
 let pending=0;
 for(const id of result.cleanupIds){try{await purge(store,bucket,hash,tenant,id)}catch{pending++}}
 return pending;
}
export async function handleLearner(request:Request,c:AuthConfig|null,store:LearnerStore|null,bucket:MediaBucket|null){
 const url=new URL(request.url),path=url.pathname,method=request.method;
 if(!validConfig(c)||!store)return path==='/api/student/auth/session'?json({state:'unconfigured'}):json({error:'Learning service not configured'},503);
 if(url.origin!==c.APP_ORIGIN||(method==='POST'&&request.headers.get('Origin')!==c.APP_ORIGIN))return json({error:'Invalid origin'},403);
 const callback=c.APP_ORIGIN+'/api/student/auth/callback/google';
 try{
 if(path==='/api/student/auth/google/start'&&method==='POST'){
 const state=randomToken(),browser=randomToken(),verifier=randomToken(),nonce=randomToken();await store.start(await tokenHash(state),await tokenHash(browser),verifier,nonce);
 const google=new URL('https://accounts.google.com/o/oauth2/v2/auth');for(const [k,v] of Object.entries({client_id:c.GOOGLE_CLIENT_ID,redirect_uri:callback,response_type:'code',scope:'openid email profile',state,nonce,code_challenge:base64url(await sha256(verifier)),code_challenge_method:'S256',prompt:'select_account'}))google.searchParams.set(k,v);
 return json({authorizationUrl:google.toString()},200,[cookie(OAUTH,browser,600)])}
 if(path==='/api/student/auth/callback/google'&&method==='GET'){
 const failed=()=>redirect('/learn?signin=failed',[cookie(OAUTH,'',0)]);const browser=getCookie(request,OAUTH),state=url.searchParams.get('state'),code=url.searchParams.get('code');if(!browser||!state||!/^[A-Za-z0-9_-]{43}$/.test(state)||!code||code.length>2048)return failed();
 try{const saved=await store.consume(await tokenHash(state),await tokenHash(browser));if(!saved)return failed();
 const response=await fetch('https://oauth2.googleapis.com/token',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:new URLSearchParams({client_id:c.GOOGLE_CLIENT_ID,client_secret:c.GOOGLE_CLIENT_SECRET,code,code_verifier:saved.verifier,redirect_uri:callback,grant_type:'authorization_code'}),signal:AbortSignal.timeout(10000)});
 if(!response.ok)return failed();const result=await response.json() as {id_token?:string};if(!result.id_token)return failed();const identity=await verifiedGoogleIdentity(result.id_token,c.GOOGLE_CLIENT_ID,saved.nonce),token=randomToken();if(!await store.begin(identity.sub,identity.email,identity.name,await tokenHash(token)))return failed();const prev=getCookie(request,SESSION);if(prev)await store.logout(await tokenHash(prev));return redirect('/learn',[cookie(OAUTH,'',0),cookie(SESSION,token,28800)])
 }catch{return failed()}}
 const token=getCookie(request,SESSION),hash=token?await tokenHash(token):null;
 if(path==='/api/student/auth/session'&&method==='GET')return json(await store.learner(hash,'session',{}));
 if(path==='/api/student/auth/logout'&&method==='POST'){if(hash)await store.logout(hash);return json({ok:true},200,[cookie(SESSION,'',0),cookie(OAUTH,'',0)])}
 if(path==='/api/student/catalog'&&method==='GET')return json(await store.learner(null,'catalog',{}));
 if(path==='/api/student/learning'&&method==='POST'){if(!hash)return json({error:'Sign in required'},401);const d=await body(request);if(typeof d.action!=='string'||!['my_courses','course','text_complete','progress'].includes(d.action))throw new InputError('Invalid action');return json(await store.learner(hash,d.action,d))}
 const publicPath=path.match(/^\/api\/student\/preview\/([^/]+)\/([^/]+)$/),privatePath=path.match(/^\/api\/student\/media\/([^/]+)\/([^/]+)\/(full|preview)$/);
 if((publicPath||privatePath)&&['GET','HEAD'].includes(method)){const m=(publicPath||privatePath)!;if(!uuid(m[1])||!uuid(m[2]))return json({error:'Not found'},404);if(privatePath&&!hash)return json({error:'Sign in required'},401);const info=publicPath?await store.learner(null,'public_preview',{versionId:m[1],lessonId:m[2]}):await store.learner(hash,'media',{enrollmentId:m[1],lessonId:m[2],kind:m[3]});return await mediaResponse(request,bucket,info)}
 const ownerPath=path.match(/^\/api\/boutique\/learner\/([^/]+)(?:\/([^/]+)\/(full|preview))?$/);
 if(ownerPath&&method==='POST'){const [,tenant,lessonId,kind]=ownerPath;if(!uuid(tenant)||(lessonId&&!uuid(lessonId)))return json({error:'Not found'},404);const owner=getCookie(request,'__Host-tailo-boutique-session');if(!owner)return json({error:'Sign in required'},401);const oh=await tokenHash(owner);
 if(!lessonId){
  const d=await body(request);
  if(typeof d.action!=='string'||!['student_access','invite','revoke','catalog_set','media_list','video_remove','video_cleanup','video_verify'].includes(d.action))throw new InputError('Invalid action');
  if(['video_remove','video_cleanup','video_verify'].includes(d.action)){
   if(!bucket)return json({error:'Private R2 storage is not configured'},503);
   if(typeof d.mediaId!=='string'||!uuid(d.mediaId))throw new InputError('Invalid media ID');
   const id=d.mediaId;
   if(d.action==='video_cleanup'){await purge(store,bucket,oh,tenant,id);return json({ok:true})}
   if(d.action==='video_verify'){
    const entry=await store.manage(oh,tenant,'video_probe',{mediaId:id}),key=ownedKey(tenant,id,entry),head=await bucket.head(key);
    return json({status:!head?'missing':head.size===entry.bytes?'verified':'size_mismatch',bytes:entry.bytes});
   }
   const result=await store.manage(oh,tenant,'video_remove',{mediaId:id,confirmed:d.confirmed});
   return json({ok:true,cleanupPending:await cleanRetired(store,bucket,oh,tenant,result)});
  }
  const value=await store.manage(oh,tenant,d.action,d);return json(d.action==='media_list'?{...value,storageConfigured:!!bucket}:value);
 }
 if(!bucket)return json({error:'Private R2 storage is not configured'},503);
 const replace=url.searchParams.get('replace');if(replace!==null&&!uuid(replace))throw new InputError('Invalid replacement ID');
 const data={lessonId,kind,mediaId:crypto.randomUUID(),expectedMediaId:replace};
 await store.manage(oh,tenant,'video_check',data);if(request.headers.get('Content-Type')?.split(';')[0]!=='video/mp4')throw new InputError('Select an MP4 video.');
 const bytes=await bounded(request),duration=durationMs(bytes),reservation=await store.manage(oh,tenant,'video_stage',{...data,bytes:bytes.byteLength,durationMs:duration});
 let result:any;
 try{
  const key=ownedKey(tenant,data.mediaId,reservation,lessonId);
  await bucket.put(key,bytes);const head=await bucket.head(key);if(!head||head.size!==bytes.byteLength)throw Error('Upload not verified');
  result=await store.manage(oh,tenant,'video_activate',{mediaId:data.mediaId});
 }catch(e){
  // If activation committed but its response was lost, the DB refuses to retire the active object.
  try{await purge(store,bucket,oh,tenant,data.mediaId,'video_abort')}catch{}
  throw e;
 }
 return json({ok:true,bytes:bytes.byteLength,durationMs:duration,cleanupPending:await cleanRetired(store,bucket,oh,tenant,result)});
 }
 return json({error:'Not found'},404);
 }catch(e){return failure(e)}
}
