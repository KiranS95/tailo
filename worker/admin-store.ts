import {neon} from '@neondatabase/serverless';
export type Session = {state:'mfa_pending'|'authenticated';email:string;name:string;enrollmentRequired:boolean};
export type OAuthState={verifier:string;nonce:string};
export type MfaAttempt={state:'allowed'|'locked'|'invalid'|'enrollment_required';cipher?:string};
export interface AdminStore {
 oauthStart(state:string,browser:string,verifier:string,nonce:string):Promise<void>;
 oauthConsume(state:string,browser:string):Promise<OAuthState|null>;
 beginSession(sub:string,email:string,name:string,token:string):Promise<boolean>;
 session(hash:string):Promise<Session|null>;
 mfaPrepare(hash:string,cipher:string):Promise<string|null>;
 mfaAttempt(hash:string):Promise<MfaAttempt>;
 mfaComplete(hash:string,newHash:string,step:number,cipher:string):Promise<boolean>;
 logout(hash:string):Promise<void>;
 dashboard(hash:string):Promise<unknown>;
 boutiques(hash:string):Promise<unknown>;
 createBoutique(hash:string,name:string,slug:string,branch:string):Promise<string>;
 setBoutiqueStatus(hash:string,id:string,status:string,reason:string):Promise<boolean>;
 about(hash:string):Promise<unknown>;
 saveAbout(hash:string,payload:unknown,expected:string|null):Promise<string>;
 publishAbout(hash:string,id:string):Promise<boolean>;
}
export function adminStore(connection:string):AdminStore{
 const sql=neon(connection);
 return {
  async oauthStart(state,browser,verifier,nonce){await sql`select tailo.v102_oauth_start(${state},${browser},${verifier},${nonce})`},
  async oauthConsume(state,browser){const [r]=await sql`select tailo.v102_oauth_consume(${state},${browser}) as result`;return r.result as OAuthState|null},
  async beginSession(sub,email,name,token){const [r]=await sql`select tailo.v102_begin_admin_session(${sub},${email},${name},${token}) as result`;return r.result===true},
  async session(hash){const [r]=await sql`select tailo.v102_session(${hash}) as result`;return r.result as Session|null},
  async mfaPrepare(hash,cipher){const [r]=await sql`select tailo.v102_mfa_prepare(${hash},${cipher}) as result`;return r.result as string|null},
  async mfaAttempt(hash){const [r]=await sql`select tailo.v102_mfa_attempt(${hash}) as result`;return r.result as MfaAttempt},
  async mfaComplete(hash,newHash,step,cipher){const [r]=await sql`select tailo.v102_mfa_complete(${hash},${newHash},${step}::bigint,${cipher}) as result`;return r.result===true},
  async logout(hash){await sql`select tailo.v102_logout(${hash})`},
  async dashboard(hash){const [r]=await sql`select tailo.v102_dashboard(${hash}) as result`;return r.result},
  async boutiques(hash){const [r]=await sql`select tailo.v102_boutiques(${hash}) as result`;return r.result},
  async createBoutique(hash,name,slug,branch){const [r]=await sql`select tailo.v102_create_boutique(${hash},${name},${slug},${branch}) as result`;return r.result as string},
  async setBoutiqueStatus(hash,id,status,reason){const [r]=await sql`select tailo.v102_set_boutique_status(${hash},${id}::uuid,${status},${reason}) as result`;return r.result===true},
  async about(hash){const [r]=await sql`select tailo.v102_about_snapshot(${hash}) as result`;return r.result},
  async saveAbout(hash,payload,expected){const [r]=await sql`select tailo.v102_save_about(${hash},${JSON.stringify(payload)}::jsonb,${expected}::uuid) as result`;return r.result as string},
  async publishAbout(hash,id){const [r]=await sql`select tailo.v102_publish_about(${hash},${id}::uuid) as result`;return r.result===true},
 };
}
