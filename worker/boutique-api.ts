import {neon} from '@neondatabase/serverless';
import {json,redirect,cookie,getCookie,validConfig,body,InputError,type AuthConfig} from './admin-api.ts';
import {base64url,sha256,tokenHash,randomToken,encryptSecret,decryptSecret,newTotpSecret,checkTotp,verifiedGoogleIdentity} from './auth-crypto.ts';
const SESSION='__Host-tailo-boutique-session',OAUTH='__Host-tailo-boutique-oauth',CTX='tailo-boutique-totp-v103';
const UUID=/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
const id=(v:unknown):v is string=>typeof v==='string'&&UUID.test(v);
const str=(v:unknown,max:number,min=0):v is string=>typeof v==='string'&&v.length<=max&&v.trim().length>=min;
const email=(v:unknown)=>str(v,254,3)&&/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(v);
type Config=AuthConfig;
type Session={state:'mfa_pending'|'authenticated';email:string;name:string;enrollmentRequired:boolean;memberships:unknown[]};
export interface BoutiqueStore{
 start(state:string,browser:string,verifier:string,nonce:string):Promise<void>;
 consume(state:string,browser:string):Promise<{verifier:string;nonce:string}|null>;
 begin(sub:string,email:string,name:string,hash:string):Promise<boolean>;
 session(hash:string):Promise<Session|null>;
 prepare(hash:string,cipher:string):Promise<string|null>;
 attempt(hash:string):Promise<{state:string;cipher?:string}>;
 complete(hash:string,newHash:string,step:number,cipher:string):Promise<boolean>;
 logout(hash:string):Promise<void>;
 workspace(hash:string,boutique:string,action:string,data:unknown):Promise<unknown>;
}
export function boutiqueStore(connection:string):BoutiqueStore{
 const sql=neon(connection);
 return {
  async start(a,b,c,d){await sql`select tailo.v103_oauth_start(${a},${b},${c},${d})`},
  async consume(a,b){return (await sql`select tailo.v103_oauth_consume(${a},${b}) result`)[0].result},
  async begin(a,b,c,d){return (await sql`select tailo.v103_begin_session(${a},${b},${c},${d}) result`)[0].result===true},
  async session(a){return (await sql`select tailo.v103_session(${a}) result`)[0].result},
  async prepare(a,b){return (await sql`select tailo.v103_mfa_prepare(${a},${b}) result`)[0].result},
  async attempt(a){return (await sql`select tailo.v103_mfa_attempt(${a}) result`)[0].result},
  async complete(a,b,c,d){return (await sql`select tailo.v103_mfa_complete(${a},${b},${c}::bigint,${d}) result`)[0].result===true},
  async logout(a){await sql`select tailo.v103_logout(${a})`},
  async workspace(a,b,c,d){return (await sql`select tailo.v103_workspace(${a},${b}::uuid,${c},${JSON.stringify(d)}::jsonb) result`)[0].result}
 };
}
function failure(e:unknown){
 if(e instanceof InputError)return json({error:e.message},400);
 const code=e&&typeof e==='object'&&'code' in e?String(e.code):'';
 if(code==='23505')return json({error:'This code or invitation already exists. Revoke the old invitation before issuing another.'},409);
 if(code==='28000')return json({error:'Sign in again or check your boutique access.'},403);
 if(code==='42501'&&e instanceof Error){if(e.message.includes('subscription_expired'))return json({error:'Subscription expired. Renew to start new business; existing work remains accessible.'},403);if(e.message.includes('subscription_feature_unavailable'))return json({error:'This plan does not allow new work in this module.'},403);if(e.message.includes('subscription_branch_limit'))return json({error:'Plan branch limit reached. Contact KiMis Digital.'},403)}
 if(code==='42501')return json({error:'Owner permission required.'},403);
 if(['22023','22P02','23514','23503'].includes(code)){
   const msg=e instanceof Error?e.message:'';
   return json({error:msg.includes('branch_limit_reached')?'Branch limit reached. Ask the Super Admin to increase the limit.':'Invalid details, branch, role or entitlement.'},400);
 }
 return json({error:'Boutique service temporarily unavailable'},503);
}
function validate(action:string,d:Record<string,unknown>){
 if(action==='branch'&&((d.id!==null&&!id(d.id))||!str(d.code,40,1)||!str(d.name,200,1)||typeof d.active!=='boolean'))throw new InputError('Enter code, branch name and status.');
 if(action==='role'&&((d.id!==null&&!id(d.id))||!str(d.code,40,1)||!str(d.name,200,1)||!Array.isArray(d.permissions)||d.permissions.length>100||!d.permissions.every(v=>str(v,80,1))))throw new InputError('Enter a valid role and permissions.');
 if(action==='invite'&&(!email(d.email)||!id(d.roleId)||!Array.isArray(d.branchIds)||!d.branchIds.length||d.branchIds.length>100||!d.branchIds.every(id)))throw new InputError('Verified Google email, role and branches required.');
 if(action==='revoke'&&!id(d.id))throw new InputError('Invalid invitation.');
 if(action==='settings'&&(!str(d.name,200,1)||!str(d.email,254)||(d.email!==''&&!email(d.email))||!str(d.phone,40)||!str(d.address,1000)||typeof d.staffMfa!=='boolean'))throw new InputError('Check boutique contact and security settings.');
}
export async function handleOwnerAdmin(request:Request,c:Config|null,connection?:string){
 if(!validConfig(c)||!connection)return json({error:'Administration service unavailable'},503);
 const url=new URL(request.url),match=url.pathname.match(/^\/api\/admin\/access\/([^/]+)$/);
 if(!match||!id(match[1]))return json({error:'Not found'},404);
 if(url.origin!==c.APP_ORIGIN)return json({error:'Invalid origin'},400);
 if(!['GET','POST'].includes(request.method))return json({error:'Method not allowed'},405);
 if(request.method==='POST'&&request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Request origin not allowed'},403);
 const token=getCookie(request,'__Host-tailo-session');if(!token)return json({error:'Sign in required'},401);
 try{
  const d=request.method==='GET'?{}:await body(request),action=request.method==='GET'?'read':d.action;
  if(action!=='read'&&action!=='invite'&&action!=='revoke'&&action!=='limit')throw new InputError('Invalid action');
  if(action==='invite'&&!email(d.email))throw new InputError('Enter a verified Google email.');
  if(action==='revoke'&&!id(d.id))throw new InputError('Invalid invitation.');
  if(action==='limit'&&(!Number.isInteger(d.branchLimit)||Number(d.branchLimit)<1||Number(d.branchLimit)>100))throw new InputError('Branch limit must be 1–100.');
  const sql=neon(connection);
  return json((await sql`select tailo.v103_admin_access(${await tokenHash(token)},${match[1]}::uuid,${action},${JSON.stringify(d)}::jsonb) result`)[0].result);
 }catch(e){return failure(e)}
}
export async function handleBoutique(request:Request,c:Config|null,store:BoutiqueStore|null){
 const url=new URL(request.url),path=url.pathname;
 if(!validConfig(c)||!store)return path==='/api/boutique/auth/session'?json({state:'unconfigured'}):json({error:'Boutique access is not configured'},503);
 if(url.origin!==c.APP_ORIGIN)return json({error:'Invalid application origin'},400);
 if(!['GET','POST'].includes(request.method))return json({error:'Method not allowed'},405);
 if(request.method==='POST'&&request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Request origin not allowed'},403);
 const callback=c.APP_ORIGIN+'/api/auth/callback/google';
 try{
  if(path==='/api/boutique/auth/google/start'&&request.method==='POST'){
   const state=randomToken(),browser=randomToken(),verifier=randomToken(),nonce=randomToken();
   await store.start(await tokenHash(state),await tokenHash(browser),verifier,nonce);
   const google=new URL('https://accounts.google.com/o/oauth2/v2/auth');
   for(const [k,v] of Object.entries({client_id:c.GOOGLE_CLIENT_ID,redirect_uri:callback,response_type:'code',scope:'openid email profile',state,nonce,code_challenge:base64url(await sha256(verifier)),code_challenge_method:'S256',prompt:'select_account'}))google.searchParams.set(k,v);
   return json({authorizationUrl:google.toString()},200,[cookie(OAUTH,browser,600),cookie('__Host-tailo-oauth','',0),cookie('__Host-tailo-customer-oauth','',0)]);
  }
  if(path==='/api/auth/callback/google'&&request.method==='GET'){
   const failed=()=>redirect('/boutique?signin=failed',[cookie(OAUTH,'',0)]);
   const browser=getCookie(request,OAUTH),state=url.searchParams.get('state'),code=url.searchParams.get('code');
   if(!browser||!state||!/^[A-Za-z0-9_-]{43}$/.test(state)||!code||code.length>2048)return failed();
   try{
    const saved=await store.consume(await tokenHash(state),await tokenHash(browser));if(!saved)return failed();
    const response=await fetch('https://oauth2.googleapis.com/token',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},
     body:new URLSearchParams({client_id:c.GOOGLE_CLIENT_ID,client_secret:c.GOOGLE_CLIENT_SECRET,code,code_verifier:saved.verifier,redirect_uri:callback,grant_type:'authorization_code'}),signal:AbortSignal.timeout(10000)});
    if(!response.ok)return failed();const result=await response.json() as {id_token?:string};if(!result.id_token)return failed();
    const identity=await verifiedGoogleIdentity(result.id_token,c.GOOGLE_CLIENT_ID,saved.nonce);
    const token=randomToken();if(!await store.begin(identity.sub,identity.email,identity.name,await tokenHash(token)))return failed();
    const previous=getCookie(request,SESSION);if(previous)await store.logout(await tokenHash(previous));
    return redirect('/boutique',[cookie(OAUTH,'',0),cookie(SESSION,token,28800)]);
   }catch{return failed()}
  }
  const token=getCookie(request,SESSION),hash=token?await tokenHash(token):null,session=hash?await store.session(hash):null;
  if(path==='/api/boutique/auth/session'&&request.method==='GET')return json(session??{state:'anonymous'});
  if(path==='/api/boutique/auth/logout'&&request.method==='POST'){if(hash)await store.logout(hash);return json({ok:true},200,[cookie(SESSION,'',0),cookie(OAUTH,'',0)])}
  if(!hash||!session)return json({error:'Sign in required'},401);
  if(path==='/api/boutique/auth/mfa/prepare'&&request.method==='POST'){
   if(session.state!=='mfa_pending'||!session.enrollmentRequired)return json({error:'Enrollment not available'},403);
   const saved=await store.prepare(hash,await encryptSecret(newTotpSecret(),c.AUTH_ENCRYPTION_KEY,CTX));if(!saved)return json({error:'Enrollment unavailable'},409);
   const secret=await decryptSecret(saved,c.AUTH_ENCRYPTION_KEY,CTX);
   return json({secret,uri:'otpauth://totp/'+encodeURIComponent('Tailo Boutique:'+session.email)+'?'+new URLSearchParams({secret,issuer:'Tailo Boutique',algorithm:'SHA1',digits:'6',period:'30'})});
  }
  if(path==='/api/boutique/auth/mfa/verify'&&request.method==='POST'){
   if(session.state!=='mfa_pending')return json({error:'MFA not pending'},403);
   const d=await body(request);if(!str(d.code,6,6)||!/^\d{6}$/.test(d.code))throw new InputError('Enter a 6-digit code');
   const attempt=await store.attempt(hash);if(attempt.state==='locked')return json({error:'Too many attempts. Try again in 10 minutes.'},429);
   if(attempt.state!=='allowed'||!attempt.cipher)return json({error:'Sign in or enroll authenticator first'},403);
   const step=await checkTotp(await decryptSecret(attempt.cipher,c.AUTH_ENCRYPTION_KEY,CTX),d.code);if(step===null)return json({error:'Invalid or expired code'},401);
   const fresh=randomToken();if(!await store.complete(hash,await tokenHash(fresh),step,attempt.cipher))return json({error:'Code expired or already used'},401);
   return json({ok:true},200,[cookie(SESSION,fresh,28800)]);
  }
  if(session.state!=='authenticated')return json({error:'Complete MFA first'},403);
  const match=path.match(/^\/api\/boutique\/workspaces\/([^/]+)$/);if(!match||!id(match[1]))return json({error:'Not found'},404);
  const d=request.method==='GET'?{}:await body(request),action=request.method==='GET'?'read':d.action;
  if(typeof action!=='string'||!['read','branch','role','invite','revoke','settings'].includes(action))throw new InputError('Invalid action');
  validate(action,d);
  return json(await store.workspace(hash,match[1],action,d));
 }catch(e){return failure(e)}
}
