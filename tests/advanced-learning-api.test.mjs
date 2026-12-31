import test from 'node:test';
import assert from 'node:assert/strict';
import {handleAdvancedLearning,fileType} from '../worker/advanced-learning-api.ts';
import {randomToken,tokenHash} from '../worker/auth-crypto.ts';
const origin='https://tailo.example',token=randomToken(),config={APP_ORIGIN:origin,GOOGLE_CLIENT_ID:'client',GOOGLE_CLIENT_SECRET:'test',TAILO_ADMIN_EMAIL:'admin@gmail.com',AUTH_ENCRYPTION_KEY:randomToken()};
const tid='00000000-0000-4000-8000-000000000001',lid='00000000-0000-4000-8000-000000000002',eid='00000000-0000-4000-8000-000000000003',sid='00000000-0000-4000-8000-000000000004',fid='00000000-0000-4000-8000-000000000005';
const ownerPath='/api/boutique/advanced-learning/'+tid,studentPath='/api/student/advanced-learning';
const pdf=new TextEncoder().encode('%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\n%%EOF\n');
const request=(path,{role='owner',method='POST',originValue=origin,data={},form}={})=>new Request(origin+path,{method,headers:{Origin:originValue,...(!form&&method==='POST'?{'Content-Type':'application/json'}:{}),...(role==='none'?{}:{Cookie:(role==='student'?'__Host-tailo-learner-session':role==='admin'?'__Host-tailo-session':'__Host-tailo-boutique-session')+'='+token})},...(method==='POST'?{body:form||JSON.stringify(data)}:{})});
const uploadForm=(file=pdf,name='Notes.pdf',mime='application/pdf')=>{const form=new FormData();form.append('file',new File([file],name,{type:mime}));return form};
function fixture({failReady=false,committed=false}={}){
 const objects=new Map(),records=new Map(),calls=[];
 const bucket={async put(key,value){objects.set(key,new Uint8Array(value))},async head(key){return objects.has(key)?{size:objects.get(key).length}:null},async get(key){return objects.has(key)?{size:objects.get(key).length,body:new Response(objects.get(key)).body}:null},async delete(key){objects.delete(key)}};
 const dispatch=async(role,hash,action,data)=>{
  calls.push({role,hash,action,data});assert.equal(hash,await tokenHash(token));
  if(action.endsWith('_reserve')){const key='training/files/'+tid+'/'+data.fileId;records.set(data.fileId,{...data,state:'pending',key});return {key}}
  if(action.endsWith('_ready')){const r=records.get(data.fileId);if(failReady){if(committed)r.state='ready';throw Error('private DB context')}r.state='ready';return {ok:true}}
  if(action.endsWith('_abort')||action==='material_delete'||action==='submission_cleanup'){const r=records.get(data.fileId);if(action.endsWith('_abort')&&r.state!=='pending')throw Object.assign(Error('not pending'),{code:'42501'});r.state='deleting';return {key:r.key}}
  if(action==='material_deleted'||action==='submission_deleted'||action==='submission_cleaned'){records.delete(data.fileId);return {ok:true}}
  if(action==='file_download'){const r=records.get(data.fileId);if(!r||r.state!=='ready')throw Object.assign(Error('forbidden'),{code:'42501'});return r}
  if(action==='course_assets')return {files:[],used:0,quota:1000};
  return {ok:true}
 };
 const store={manage:(h,b,a,d)=>dispatch('owner',h,a,d),student:(h,a,d)=>dispatch('student',h,a,d)};
 return {bucket,store,calls,objects,records};
}
test('V113 advanced learning API requires isolated session cookies/origin and denies internal actions',async()=>{
 const f=fixture(),h=(req)=>handleAdvancedLearning(req,config,f.store,f.bucket);
 for(const role of ['none','admin','student'])assert.equal((await h(request(ownerPath,{role,data:{action:'course_assets'}}))).status,401);
 assert.equal((await h(request(studentPath,{role:'owner',data:{action:'lesson_assets'}}))).status,401);
 assert.equal((await h(request(ownerPath,{originValue:'https://evil.example',data:{action:'quiz_save'}}))).status,403);
 assert.equal((await h(request(ownerPath,{data:{action:'material_ready'}}))).status,400);
 assert.equal((await h(request(studentPath,{role:'student',data:{action:'submission_reserve'}}))).status,400);
 assert.equal(f.calls.length,0);
 const r=await h(request(ownerPath,{data:{action:'course_assets',versionId:lid}}));assert.equal(r.status,200);assert.equal((await r.json()).storageConfigured,true);
});
test('V113 bounded upload checks signature, file type and role; authorized download is private attachment',async()=>{
 assert.equal(fileType(pdf.buffer,'application/pdf','Notes.pdf'),'application/pdf');
 assert.throws(()=>fileType(pdf.buffer,'image/png','Notes.png'),/genuine/);
 assert.throws(()=>fileType(pdf.buffer,'application/pdf','bad.exe'),/genuine/);
 const f=fixture(),h=req=>handleAdvancedLearning(req,config,f.store,f.bucket);
 const bad=await h(request(ownerPath+'/material/'+lid,{form:uploadForm(new TextEncoder().encode('<html>bad</html>'))}));
 assert.equal(bad.status,400);assert.equal(f.records.size,0);
 const big=await h(request(ownerPath+'/material/'+lid,{form:uploadForm(new Uint8Array(5*1024*1024+1))}));assert.equal(big.status,400);assert.equal(f.records.size,0);
 const uploaded=await h(request(ownerPath+'/material/'+lid,{form:uploadForm()}));assert.equal(uploaded.status,200);
 const result=await uploaded.json();assert.equal(result.key,undefined);assert.ok(result.fileId);
 assert.deepEqual(f.calls.slice(-2).map(x=>x.action),['material_reserve','material_ready']);
 const path=ownerPath+'/file/'+result.fileId;
 assert.equal((await h(request(path,{method:'GET',role:'student'}))).status,401);
 const r=await h(request(path,{method:'GET'}));assert.equal(r.status,200);
 assert.equal(r.headers.get('Content-Type'),'application/octet-stream');assert.equal(r.headers.get('Cache-Control'),'private, no-store');assert.match(r.headers.get('Content-Disposition'),/^attachment;/);
 assert.deepEqual(new Uint8Array(await r.arrayBuffer()),pdf);
 const head=await h(request(path,{method:'HEAD'}));assert.equal(head.status,200);assert.equal(head.body,null);
 assert.equal((await h(request(ownerPath+'/delete/'+result.fileId))).status,200);assert.equal(f.objects.size,0);assert.equal(f.records.size,0);
});
test('V113 practical submission upload links server-authorized enrollment and cleans only uncommitted R2 objects',async()=>{
 const f=fixture();const form=uploadForm();form.append('submissionId',sid);form.append('response','Practical completed.');
 const path=studentPath+'/submission/'+eid+'/'+lid;
 const r=await handleAdvancedLearning(request(path,{role:'student',form}),config,f.store,f.bucket);assert.equal(r.status,200);
 assert.deepEqual(f.calls.map(x=>x.action),['submission_reserve','submission_ready']);
 assert.equal(f.calls[0].data.enrollmentId,eid);assert.equal(f.calls[0].data.lessonId,lid);assert.equal(f.calls[0].data.submissionId,sid);
 for(const committed of [false,true]){
  const bad=fixture({failReady:true,committed}),form=uploadForm();form.append('submissionId',sid);form.append('response','Practical completed.');
  const failure=await handleAdvancedLearning(request(path,{role:'student',form}),config,bad.store,bad.bucket);
  assert.equal(failure.status,503);assert.ok(!(await failure.text()).includes('private DB context'));
  assert.equal(bad.objects.size,committed?1:0);assert.equal(bad.records.size,committed?1:0);
 }
 const noStorage=await handleAdvancedLearning(request(ownerPath+'/material/'+lid,{form:uploadForm()}),config,f.store,null);assert.equal(noStorage.status,503);
});
