import {handleReports,reportStore} from './reports-api';
import {neon} from '@neondatabase/serverless';
import {handleApi,type AboutContent} from './api';
import {handleAdmin,type AuthConfig} from './admin-api';
import {adminStore} from './admin-store';
import {handleBoutique,boutiqueStore,handleOwnerAdmin} from './boutique-api';
import {handleCustomers,customerStore} from './customer-api';
import {handleOrders,orderStore} from './order-api';
import {handleTraining,trainingStore} from './training-api';
import {handleLearner,learnerStore,type MediaBucket} from './learner-api';
import {handleOperations,operationsStore} from './operations-api';
import {handleCompletion,completionStore} from './completion-api';
import {handleAdvancedLearning,advancedLearningStore} from './advanced-learning-api';
import {handleStorefront,storefrontStore} from './storefront-api';
import {handleSubscription,subscriptionStore} from './subscription-api';
import {handlePlatform,platformStore} from './platform-api';
import {handleCommerce,commerceStore} from './commerce-api';
import {handleFinance,financeStore} from './finance-api';
import {handleShop,shopStore} from './shop-api';
import {getCookie} from './admin-api';
interface Env extends Partial<AuthConfig>{
 DATABASE_URL?:string; ADMIN_DATABASE_URL?:string; BOUTIQUE_DATABASE_URL?:string;
 TRAINING_MEDIA?:MediaBucket;
 ASSETS:{fetch(request:Request):Promise<Response>};
}
export default {
 async fetch(request:Request,env:Env):Promise<Response>{
  const path=new URL(request.url).pathname;
  if(path.startsWith('/api/auth/')||path.startsWith('/api/admin/')||path.startsWith('/api/boutique/')||path.startsWith('/api/student/')||path.startsWith('/api/customer/')||path.startsWith('/api/storefront/')||path.startsWith('/api/certificate/')){
   const config={APP_ORIGIN:env.APP_ORIGIN||'',GOOGLE_CLIENT_ID:env.GOOGLE_CLIENT_ID||'',GOOGLE_CLIENT_SECRET:env.GOOGLE_CLIENT_SECRET||'',TAILO_ADMIN_EMAIL:env.TAILO_ADMIN_EMAIL||'',AUTH_ENCRYPTION_KEY:env.AUTH_ENCRYPTION_KEY||''};
   if(/^\/api\/(admin|boutique|student|customer)\/platform(?:\/|$)/.test(path)){
    const db=path.startsWith('/api/admin/')?env.ADMIN_DATABASE_URL:env.BOUTIQUE_DATABASE_URL;
    return handlePlatform(request,config,db?platformStore(db):null);
   }
   if(path==="/api/admin/operations"||path.startsWith("/api/boutique/operations/")||path.startsWith("/api/storefront/brand/")){
    const db=path==="/api/admin/operations"?env.ADMIN_DATABASE_URL:env.BOUTIQUE_DATABASE_URL;
    return handleOperations(request,config,db?operationsStore(db):null);
   }
   if(path.startsWith("/api/student/advanced-learning")||path.startsWith("/api/boutique/advanced-learning/"))return handleAdvancedLearning(request,config,env.BOUTIQUE_DATABASE_URL?advancedLearningStore(env.BOUTIQUE_DATABASE_URL):null,env.TRAINING_MEDIA||null);
   if(path.startsWith("/api/certificate/")||path==="/api/student/completion"||path.startsWith("/api/boutique/completion/"))return handleCompletion(request,config,env.BOUTIQUE_DATABASE_URL?completionStore(env.BOUTIQUE_DATABASE_URL):null);
   if(path.startsWith("/api/customer/")||path.startsWith("/api/storefront/")||path.startsWith("/api/boutique/storefront/")||(path==="/api/auth/callback/google"&&getCookie(request,"__Host-tailo-customer-oauth")))return handleStorefront(request,config,env.BOUTIQUE_DATABASE_URL?storefrontStore(env.BOUTIQUE_DATABASE_URL):null);
   if(path.startsWith("/api/student/")||path.startsWith("/api/boutique/learner/"))return handleLearner(request,config,env.BOUTIQUE_DATABASE_URL?learnerStore(env.BOUTIQUE_DATABASE_URL):null,env.TRAINING_MEDIA||null);
   if(path==="/api/admin/subscriptions")return handleSubscription(request,config,env.ADMIN_DATABASE_URL?subscriptionStore(env.ADMIN_DATABASE_URL,true):null,true);
   if(path.startsWith("/api/boutique/subscription/"))return handleSubscription(request,config,env.BOUTIQUE_DATABASE_URL?subscriptionStore(env.BOUTIQUE_DATABASE_URL,false):null,false);
   if(path.startsWith("/api/boutique/reports/"))return handleReports(request,config,env.BOUTIQUE_DATABASE_URL?reportStore(env.BOUTIQUE_DATABASE_URL):null);
   if(path.startsWith("/api/boutique/commerce/"))return handleCommerce(request,config,env.BOUTIQUE_DATABASE_URL?commerceStore(env.BOUTIQUE_DATABASE_URL):null);
   if(path.startsWith("/api/boutique/finance/"))return handleFinance(request,config,env.BOUTIQUE_DATABASE_URL?financeStore(env.BOUTIQUE_DATABASE_URL):null);
   if(path.startsWith("/api/boutique/shop/"))return handleShop(request,config,env.BOUTIQUE_DATABASE_URL?shopStore(env.BOUTIQUE_DATABASE_URL):null);
   if(path.startsWith("/api/boutique/training/"))return handleTraining(request,config,env.BOUTIQUE_DATABASE_URL?trainingStore(env.BOUTIQUE_DATABASE_URL):null);
   if(path.startsWith("/api/boutique/orders/"))return handleOrders(request,config,env.BOUTIQUE_DATABASE_URL?orderStore(env.BOUTIQUE_DATABASE_URL):null);
   if(path.startsWith("/api/boutique/customers/"))return handleCustomers(request,config,env.BOUTIQUE_DATABASE_URL?customerStore(env.BOUTIQUE_DATABASE_URL):null);
   if(path.startsWith("/api/admin/access/"))return handleOwnerAdmin(request,config,env.ADMIN_DATABASE_URL);
   if(path.startsWith("/api/boutique/")||(path==="/api/auth/callback/google"&&getCookie(request,"__Host-tailo-boutique-oauth")))return handleBoutique(request,config,env.BOUTIQUE_DATABASE_URL?boutiqueStore(env.BOUTIQUE_DATABASE_URL):null);
   try{return await handleAdmin(request,config,env.ADMIN_DATABASE_URL?adminStore(env.ADMIN_DATABASE_URL):null)}catch{return Response.json({error:'Administration service temporarily unavailable'},{status:503,headers:{'Cache-Control':'no-store'}})}
  }
  if(path==='/api'||path.startsWith('/api/')){
   return handleApi(request,{async readAbout(language){
    if(!env.DATABASE_URL)return null;
    const sql=neon(env.DATABASE_URL);
    // Backwards-compatible if migration 002 has not been applied yet.
    const [row]=await sql`SELECT * FROM tailo.public_about WHERE language IN (${language},'en')
      ORDER BY (language = ${language}) DESC LIMIT 1`;
    if(!row)return null;
    const {company_name,tagline,language:lang,heading,body,website,contact_email,contact_phone,vision,mission,services}=row;
    return {company_name,tagline,language:lang,heading,body,website,contact_email,contact_phone,vision,mission,services} as AboutContent;
   }});
  }
  const res=await env.ASSETS.fetch(request);
  const h=new Headers(res.headers);
  h.set('Referrer-Policy','no-referrer');h.set('X-Content-Type-Options','nosniff');h.set('X-Frame-Options','DENY');
  h.set('Content-Security-Policy',"default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; font-src 'self'; media-src 'self'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'; form-action 'self'");
  h.set('X-Robots-Tag','noindex, nofollow');
  return new Response(res.body,{status:res.status,statusText:res.statusText,headers:h});
 }
};
