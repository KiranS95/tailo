import test from 'node:test';
import assert from 'node:assert/strict';
import {handleBoutique,handleOwnerAdmin} from '../worker/boutique-api.ts';
import {randomToken,tokenHash} from '../worker/auth-crypto.ts';
const origin='https://tailo.example',token=randomToken(),config={APP_ORIGIN:origin,GOOGLE_CLIENT_ID:'test',GOOGLE_CLIENT_SECRET:'test',TAILO_ADMIN_EMAIL:'admin@gmail.com',AUTH_ENCRYPTION_KEY:randomToken()};
const tenant='00000000-0000-4000-8000-000000000001',path='/api/boutique/workspaces/'+tenant;
const req=(p,{method='GET',session=false,admin=false,body={},requestOrigin=origin}={})=>new Request(origin+p,{method,headers:{...(method==='POST'?{'Content-Type':'application/json',Origin:requestOrigin}:{}),...(session?{Cookie:(admin?'__Host-tailo-session':'__Host-tailo-boutique-session')+'='+token}:{})},...(method==='POST'?{body:JSON.stringify(body)}:{})});
const store=state=>({session:async()=>({state,email:'staff@gmail.com',name:'Staff'}),workspace:async(...a)=>({tenant:a[1],action:a[2]})});
test('V103 missing config and wrong cookie fail closed',async()=>{
 assert.deepEqual(await (await handleBoutique(req('/api/boutique/auth/session'),null,null)).json(),{state:'unconfigured'});
 assert.equal((await handleBoutique(req(path,{session:true,admin:true}),config,store('authenticated'))).status,401);
 assert.equal((await handleBoutique(req(path,{session:true}),config,store('mfa_pending'))).status,403);
 assert.equal((await handleOwnerAdmin(req('/api/admin/access/'+tenant,{session:true}),config,'fake')).status,401);
});
test('V103 workspace routes validate input and origin',async()=>{
 assert.equal((await handleBoutique(req(path,{session:true,method:'POST',requestOrigin:'https://evil.example',body:{action:'read'}}),config,store('authenticated'))).status,403);
 assert.equal((await handleBoutique(req(path,{session:true,method:'POST',body:{action:'invite',email:'bad',roleId:tenant,branchIds:[]}}),config,store('authenticated'))).status,400);
 assert.deepEqual(await (await handleBoutique(req(path,{session:true}),config,store('authenticated'))).json(),{tenant,action:'read'});
});
test('V103 OAuth uses existing callback and separate browser-bound state',async()=>{
 let saved;
 const r=await handleBoutique(req('/api/boutique/auth/google/start',{method:'POST'}),config,{start:async(...args)=>saved=args});
 const u=new URL((await r.json()).authorizationUrl);
 assert.equal(u.searchParams.get('redirect_uri'),origin+'/api/auth/callback/google');
 assert.equal(await tokenHash(u.searchParams.get('state')),saved[0]);
 assert.equal(u.searchParams.get('code_challenge_method'),'S256');
 assert.match(r.headers.get('set-cookie'),/__Host-tailo-boutique-oauth=/);
 const fail=await handleBoutique(req('/api/auth/callback/google?code=fake'),config,{});
 assert.equal(fail.status,303);assert.equal(fail.headers.get('location'),'/boutique?signin=failed');
});
