import test from 'node:test';
import assert from 'node:assert/strict';
import {handleFinance} from '../worker/finance-api.ts';
import {randomToken,tokenHash} from '../worker/auth-crypto.ts';
const origin='https://tailo.example',token=randomToken(),config={APP_ORIGIN:origin,GOOGLE_CLIENT_ID:'client',GOOGLE_CLIENT_SECRET:'test',TAILO_ADMIN_EMAIL:'admin@gmail.com',AUTH_ENCRYPTION_KEY:randomToken()};
const tenant='00000000-0000-4000-8000-000000000001';
const req=(data,{session=true,requestOrigin=origin,method='POST',admin=false}={})=>new Request(origin+'/api/boutique/finance/'+tenant,{method,headers:{'Content-Type':'application/json',Origin:requestOrigin,...(session?{Cookie:(admin?'__Host-tailo-session':'__Host-tailo-boutique-session')+'='+token}:{})},...(method==='POST'?{body:JSON.stringify(data)}:{})});
test('V108 finance API uses authenticated same-origin POST and hides unexpected database errors',async()=>{
 let args;const store=async(...a)=>{args=a;return []};
 assert.equal((await handleFinance(req({action:'setup'},{session:false}),config,store)).status,401);
 assert.equal((await handleFinance(req({action:'setup'},{admin:true}),config,store)).status,401);
 assert.equal((await handleFinance(req({action:'setup'},{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleFinance(req(null,{method:'GET'}),config,store)).status,405);
 assert.equal((await handleFinance(req({action:'bad'}),config,store)).status,400);
 assert.equal((await handleFinance(req({action:'setup'}),config,store)).status,200);
 assert.equal(args[0],await tokenHash(token));assert.equal(args[1],tenant);
 const r=await handleFinance(req({action:'setup'}),config,async()=>{throw Error('private detail')});assert.equal(r.status,503);assert.ok(!(await r.text()).includes('private detail'));
});

test('V128 credit note register uses the authenticated finance API',async()=>{
 const payload={action:'credit_notes',search:'CN-ST',offset:0};
 let args;const store=async(...v)=>{args=v;return []};
 assert.equal((await handleFinance(req(payload,{session:false}),config,store)).status,401);
 assert.equal((await handleFinance(req(payload,{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleFinance(req(payload),config,store)).status,200);
 assert.equal(args[0],await tokenHash(token));assert.equal(args[1],tenant);assert.equal(args[2],'credit_notes');assert.deepEqual(args[3],payload);
});
