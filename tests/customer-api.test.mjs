import test from 'node:test';
import assert from 'node:assert/strict';
import {handleCustomers,normalizePhone} from '../worker/customer-api.ts';
import {randomToken,tokenHash} from '../worker/auth-crypto.ts';
const origin='https://tailo.example',token=randomToken(),config={APP_ORIGIN:origin,GOOGLE_CLIENT_ID:'client',GOOGLE_CLIENT_SECRET:'test',TAILO_ADMIN_EMAIL:'admin@gmail.com',AUTH_ENCRYPTION_KEY:randomToken()};
const tenant='00000000-0000-4000-8000-000000000001';
const req=(data,{session=true,admin=false,requestOrigin=origin,method='POST'}={})=>new Request(origin+'/api/boutique/customers/'+tenant,{method,headers:{'Content-Type':'application/json',Origin:requestOrigin,...(session?{Cookie:(admin?'__Host-tailo-session':'__Host-tailo-boutique-session')+'='+token}:{})},...(method==='POST'?{body:JSON.stringify(data)}:{})});
test('V104 API rejects anonymous, cross-origin, wrong cookie and invalid actions',async()=>{
 const store=async()=>({});
 assert.equal((await handleCustomers(req({action:'list'},{session:false}),config,store)).status,401);
 assert.equal((await handleCustomers(req({action:'list'},{admin:true}),config,store)).status,401);
 assert.equal((await handleCustomers(req({action:'list'},{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleCustomers(req({action:'bad'}),config,store)).status,400);
 assert.equal((await handleCustomers(req({action:'measurement_save',customerId:tenant}),config,store)).status,400);
});
test('V104 customer phone is normalized, not used for login identity',async()=>{
 assert.equal(normalizePhone('98765 43210'),'+919876543210');
 assert.equal(normalizePhone('+44 7123 456789'),'+447123456789');
 assert.equal(normalizePhone(''),'');
 assert.throws(()=>normalizePhone('123'));
 let args;
 const response=await handleCustomers(req({action:'customer_save',customerId:null,branchId:tenant,name:'Ananya Rao',phone:'9876543210',email:'',address:'',consent:true}),config,async(...a)=>{args=a;return{id:tenant}});
 assert.equal(response.status,200);assert.equal(args[0],await tokenHash(token));assert.equal(args[1],tenant);assert.equal(args[3].phone,'+919876543210');
});
