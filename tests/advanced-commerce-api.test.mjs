import test from 'node:test';
import assert from 'node:assert/strict';
import {handleCommerce} from '../worker/commerce-api.ts';
import {randomToken,tokenHash} from '../worker/auth-crypto.ts';
const origin='https://tailo.example',token=randomToken(),config={APP_ORIGIN:origin,GOOGLE_CLIENT_ID:'client',GOOGLE_CLIENT_SECRET:'test',TAILO_ADMIN_EMAIL:'admin@gmail.com',AUTH_ENCRYPTION_KEY:randomToken()};
const tenant='00000000-0000-4000-8000-000000000001';
const req=(data,{session=true,requestOrigin=origin,method='POST',admin=false}={})=>new Request(origin+'/api/boutique/commerce/'+tenant,{method,headers:{'Content-Type':'application/json',Origin:requestOrigin,...(session?{Cookie:(admin?'__Host-tailo-session':'__Host-tailo-boutique-session')+'='+token}:{})},...(method==='POST'?{body:JSON.stringify(data)}:{})});
test('V114 commerce API uses authenticated same-origin POST and hides unexpected database errors',async()=>{
 let args;const store=async(...a)=>{args=a;return []};
 assert.equal((await handleCommerce(req({action:'setup'},{session:false}),config,store)).status,401);
 assert.equal((await handleCommerce(req({action:'setup'},{admin:true}),config,store)).status,401);
 assert.equal((await handleCommerce(req({action:'setup'},{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleCommerce(req(null,{method:'GET'}),config,store)).status,405);
 assert.equal((await handleCommerce(req({action:'bad'}),config,store)).status,400);
 assert.equal((await handleCommerce(req({action:'setup'}),config,store)).status,200);
 assert.equal(args[0],await tokenHash(token));assert.equal(args[1],tenant);
 const r=await handleCommerce(req({action:'setup'}),config,async()=>{throw Error('private detail')});assert.equal(r.status,503);assert.ok(!(await r.text()).includes('private detail'));
});

test('V125 converted receipt action preserves distinct units and rejects invalid access or input',async()=>{
 const data={action:'purchase_receive_converted',lines:[{stockUnit:'metre',purchaseUnit:'roll',purchaseQty:1,qty:25,unitCost:100000}]};
 let args;const store=async(...a)=>{args=a;return {ok:true}};
 assert.equal((await handleCommerce(req(data,{session:false}),config,store)).status,401);
 assert.equal((await handleCommerce(req(data,{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleCommerce(req(data),config,store)).status,200);
 assert.equal(args[2],data.action);assert.deepEqual(args[3],data);
 const r=await handleCommerce(req(data),config,async()=>{throw Object.assign(Error('invalid_purchase_conversion'),{code:'22023'})});
 assert.equal(r.status,400);assert.match((await r.json()).error,/purchase unit, package count/);
});
