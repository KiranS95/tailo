import test from 'node:test';
import assert from 'node:assert/strict';
import {handleOrders} from '../worker/order-api.ts';
import {randomToken,tokenHash} from '../worker/auth-crypto.ts';
const origin='https://tailo.example',token=randomToken(),config={APP_ORIGIN:origin,GOOGLE_CLIENT_ID:'client',GOOGLE_CLIENT_SECRET:'test',TAILO_ADMIN_EMAIL:'admin@gmail.com',AUTH_ENCRYPTION_KEY:randomToken()};
const tenant='00000000-0000-4000-8000-000000000001';
const req=(data,{session=true,requestOrigin=origin,method='POST',admin=false}={})=>new Request(origin+'/api/boutique/orders/'+tenant,{method,headers:{'Content-Type':'application/json',Origin:requestOrigin,...(session?{Cookie:(admin?'__Host-tailo-session':'__Host-tailo-boutique-session')+'='+token}:{})},...(method==='POST'?{body:JSON.stringify(data)}:{})});
test('V105 order API uses authenticated same-origin POST and hides unexpected database errors',async()=>{
 let args;const store=async(...a)=>{args=a;return []};
 assert.equal((await handleOrders(req({action:'list'},{session:false}),config,store)).status,401);
 assert.equal((await handleOrders(req({action:'list'},{admin:true}),config,store)).status,401);
 assert.equal((await handleOrders(req({action:'list'},{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleOrders(req(null,{method:'GET'}),config,store)).status,405);
 assert.equal((await handleOrders(req({action:'bad'}),config,store)).status,400);
 assert.equal((await handleOrders(req({action:'list'}),config,store)).status,200);
 assert.equal(args[0],await tokenHash(token));assert.equal(args[1],tenant);
 const r=await handleOrders(req({action:'list'}),config,async()=>{throw Error('private detail')});assert.equal(r.status,503);assert.ok(!(await r.text()).includes('private detail'));
});
test('V112 design, calendar and item actions use the restricted order API',async()=>{
 const actions=['design_get','design_save','design_image','design_image_save','calendar_data','calendar_save','calendar_block','calendar_unblock','board','availability','tailors','expire_holds','assign_tailor','hold_item','reschedule','revise_quote','reopen'];
 let called;const store=async(hash,tid,action,data)=>{called={hash,tid,action,data};return {ok:true}};
 for(const action of actions){const r=await handleOrders(req({action}),config,store);assert.equal(r.status,200,action);assert.equal(called.action,action);assert.equal(called.tid,tenant);assert.equal(called.hash,await tokenHash(token))}
 for(const action of ['design_image','calendar_save','revise_quote'])assert.equal((await handleOrders(req({action},{session:false}),config,store)).status,401);
 const closed=await handleOrders(req({action:'reschedule'}),config,async()=>{throw Object.assign(Error('calendar_closed sensitive database context'),{code:'22023'})});
 assert.equal(closed.status,400);assert.deepEqual(await closed.json(),{error:'This date is blocked or a non-working day.'});
});
test('V117 draft amendments require same-origin boutique authentication and map conflict safely',async()=>{
 const data={action:'draft_amend',orderId:tenant,kind:'header',amendmentId:tenant,customerAgreed:true};
 let args;const store=async(...v)=>{args=v;return {revision:1}};
 assert.equal((await handleOrders(req(data,{session:false}),config,store)).status,401);
 assert.equal((await handleOrders(req(data,{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleOrders(req(data),config,store)).status,200);assert.equal(args[2],'draft_amend');assert.deepEqual(args[3],data);
 const r=await handleOrders(req(data),config,async()=>{throw Object.assign(Error('draft_changed private database context'),{code:'22023'})});
 assert.equal(r.status,400);assert.deepEqual(await r.json(),{error:'Order changed. Reopen the order before editing.'});
});
test('V118 gallery publication uses the authenticated order API',async()=>{
 let args;const store=async(...v)=>{args=v;return {publishedVersion:2}};
 const payload={action:'design_publish',serviceId:tenant,version:2,published:true,publicConsent:true};
 assert.equal((await handleOrders(req(payload,{session:false}),config,store)).status,401);
 assert.equal((await handleOrders(req(payload,{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleOrders(req(payload),config,store)).status,200);
 assert.equal(args[2],'design_publish');assert.deepEqual(args[3],payload);
});
test('V119 unused-photo cleanup uses authenticated order actions and sanitized refusal',async()=>{
 let args;const store=async(...v)=>{args=v;return []};
 for(const action of ['unused_design_photos','unused_design_photo_delete']){
  const payload={action,imageId:tenant,confirmed:true};
  assert.equal((await handleOrders(req(payload,{session:false}),config,store)).status,401);
  assert.equal((await handleOrders(req(payload,{requestOrigin:'https://evil.example'}),config,store)).status,403);
  assert.equal((await handleOrders(req(payload),config,store)).status,200);assert.equal(args[2],action);
 }
 const r=await handleOrders(req({action:'unused_design_photo_delete'}),config,async()=>{throw Object.assign(Error('photo_in_use_or_recent private details'),{code:'22023'})});
 assert.equal(r.status,400);assert.deepEqual(await r.json(),{error:'Photo is referenced, too recent, or no longer available.'});
});

test('V124 garment cancellation actions require the correct authenticated origin and sanitize business errors',async()=>{
 let received;const store=async(...a)=>{received=a;return {ok:true}};
 for(const action of ['item_cancel','item_cancel_policy']){
  assert.equal((await handleOrders(req({action},{session:false}),config,store)).status,401);
  assert.equal((await handleOrders(req({action},{requestOrigin:'https://evil.example'}),config,store)).status,403);
  assert.equal((await handleOrders(req({action}),config,store)).status,200);assert.equal(received[2],action);
 }
 const r=await handleOrders(req({action:'item_cancel'}),config,async()=>{throw Object.assign(Error('cancellation_refund_required confidential context'),{code:'22023'})});
 assert.equal(r.status,400);assert.equal((await r.json()).error,'Record the actual refund required to bring net payments within the revised total first.');
});

test('V128 credit refund confirmation is passed through and database errors are sanitized',async()=>{
 const payload={action:'payment',orderId:tenant,amount:-100,refundConfirmed:true};
 let args;const store=async(...v)=>{args=v;return {ok:true}};
 assert.equal((await handleOrders(req(payload,{session:false}),config,store)).status,401);
 assert.equal((await handleOrders(req(payload),config,store)).status,200);
 assert.equal(args[2],'payment');assert.deepEqual(args[3],payload);
 for(const code of ['credit_refund_pending','credit_refund_changed','bill_credit_mismatch']){
  const r=await handleOrders(req(payload),config,async()=>{throw Object.assign(Error(code+' private context'),{code:'22023'})});
  assert.equal(r.status,400);const body=await r.json();assert.ok(body.error);assert.ok(!body.error.includes('private context'));
 }
});

test('V129 complete cancellation and closed settlement are authenticated with sanitized errors',async()=>{
 const payload={action:'close_cancel',orderId:tenant,closureId:tenant,version:'test',retainedCharge:1000,customerAgreed:true,reason:'Agreed'};
 let args;const store=async(...v)=>{args=v;return {ok:true}};
 assert.equal((await handleOrders(req(payload,{session:false}),config,store)).status,401);
 assert.equal((await handleOrders(req(payload,{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleOrders(req(payload),config,store)).status,200);assert.equal(args[2],'close_cancel');assert.deepEqual(args[3],payload);
 const payment={action:'payment',orderId:tenant,amount:1000,receiptConfirmed:true};
 assert.equal((await handleOrders(req(payment),config,store)).status,200);assert.deepEqual(args[3],payment);
 for(const code of ['order_closure_not_allowed','closure_payment_invalid','closure_payment_changed','closure_reopen_not_allowed']){
  const r=await handleOrders(req(payload),config,async()=>{throw Object.assign(Error(code+' private context'),{code:'22023'})});
  assert.equal(r.status,400);assert.ok(!(await r.text()).includes('private context'));
 }
});
