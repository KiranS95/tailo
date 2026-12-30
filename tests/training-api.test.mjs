import test from 'node:test';
import assert from 'node:assert/strict';
import {handleTraining} from '../worker/training-api.ts';
import {randomToken,tokenHash} from '../worker/auth-crypto.ts';
const origin='https://tailo.example',token=randomToken(),config={APP_ORIGIN:origin,GOOGLE_CLIENT_ID:'client',GOOGLE_CLIENT_SECRET:'test',TAILO_ADMIN_EMAIL:'admin@gmail.com',AUTH_ENCRYPTION_KEY:randomToken()};
const tenant='00000000-0000-4000-8000-000000000001';
const req=(data,{session=true,requestOrigin=origin,method='POST',admin=false}={})=>new Request(origin+'/api/boutique/training/'+tenant,{method,headers:{'Content-Type':'application/json',Origin:requestOrigin,...(session?{Cookie:(admin?'__Host-tailo-session':'__Host-tailo-boutique-session')+'='+token}:{})},...(method==='POST'?{body:JSON.stringify(data)}:{})});
test('V106 training API requires boutique cookie and same-origin POST, validates phone, hides errors',async()=>{
 let args;const store=async(...a)=>{args=a;return []};
 assert.equal((await handleTraining(req({action:'students'},{session:false}),config,store)).status,401);
 assert.equal((await handleTraining(req({action:'students'},{admin:true}),config,store)).status,401);
 assert.equal((await handleTraining(req({action:'students'},{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleTraining(req(null,{method:'GET'}),config,store)).status,405);
 assert.equal((await handleTraining(req({action:'bad'}),config,store)).status,400);
 assert.equal((await handleTraining(req({action:'student_save',name:'Ananya',phone:'123',email:''}),config,store)).status,400);
 assert.equal((await handleTraining(req({action:'student_save',name:'Ananya',phone:'9876543210',email:''}),config,store)).status,200);
 assert.equal(args[0],await tokenHash(token));assert.equal(args[1],tenant);assert.equal(args[3].phone,'+919876543210');
 const r=await handleTraining(req({action:'students'}),config,async()=>{throw Error('private detail')});assert.equal(r.status,503);assert.ok(!(await r.text()).includes('private detail'));
});
