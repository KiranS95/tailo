import test from 'node:test';
import assert from 'node:assert/strict';
import {handleSubscription} from '../worker/subscription-api.ts';
import {randomToken,tokenHash} from '../worker/auth-crypto.ts';
const origin='https://tailo.example',token=randomToken(),config={APP_ORIGIN:origin,GOOGLE_CLIENT_ID:'client',GOOGLE_CLIENT_SECRET:'test',TAILO_ADMIN_EMAIL:'admin@gmail.com',AUTH_ENCRYPTION_KEY:randomToken()},tenant='00000000-0000-4000-8000-000000000001';
const req=(admin,action,{cookie=admin?'__Host-tailo-session':'__Host-tailo-boutique-session',requestOrigin=origin,method='POST'}={})=>new Request(origin+(admin?'/api/admin/subscriptions':'/api/boutique/subscription/'+tenant),{method,headers:{'Content-Type':'application/json',Origin:requestOrigin,...(cookie?{Cookie:cookie+'='+token}:{})},...(method==='POST'?{body:JSON.stringify({action})}:{})});
test('V108.1 API separates administrator and boutique sessions, rejects unauthorized actions and cross-origin',async()=>{
 let args;const store=async(...a)=>{args=a;return {ok:true}};
 assert.equal((await handleSubscription(req(true,'setup',{cookie:'__Host-tailo-boutique-session'}),config,store,true)).status,401);
 assert.equal((await handleSubscription(req(false,'read',{cookie:'__Host-tailo-session'}),config,store,false)).status,401);
 assert.equal((await handleSubscription(req(false,'read',{requestOrigin:'https://evil.example'}),config,store,false)).status,403);
 assert.equal((await handleSubscription(req(true,'setup',{method:'GET'}),config,store,true)).status,405);
 assert.equal((await handleSubscription(req(false,'assign'),config,store,false)).status,400);
 assert.equal((await handleSubscription(req(true,'setup'),config,store,true)).status,200);assert.equal(args[0],await tokenHash(token));assert.equal(args[1],null);
 assert.equal((await handleSubscription(req(false,'read'),config,store,false)).status,200);assert.equal(args[1],tenant);
 const res=await handleSubscription(req(true,'setup'),config,async()=>{throw Error('private detail')},true);assert.equal(res.status,503);assert.ok(!(await res.text()).includes('private detail'));
});
