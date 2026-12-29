import test from 'node:test';
import assert from 'node:assert/strict';
import {handleAdmin,validateAbout} from '../worker/admin-api.ts';
import {randomToken,newTotpSecret,encryptSecret,decryptSecret,checkTotp,tokenHash} from '../worker/auth-crypto.ts';
import {generate} from '@otplib/totp';
import {crypto as otpCrypto} from '@otplib/plugin-crypto-web';
import {base32} from '@otplib/plugin-base32-scure';
const origin='https://tailo.example',key=randomToken(),token=randomToken();
const c={APP_ORIGIN:origin,GOOGLE_CLIENT_ID:'client-test',GOOGLE_CLIENT_SECRET:'not-real',TAILO_ADMIN_EMAIL:'owner@example.com',AUTH_ENCRYPTION_KEY:key};
const req=(path,{method='GET',session=false,data,requestOrigin=origin}={})=>new Request(origin+path,{method,headers:{...(method==='POST'?{'Content-Type':'application/json',Origin:requestOrigin}:{}),...(session?{Cookie:'__Host-tailo-session='+token}:{})},...(data!==undefined?{body:JSON.stringify(data)}:{})});
const s={state:'mfa_pending',email:'owner@example.com',name:'Owner',enrollmentRequired:true};
const store=(session=null)=>({session:async()=>session,dashboard:async()=>({boutiques:2}),logout:async()=>{}});
test('auth not configured is a fail-closed state',async()=>{assert.deepEqual(await (await handleAdmin(req('/api/auth/session'),null,null)).json(),{state:'unconfigured'});assert.equal((await handleAdmin(req('/api/admin/boutiques'),null,null)).status,503)});
test('admin routes reject anonymous and MFA-pending sessions',async()=>{
 assert.equal((await handleAdmin(req('/api/admin/dashboard'),c,store())).status,401);
 assert.equal((await handleAdmin(req('/api/admin/dashboard',{session:true}),c,store(s))).status,403);
 assert.equal((await handleAdmin(req('/api/admin/dashboard',{session:true}),c,store({...s,state:'authenticated'}))).status,200);
});
test('mutation rejects cross-origin even for fully authenticated principal',async()=>{
 const response=await handleAdmin(req('/api/admin/boutiques',{method:'POST',session:true,data:{name:'Bad',slug:'bad',branch:'Main'},requestOrigin:'https://evil.example'}),c,store({...s,state:'authenticated'}));
 assert.equal(response.status,403);
});
test('Google authorization request requires same-origin and stores browser-bound PKCE state',async()=>{
 let saved;
 const res=await handleAdmin(req('/api/auth/google/start',{method:'POST',data:{}}),c,{...store(),oauthStart:async(...args)=>{saved=args}});
 assert.equal(res.status,200);assert.equal(saved.length,4);
 const u=new URL((await res.json()).authorizationUrl);
 assert.equal(u.origin,'https://accounts.google.com');assert.equal(u.searchParams.get('redirect_uri'),origin+'/api/auth/callback/google');
 assert.equal(u.searchParams.get('code_challenge_method'),'S256');
 assert.equal(await tokenHash(u.searchParams.get('state')),saved[0]);
 assert.equal(u.searchParams.get('nonce'),saved[3]);
 assert.match(res.headers.get('Set-Cookie'),/HttpOnly; Secure; SameSite=Lax/);
});
test('callback without state cookie fails closed and never creates session',async()=>{
 const response=await handleAdmin(req('/api/auth/callback/google?state='+randomToken()+'&code=fake'),c,store());
 assert.equal(response.status,303);assert.equal(response.headers.get('Location'),'/admin?signin=failed');
});
test('encrypted TOTP seed round-trips and authentication code verifies with local algorithm',async()=>{
 const secret=newTotpSecret(),cipher=await encryptSecret(secret,key);
 assert.notEqual(cipher,secret);assert.equal(await decryptSecret(cipher,key),secret);
 await assert.rejects(decryptSecret(cipher,randomToken()));
 const epoch=Date.now()/1000,code=await generate({secret,crypto:otpCrypto,base32,epoch});
 assert.ok((await checkTotp(secret,code,epoch))!==null);
 assert.equal(await checkTotp(secret,'abcdef',epoch),null);
 const mock={...store(s),mfaAttempt:async()=>({state:'allowed',cipher}),mfaComplete:async(h,n,step,ci)=>h===await tokenHash(token)&&h!==n&&step===Math.floor(epoch/30)&&ci===cipher};
 const res=await handleAdmin(req('/api/auth/mfa/verify',{method:'POST',session:true,data:{code}}),c,mock);
 assert.equal(res.status,200);assert.match(res.headers.get('Set-Cookie'),/__Host-tailo-session=/);assert.doesNotMatch(res.headers.get('Set-Cookie'),new RegExp(token));
});
test('MFA attempt lock enforced and enrollment secret never returned to authenticated sessions',async()=>{
 const r=await handleAdmin(req('/api/auth/mfa/verify',{method:'POST',session:true,data:{code:'123456'}}),c,{...store(s),mfaAttempt:async()=>({state:'locked'})});
 assert.equal(r.status,429);
 assert.equal((await handleAdmin(req('/api/auth/mfa/prepare',{method:'POST',session:true,data:{}}),c,store({...s,state:'authenticated'}))).status,403);
});
test('About validation rejects dangerous URLs and missing translations; preserves text without HTML rendering',()=>{
 const t={heading:'About',body:'<script>alert(1)</script>',vision:'',mission:'',services:''};
 const a={companyName:'KiMis Digital',tagline:'',website:'https://example.com',contactEmail:'',contactPhone:'',translations:{en:t,kn:t}};
 assert.throws(()=>validateAbout({...a,website:'javascript:alert(1)'}));
 assert.throws(()=>validateAbout({...a,translations:{en:t}}));
 assert.equal(validateAbout(a).translations.en.body,t.body);
});
