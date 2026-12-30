import {verify as verifyTotp} from '@otplib/totp';
import {crypto as otpCrypto} from '@otplib/plugin-crypto-web';
import {base32} from '@otplib/plugin-base32-scure';
import {createRemoteJWKSet,jwtVerify} from 'jose';

const enc=new TextEncoder();
const dec=new TextDecoder();
const googleKeys=createRemoteJWKSet(new URL('https://www.googleapis.com/oauth2/v3/certs'));
export const randomBytes=(size:number)=>crypto.getRandomValues(new Uint8Array(size));
export function base64url(data:Uint8Array){return btoa(String.fromCharCode(...data)).replace(/=/g,'').replace(/\+/g,'-').replace(/\//g,'_')}
function decode64(data:string):Uint8Array<ArrayBuffer>{
  if(!/^[A-Za-z0-9_-]+$/.test(data))throw Error('invalid encoding');
  const s=data.replace(/-/g,'+').replace(/_/g,'/');return Uint8Array.from(atob(s+'='.repeat((4-s.length%4)%4)),c=>c.charCodeAt(0));
}
export const randomToken=()=>base64url(randomBytes(32));
export async function sha256(data:string){return new Uint8Array(await crypto.subtle.digest('SHA-256',enc.encode(data)))}
export async function tokenHash(data:string){return Array.from(await sha256(data),b=>b.toString(16).padStart(2,'0')).join('')}
async function importKey(key:string){
  const raw=decode64(key);if(raw.length!==32)throw Error('invalid key length');
  return crypto.subtle.importKey('raw',raw,'AES-GCM',false,['encrypt','decrypt']);
}
export async function encryptSecret(value:string,key:string,context="tailo-admin-totp-v102"){
  const iv=randomBytes(12),k=await importKey(key);
  const bytes=new Uint8Array(await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:enc.encode(context)},k,enc.encode(value)));
  return base64url(iv)+'.'+base64url(bytes);
}
export async function decryptSecret(cipher:string,key:string,context="tailo-admin-totp-v102"){
  const parts=cipher.split('.');if(parts.length!==2)throw Error('invalid cipher');
  const iv=decode64(parts[0]);if(iv.length!==12)throw Error('invalid nonce');
  const clear=await crypto.subtle.decrypt({name:'AES-GCM',iv,additionalData:enc.encode(context)},await importKey(key),decode64(parts[1]));
  return dec.decode(clear);
}
export const newTotpSecret=()=>base32.encode(randomBytes(20),{padding:false});
export async function checkTotp(secret:string,token:string,epoch=Date.now()/1000){
  if(!/^\d{6}$/.test(token)) return null;
  const r=await verifyTotp({secret,token,crypto:otpCrypto,base32,algorithm:'sha1',digits:6,period:30,epoch,epochTolerance:30});
  return r.valid?r.timeStep:null;
}
export async function verifiedGoogleIdentity(idToken:string,clientId:string,nonce:string,adminEmail?:string){
  const {payload}=await jwtVerify(idToken,googleKeys,{issuer:['https://accounts.google.com','accounts.google.com'],
    audience:clientId,algorithms:['RS256'],maxTokenAge:'10m',requiredClaims:['exp','iat','sub','nonce','email','email_verified']});
  if(payload.nonce!==nonce||payload.email_verified!==true||typeof payload.email!=='string'||
    (adminEmail!==undefined&&payload.email.toLowerCase()!==adminEmail.toLowerCase())||typeof payload.sub!=='string'||
    !payload.sub||payload.sub.length>255||(payload.azp!==undefined&&payload.azp!==clientId)||
    (Array.isArray(payload.aud)&&payload.aud.length>1&&payload.azp!==clientId))throw Error('identity not allowed');
  if(adminEmail===undefined&&!payload.email.toLowerCase().endsWith('@gmail.com')&&
     !(typeof payload.hd==='string'&&payload.email.toLowerCase().endsWith('@'+payload.hd.toLowerCase())))throw Error('authoritative Google email required');
  return {sub:payload.sub,email:payload.email.toLowerCase(),name:(typeof payload.name==='string'?payload.name.trim():'').slice(0,200)||(adminEmail?'Super Admin':'Tailo user')};
}
