import {neon} from '@neondatabase/serverless';
import {json,redirect,cookie,getCookie,validConfig,body,InputError,type AuthConfig} from './admin-api.ts';
import {base64url,sha256,tokenHash,randomToken,verifiedGoogleIdentity} from './auth-crypto.ts';
type Data=Record<string,unknown>;
const SESSION='__Host-tailo-customer-session',OAUTH='__Host-tailo-customer-oauth',slugRx=/^[a-z0-9](?:[a-z0-9-]{1,78})[a-z0-9]$/,uuidRx=/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
export interface StorefrontStore{start(a:string,b:string,c:string,d:string,e:string):Promise<void>;consume(a:string,b:string):Promise<{verifier:string;nonce:string;slug:string}|null>;begin(a:string,b:string,c:string,d:string):Promise<boolean>;logout(a:string):Promise<void>;publicData(a:string|null,b:string|null,c:string):Promise<unknown>;gallery(a:string,b:string,c:number|null,d:string|null):Promise<unknown>;productPhoto(a:string,b:string,c:string,d:number):Promise<unknown>;customer(a:string|null,b:string,c:string,d:Data):Promise<unknown>;manage(a:string,b:string,c:string,d:Data):Promise<unknown>}
export function storefrontStore(connection:string):StorefrontStore{const sql=neon(connection);return {
 async start(a,b,c,d,e){await sql`select tailo.v113_oauth_start(${a},${b},${c},${d},${e})`},async consume(a,b){return (await sql`select tailo.v113_oauth_consume(${a},${b}) result`)[0].result},
 async begin(a,b,c,d){return (await sql`select tailo.v113_begin(${a},${b},${c},${d}) result`)[0].result===true},async logout(a){await sql`select tailo.v113_logout(${a})`},
 async publicData(a,b,c){return (await sql`select tailo.v113_public(${a},${b}::uuid,${c}) result`)[0].result},
 async gallery(a,b,c,d){return (await sql`select tailo.v122_gallery(${a},${b}::uuid,${c}::int,${d}::uuid) result`)[0].result},
 async productPhoto(a,b,c,d){return (await sql`select tailo.v124_public_product_photo(${a},${b}::uuid,${c}::uuid,${d}::int) result`)[0].result},
 async customer(a,b,c,d){return (await sql`select tailo.v113_customer(${a},${b},${c},${JSON.stringify(d)}::jsonb) result`)[0].result},
 async manage(a,b,c,d){return (await sql`select tailo.v113_manage(${a},${b}::uuid,${c},${JSON.stringify(d)}::jsonb) result`)[0].result}
}}
function fail(e:unknown){if(e instanceof InputError)return json({error:e.message},400);const code=e&&typeof e==='object'&&'code'in e?String(e.code):'',msg=e instanceof Error?e.message:'';const descriptions:Record<string,string>={gallery_changed:'The public design has changed or is no longer available. Refresh the catalogue.',request_conflict:'This request reference has already been used. Refresh your requests.',customer_design_agreement_required:'The customer-selected design, price and date must match the request. Reject and request a new submission if changes are needed.',store_not_available:'This storefront or service is not accepting new requests.',customer_approval_required:'Your boutique must approve and link your account first.',verification_required:'Verify the customer identity and consent before linking or sharing.',existing_customer_check:'An existing profile may match. Review and link the verified record instead of creating a duplicate.',customer_link_conflict:'This profile cannot be linked. Check branch, email, consent and existing link.',registration_exists:'Registration already pending or approved.',registration_state_changed:'Registration changed. Refresh.',request_not_pending:'This request is no longer pending.',price_or_stock_changed:'Stock or price changed. Refresh the catalogue and submit again.',price_changed:'Price changed. Refresh or reject and request a new submission.',insufficient_stock:'Stock is no longer available. Reject or wait for receipts.',design_changed:'Design options changed. Reopen the request review.',design_selection_required:'Choose required design options and verify them with the customer.',invalid_design_option:'Select current valid design options.',calendar_closed:'The selected date is a non-working day or blocked.',capacity_exceeded:'Capacity is full for the selected due date.',invalid_due_date:'Select a valid delivery date within the branch lead time.',consent_required:'Choose an active branch and provide consent.',too_many_requests:'Too many open requests. Withdraw or wait for decisions.',reason_required:'Enter a rejection reason.',subscription_expired:'Subscription expired; new requests are restricted.',subscription_feature_unavailable:'This plan does not permit new work in the module.'};
 const known=Object.entries(descriptions).find(([k])=>msg.includes(k))?.[1];if(['42501','28000'].includes(code))return json({error:known||'Access denied.'},403);if(['22023','22P02','23505','23514','23502','23503','22003'].includes(code))return json({error:known||'Check entered details.'},400);return json({error:'Storefront service temporarily unavailable.'},503)}
