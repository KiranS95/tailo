import type {AdminStore} from './admin-store';
import {base64url,sha256,tokenHash,randomToken,encryptSecret,decryptSecret,newTotpSecret,checkTotp,verifiedGoogleIdentity} from './auth-crypto.ts';
export interface AuthConfig { APP_ORIGIN:string; GOOGLE_CLIENT_ID:string; GOOGLE_CLIENT_SECRET:string; TAILO_ADMIN_EMAIL:string; AUTH_ENCRYPTION_KEY:string; }
const SESSION='__Host-tailo-session',OAUTH='__Host-tailo-oauth';
const headers={'X-Robots-Tag':'noindex, nofollow','Cache-Control':'no-store, private','X-Content-Type-Options':'nosniff','Referrer-Policy':'no-referrer','X-Frame-Options':'DENY'};
export function json(data:unknown,status=200,cookies:string[]=[]){const h=new Headers(headers);for(const c of cookies)h.append('Set-Cookie',c);return Response.json(data,{status,headers:h})}
export function redirect(path:string,cookies:string[]=[]){const h=new Headers({...headers,Location:path});for(const c of cookies)h.append('Set-Cookie',c);return new Response(null,{status:303,headers:h})}
export function cookie(name:string,value:string,maxAge:number){return `${name}=${value}; Path=/; Max-Age=${maxAge}; HttpOnly; Secure; SameSite=Lax`}
export function getCookie(request:Request,name:string){const val=(request.headers.get('Cookie')||'').split(';').map(c=>c.trim()).find(c=>c.startsWith(name+'='))?.slice(name.length+1);return val&&/^[A-Za-z0-9_-]{43}$/.test(val)?val:null}
export function validConfig(c:AuthConfig|null):c is AuthConfig {
 if(!c)return false;try{const u=new URL(c.APP_ORIGIN);return u.protocol==='https:'&&u.origin===c.APP_ORIGIN&&!!c.GOOGLE_CLIENT_ID&&!!c.GOOGLE_CLIENT_SECRET&&/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(c.TAILO_ADMIN_EMAIL)&&/^[A-Za-z0-9_-]{43}$/.test(c.AUTH_ENCRYPTION_KEY)}catch{return false}
}
const uuid=(v:unknown):v is string=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
const text=(v:unknown,max:number,min=0):v is string=>typeof v==='string'&&v.length<=max&&v.trim().length>=min;
export async function body(request:Request):Promise<Record<string,unknown>> {
 if(!request.headers.get('Content-Type')?.toLowerCase().startsWith('application/json')||!request.body)throw new InputError('Invalid request');
 const reader=request.body.getReader(),parts:Uint8Array[]=[];let count=0;
 try {for(;;){const {done,value}=await reader.read();if(done)break;count+=value.length;if(count>60000){await reader.cancel();throw new InputError('Payload too large')}parts.push(value)}}
 finally{reader.releaseLock()}
 const bytes=new Uint8Array(count);let offset=0;for(const p of parts){bytes.set(p,offset);offset+=p.length}
 let v:unknown;try{v=JSON.parse(new TextDecoder().decode(bytes))}catch{throw new InputError('Invalid JSON')}
 if(!v||typeof v!=='object'||Array.isArray(v))throw new InputError('Invalid request');
 return v as Record<string,unknown>;
}
export class InputError extends Error {}
export function validateAbout(input:Record<string,unknown>){
 if(!text(input.companyName,200,1)||!text(input.tagline,200)||!text(input.website,500)||!text(input.contactEmail,254)||!text(input.contactPhone,40))throw new InputError('Invalid company information');
 if(input.website){try{const w=new URL(input.website);if(w.protocol!=='https:'||w.username||w.password)throw Error()}catch{throw new InputError('Website must be an HTTPS URL')}}
 if(input.contactEmail&&!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(input.contactEmail))throw new InputError('Invalid contact email');
 if(input.contactPhone&&!/^[+()\d .-]{3,40}$/.test(input.contactPhone))throw new InputError('Invalid contact phone');
 if(!input.translations||typeof input.translations!=='object')throw new InputError('Translations required');
 const translations:Record<string,unknown>={};
 for(const lang of ['en','kn']){
  const t=(input.translations as Record<string,unknown>)[lang];
  if(!t||typeof t!=='object')throw new InputError('Both English and Kannada are required');
  const x=t as Record<string,unknown>;
  if(!text(x.heading,200,1)||!text(x.body,10000,1)||!text(x.vision,3000)||!text(x.mission,3000)||!text(x.services,3000))throw new InputError('Complete both language versions and check length limits');
  translations[lang]={heading:x.heading.trim(),body:x.body,vision:x.vision,mission:x.mission,services:x.services};
 }
 return {companyName:input.companyName.trim(),tagline:input.tagline,website:input.website,contactEmail:input.contactEmail,contactPhone:input.contactPhone,translations};
}
export async function handleAdmin(request:Request,c:AuthConfig|null,store:AdminStore|null):Promise<Response>{
 const url=new URL(request.url),path=url.pathname;
 if(!validConfig(c)||!store){
   return path==='/api/auth/session'&&request.method==='GET'?json({state:'unconfigured'}):json({error:'Admin sign-in is not configured'},503);
 }
 if(url.origin!==c.APP_ORIGIN)return json({error:'Invalid application origin'},400);
 if(!['GET','POST'].includes(request.method))return json({error:'Method not allowed'},405);
 if(request.method==='POST'&&request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Request origin not allowed'},403);
 const callback=c.APP_ORIGIN+'/api/auth/callback/google';
 try{
  if(path==='/api/auth/google/start'&&request.method==='POST'){
   const state=randomToken(),browser=randomToken(),verifier=randomToken(),nonce=randomToken();
   await store.oauthStart(await tokenHash(state),await tokenHash(browser),verifier,nonce);
   const google=new URL('https://accounts.google.com/o/oauth2/v2/auth');
   for(const [k,v] of Object.entries({client_id:c.GOOGLE_CLIENT_ID,redirect_uri:callback,response_type:'code',scope:'openid email profile',state,nonce,
     code_challenge:base64url(await sha256(verifier)),code_challenge_method:'S256',prompt:'select_account'}))google.searchParams.set(k,v);
   return json({authorizationUrl:google.toString()},200,[cookie(OAUTH,browser,600),cookie("__Host-tailo-boutique-oauth","",0),cookie('__Host-tailo-customer-oauth','',0)]);
  }
  if(path==='/api/auth/callback/google'&&request.method==='GET'){
   const failed=()=>redirect('/admin?signin=failed',[cookie(OAUTH,'',0)]);
   const browser=getCookie(request,OAUTH),state=url.searchParams.get('state'),code=url.searchParams.get('code');
   if(!browser||!state||!/^[A-Za-z0-9_-]{43}$/.test(state)||!code||code.length>2048)return failed();
   try{
    const saved=await store.oauthConsume(await tokenHash(state),await tokenHash(browser));if(!saved)return failed();
    const response=await fetch('https://oauth2.googleapis.com/token',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},
     body:new URLSearchParams({client_id:c.GOOGLE_CLIENT_ID,client_secret:c.GOOGLE_CLIENT_SECRET,code,code_verifier:saved.verifier,redirect_uri:callback,grant_type:'authorization_code'}),signal:AbortSignal.timeout(10000)});
    if(!response.ok)return failed();
    const result=await response.json() as {id_token?:string};
    if(!result.id_token)return failed();
    const identity=await verifiedGoogleIdentity(result.id_token,c.GOOGLE_CLIENT_ID,saved.nonce,c.TAILO_ADMIN_EMAIL);
    const token=randomToken(),hash=await tokenHash(token);
    if(!await store.beginSession(identity.sub,identity.email,identity.name,hash))return failed();
    // Revoke previous session from this browser, if any. A callback never grants admin access without MFA.
    const previous=getCookie(request,SESSION);if(previous)await store.logout(await tokenHash(previous));
    return redirect('/admin',[cookie(OAUTH,'',0),cookie(SESSION,token,600)]);
   }catch{return failed()}
  }
  const token=getCookie(request,SESSION),hash=token?await tokenHash(token):null;
  const session=hash?await store.session(hash):null;
  if(path==='/api/auth/session'&&request.method==='GET')return json(session??{state:'anonymous'});
  if(path==='/api/auth/logout'&&request.method==='POST'){
   if(hash)await store.logout(hash);
   return json({ok:true},200,[cookie(SESSION,'',0),cookie(OAUTH,'',0)]);
  }
  if(!session||!hash)return json({error:'Sign in required'},401);
  if(path==='/api/auth/mfa/prepare'&&request.method==='POST'){
   if(session.state!=='mfa_pending'||!session.enrollmentRequired)return json({error:'Enrollment not available'},403);
   const encrypted=await encryptSecret(newTotpSecret(),c.AUTH_ENCRYPTION_KEY);
   const saved=await store.mfaPrepare(hash,encrypted);if(!saved)return json({error:'Enrollment unavailable'},409);
   const secret=await decryptSecret(saved,c.AUTH_ENCRYPTION_KEY);
   const uri='otpauth://totp/'+encodeURIComponent('Tailo:'+session.email)+'?'+new URLSearchParams({secret,issuer:'Tailo',algorithm:'SHA1',digits:'6',period:'30'});
   return json({secret,uri});
  }
  if(path==='/api/auth/mfa/verify'&&request.method==='POST'){
   if(session.state!=='mfa_pending')return json({error:'MFA not pending'},403);
   const data=await body(request);
   if(!text(data.code,6,6)||!/^\d{6}$/.test(data.code))return json({error:'Enter a 6-digit code'},400);
   const attempt=await store.mfaAttempt(hash);
   if(attempt.state==='locked')return json({error:'Too many attempts. Try again in 10 minutes.'},429);
   if(attempt.state!=='allowed'||!attempt.cipher)return json({error:'MFA enrollment or sign-in required'},403);
   const secret=await decryptSecret(attempt.cipher,c.AUTH_ENCRYPTION_KEY);
   const step=await checkTotp(secret,data.code);
   if(step===null)return json({error:'Invalid or expired code'},401);
   const newToken=randomToken();
   if(!await store.mfaComplete(hash,await tokenHash(newToken),step,attempt.cipher))return json({error:'Code expired or already used. Wait for a new code.'},401);
   return json({ok:true},200,[cookie(SESSION,newToken,28800)]);
  }
  if(session.state!=='authenticated')return json({error:'Complete MFA first'},403);
  if(path==='/api/admin/dashboard'&&request.method==='GET')return json(await store.dashboard(hash));
  if(path==='/api/admin/boutiques'&&request.method==='GET')return json(await store.boutiques(hash));
  if(path==='/api/admin/boutiques'&&request.method==='POST'){
   const d=await body(request);
   if(!text(d.name,200,1)||!text(d.slug,80,3)||!/^[a-z0-9]+(-[a-z0-9]+)*$/.test(d.slug)||!text(d.branch,200,1))throw new InputError('Enter a boutique name, URL code and branch');
   return json({id:await store.createBoutique(hash,d.name,d.slug,d.branch)},201);
  }
  const statusMatch=path.match(/^\/api\/admin\/boutiques\/([^/]+)\/status$/);
  if(statusMatch&&request.method==='POST'){
   const d=await body(request);
   if(!uuid(statusMatch[1])||!text(d.status,20,1)||!['active','rejected','pending','suspended','inactive'].includes(d.status)||!text(d.reason,500,3))throw new InputError('Status and reason required');
   return await store.setBoutiqueStatus(hash,statusMatch[1],d.status,d.reason)?json({ok:true}):json({error:'Boutique not found'},404);
  }
  if(path==='/api/admin/about'&&request.method==='GET')return json(await store.about(hash));
  if(path==='/api/admin/about/draft'&&request.method==='POST'){
   const d=await body(request);
   if(d.expectedDraft!==null&&!uuid(d.expectedDraft))throw new InputError('Invalid draft reference');
   if(!d.content||typeof d.content!=='object'||Array.isArray(d.content))throw new InputError('Content required');
   const id=await store.saveAbout(hash,validateAbout(d.content as Record<string,unknown>),d.expectedDraft as string|null);
   return json({id},201);
  }
  if(path==='/api/admin/about/publish'&&request.method==='POST'){
   const d=await body(request);if(!uuid(d.id))throw new InputError('Select a saved draft');
   return await store.publishAbout(hash,d.id)?json({ok:true}):json({error:'Draft changed. Reload before publishing.'},409);
  }
  return json({error:'Not found'},404);
 }catch(e){
  if(e instanceof InputError)return json({error:e.message},400);
  const code=typeof e==='object'&&e!==null&&'code' in e?String(e.code):'';
  if(code==='23505')return json({error:'A record with this code already exists'},409);
  if(code==='40001')return json({error:'Draft changed. Reload before saving.'},409);
  if(code==='22023')return json({error:'Invalid request or status transition'},400);
  if(code==='28000')return json({error:'Sign in again'},401);
  return json({error:'Administration service temporarily unavailable'},503);
 }
}
