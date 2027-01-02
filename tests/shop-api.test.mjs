import test from 'node:test';
import assert from 'node:assert/strict';
import {handleShop} from '../worker/shop-api.ts';
import {randomToken,tokenHash} from '../worker/auth-crypto.ts';
const origin='https://tailo.example',token=randomToken(),config={APP_ORIGIN:origin,GOOGLE_CLIENT_ID:'client',GOOGLE_CLIENT_SECRET:'test',TAILO_ADMIN_EMAIL:'admin@gmail.com',AUTH_ENCRYPTION_KEY:randomToken()};
const tenant='00000000-0000-4000-8000-000000000001';
const req=(data,{session=true,requestOrigin=origin,method='POST',admin=false}={})=>new Request(origin+'/api/boutique/shop/'+tenant,{method,headers:{'Content-Type':'application/json',Origin:requestOrigin,...(session?{Cookie:(admin?'__Host-tailo-session':'__Host-tailo-boutique-session')+'='+token}:{})},...(method==='POST'?{body:JSON.stringify(data)}:{})});
test('V107 shop API uses authenticated same-origin POST and hides unexpected database errors',async()=>{
 let args;const store=async(...a)=>{args=a;return []};
 assert.equal((await handleShop(req({action:'setup'},{session:false}),config,store)).status,401);
 assert.equal((await handleShop(req({action:'setup'},{admin:true}),config,store)).status,401);
 assert.equal((await handleShop(req({action:'setup'},{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleShop(req(null,{method:'GET'}),config,store)).status,405);
 assert.equal((await handleShop(req({action:'bad'}),config,store)).status,400);
 assert.equal((await handleShop(req({action:'setup'}),config,store)).status,200);
 assert.equal(args[0],await tokenHash(token));assert.equal(args[1],tenant);
 const r=await handleShop(req({action:'setup'}),config,async()=>{throw Error('private detail')});assert.equal(r.status,503);assert.ok(!(await r.text()).includes('private detail'));
});
test('V120 owner photo actions require boutique authentication and sanitize stale revision errors',async()=>{
 let args;const store=async(...v)=>{args=v;return {revision:1,published:false}};
 for(const action of ['photo_get','photo_save','photo_publish','photo_remove']){
  const data={action,productId:tenant,revision:0};
  assert.equal((await handleShop(req(data,{session:false}),config,store)).status,401);
  assert.equal((await handleShop(req(data,{requestOrigin:'https://evil.example'}),config,store)).status,403);
  assert.equal((await handleShop(req(data),config,store)).status,200);
  assert.equal(args[2],action);assert.equal(args[1],tenant);assert.equal(args[0],await tokenHash(token));
 }
 const r=await handleShop(req({action:'photo_save'}),config,async()=>{throw Object.assign(Error('photo_changed private context'),{code:'22023'})});
 assert.equal(r.status,400);assert.deepEqual(await r.json(),{error:'Photo changed. Refresh before making changes.'});
});

test('V126 garment material API accepts only authenticated same-origin material actions and masks business errors',async()=>{
 let args;const store=async(...v)=>{args=v;return {ok:true}};
 for(const action of ['material_garments','material_detail','material_issue','material_adjust']){
  const data={action,branchId:tenant,itemId:tenant,qty:.8,ownership:'boutique'};
  assert.equal((await handleShop(req(data,{session:false}),config,store)).status,401);
  assert.equal((await handleShop(req(data,{admin:true}),config,store)).status,401);
  assert.equal((await handleShop(req(data,{requestOrigin:'https://evil.example'}),config,store)).status,403);
  assert.equal((await handleShop(req(data),config,store)).status,200);
  assert.equal(args[2],action);assert.equal(args[1],tenant);assert.equal(args[0],await tokenHash(token));assert.deepEqual(args[3],data);
 }
 const invalid=await handleShop(req({action:'material_adjust'}),config,async()=>{throw Object.assign(Error('invalid_material_adjustment private data'),{code:'22023'})});
 assert.equal(invalid.status,400);assert.match((await invalid.json()).error,/cannot exceed the issued quantity/);
 const denied=await handleShop(req({action:'material_issue'}),config,async()=>{throw Object.assign(Error('products_permission_required'),{code:'42501'})});assert.equal(denied.status,403);
 const duplicate=await handleShop(req({action:'material_issue'}),config,async()=>{throw Object.assign(Error('duplicate_material_event'),{code:'23505'})});assert.equal(duplicate.status,409);
});

test('V127 roll actions require a boutique session, same-origin requests and preserve allocation payloads',async()=>{
 let args;const store=async(...v)=>{args=v;return {ok:true}};
 for(const action of ['roll_status','roll_history','roll_configure','move','pickup','material_issue']){
  const data={action,branchId:tenant,variantId:tenant,rollPlans:[{branchId:tenant,variantId:tenant,direction:'out',rows:[{lotId:tenant,qty:.8}]}]};
  assert.equal((await handleShop(req(data,{session:false}),config,store)).status,401);
  assert.equal((await handleShop(req(data,{admin:true}),config,store)).status,401);
  assert.equal((await handleShop(req(data,{requestOrigin:'https://evil.example'}),config,store)).status,403);
  assert.equal((await handleShop(req(data),config,store)).status,200);
  assert.deepEqual(args,[await tokenHash(token),tenant,action,data]);
 }
 const bad=await handleShop(req({action:'move'}),config,async()=>{throw Object.assign(Error('roll_quantity_mismatch internal detail'),{code:'22023'})});
 assert.equal(bad.status,400);assert.deepEqual(await bad.json(),{error:'The measured roll or batch quantities must add up exactly to the stock quantity.'});
 const denied=await handleShop(req({action:'roll_configure'}),config,async()=>{throw Object.assign(Error('owner_required'),{code:'42501'})});
 assert.equal(denied.status,403);
});