function publicJpeg(x:unknown){
 const encoded=(x as {image?:unknown}|null)?.image;
 if(typeof encoded!=='string'||encoded.length>40000||encoded.length%4!==0||!encoded.startsWith('/9j/')||!/^[A-Za-z0-9+/]+={0,2}$/.test(encoded))return json({error:'Image unavailable'},404);
 try{
  const raw=atob(encoded),bytes=Uint8Array.from(raw,ch=>ch.charCodeAt(0));
  if(bytes.length<4||bytes[0]!==255||bytes[1]!==216||bytes[bytes.length-2]!==255||bytes[bytes.length-1]!==217)return json({error:'Image unavailable'},404);
  return new Response(bytes,{headers:{'Content-Type':'image/jpeg','Cache-Control':'no-store','X-Content-Type-Options':'nosniff','Cross-Origin-Resource-Policy':'same-origin','X-Robots-Tag':'noindex, nofollow','Referrer-Policy':'no-referrer'}});
 }catch{return json({error:'Image unavailable'},404)}
}
export async function handleStorefront(request:Request,c:AuthConfig|null,s:StorefrontStore|null){
 const url=new URL(request.url),path=url.pathname,method=request.method;
 if(!s)return json({error:'Storefront unavailable'},503);
 if(method==='POST'&&request.headers.get('Origin')!==url.origin)return json({error:'Invalid origin'},403);
 try{
 if(method==='GET'&&path==='/api/storefront/directory')return json(await s.publicData(null,null,url.searchParams.get('q')||''));
 const pub=path.match(/^\/api\/storefront\/shop\/([^/]+)$/);if(pub&&method==='GET'){const branch=url.searchParams.get('branch');if(!slugRx.test(pub[1])||branch&&!uuidRx.test(branch))return json({error:'Not found'},404);const x=await s.publicData(pub[1],branch,url.searchParams.get('q')||'');return x?json(x):json({error:'Storefront not published'},404)}
 const photo=path.match(/^\/api\/storefront\/product-photo\/([^/]+)\/([^/]+)\/([^/]+)\/([^/]+)$/);
 if(photo&&method==='GET'){
  const [,slug,branch,variant,revision]=photo;
  if(!slugRx.test(slug)||!uuidRx.test(branch)||!uuidRx.test(variant)||!/^[1-9][0-9]{0,9}$/.test(revision)||Number(revision)>2147483647)return json({error:'Not found'},404);
  return publicJpeg(await s.productPhoto(slug,branch,variant,Number(revision)));
 }
 const gallery=path.match(/^\/api\/storefront\/design\/([^/]+)\/([^/]+)(?:\/([^/]+)\/([^/]+))?$/);
 if(gallery&&method==='GET'){
  const [,slug,service,version,option]=gallery;
  if(!slugRx.test(slug)||!uuidRx.test(service)||(version!==undefined&&(!/^[1-9][0-9]{0,9}$/.test(version)||Number(version)>2147483647||!uuidRx.test(option))))return json({error:'Not found'},404);
  const x=await s.gallery(slug,service,version===undefined?null:Number(version),option??null);
  if(!x)return json({error:'Design gallery unavailable'},404);
  if(!option)return json(x);
  return publicJpeg(x);
 }
 if(!validConfig(c)||url.origin!==c.APP_ORIGIN)return json({error:'Customer authentication not configured'},503);
 const callback=c.APP_ORIGIN+'/api/auth/callback/google';
 if(path==='/api/customer/auth/google/start'&&method==='POST'){
  const d=await body(request),slug=d.slug;if(typeof slug!=='string'||!slugRx.test(slug))throw new InputError('Choose a boutique.');
  const state=randomToken(),browser=randomToken(),verifier=randomToken(),nonce=randomToken();await s.start(await tokenHash(state),await tokenHash(browser),verifier,nonce,slug);
  const google=new URL('https://accounts.google.com/o/oauth2/v2/auth');for(const [k,v] of Object.entries({client_id:c.GOOGLE_CLIENT_ID,redirect_uri:callback,response_type:'code',scope:'openid email profile',state,nonce,code_challenge:base64url(await sha256(verifier)),code_challenge_method:'S256',prompt:'select_account'}))google.searchParams.set(k,v);
  return json({authorizationUrl:google.toString()},200,[cookie(OAUTH,browser,600),cookie('__Host-tailo-oauth','',0),cookie('__Host-tailo-boutique-oauth','',0)]);
 }
 if(path==='/api/auth/callback/google'&&method==='GET'){
  let back='/stores';const failed=()=>redirect(back+'?signin=failed',[cookie(OAUTH,'',0)]);
  const browser=getCookie(request,OAUTH),state=url.searchParams.get('state'),code=url.searchParams.get('code');if(!browser||!state||!/^[A-Za-z0-9_-]{43}$/.test(state)||!code||code.length>2048)return failed();
  try{const saved=await s.consume(await tokenHash(state),await tokenHash(browser));if(!saved||!slugRx.test(saved.slug))return failed();back='/store/'+saved.slug;
   const response=await fetch('https://oauth2.googleapis.com/token',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:new URLSearchParams({client_id:c.GOOGLE_CLIENT_ID,client_secret:c.GOOGLE_CLIENT_SECRET,code,code_verifier:saved.verifier,redirect_uri:callback,grant_type:'authorization_code'}),signal:AbortSignal.timeout(10000)});
   if(!response.ok)return failed();const result=await response.json() as {id_token?:string};if(!result.id_token)return failed();const identity=await verifiedGoogleIdentity(result.id_token,c.GOOGLE_CLIENT_ID,saved.nonce),token=randomToken();if(!await s.begin(identity.sub,identity.email,identity.name,await tokenHash(token)))return failed();const previous=getCookie(request,SESSION);if(previous)await s.logout(await tokenHash(previous));return redirect(back,[cookie(OAUTH,'',0),cookie(SESSION,token,28800)]);
  }catch{return failed()}
 }
 const own=path.match(/^\/api\/boutique\/storefront\/([^/]+)$/);
 if(own&&method==='POST'){if(!uuidRx.test(own[1]))return json({error:'Not found'},404);const token=getCookie(request,'__Host-tailo-boutique-session');if(!token)return json({error:'Sign in required'},401);const d=await body(request);if(typeof d.action!=='string'||!['setup','settings_save','registration_decide','sharing','link_search','request_decide'].includes(d.action))throw new InputError('Invalid action');return json(await s.manage(await tokenHash(token),own[1],d.action,d))}
 const token=getCookie(request,SESSION),hash=token?await tokenHash(token):null;
 if(path==='/api/customer/auth/logout'&&method==='POST'){if(hash)await s.logout(hash);return json({ok:true},200,[cookie(SESSION,'',0),cookie(OAUTH,'',0)])}
 const m=path.match(/^\/api\/customer\/store\/([^/]+)$/);
 if(m&&method==='POST'){if(!slugRx.test(m[1]))return json({error:'Not found'},404);const d=await body(request);if(typeof d.action!=='string'||!['session','register','profile','orders','request','withdraw'].includes(d.action))throw new InputError('Invalid action');if(!hash&&d.action!=='session')return json({error:'Sign in required'},401);return json(await s.customer(hash,m[1],d.action,d))}
 return json({error:'Not found'},404);
 }catch(e){return fail(e)}
}
