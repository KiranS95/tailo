import {neon} from '@neondatabase/serverless';
import {json,body,getCookie,validConfig,InputError,type AuthConfig} from './admin-api.ts';
import {tokenHash} from './auth-crypto.ts';
type Data=Record<string,unknown>;
export type ShopStore=(hash:string,tenant:string,action:string,data:Data)=>Promise<unknown>;
export function shopStore(connection:string):ShopStore{const sql=neon(connection);return async(hash,tenant,action,data)=>(await sql`select tailo.v110_shop(${hash},${tenant}::uuid,${action},${JSON.stringify(data)}::jsonb) result`)[0].result}
const actions=['setup','categories','products','variants','category_save','product_save','variant_save','photo_get','photo_save','photo_publish','photo_remove','stock','movements','move','transfer','customers','orders','order_create','order_detail','pay','pickup','cancel','return'];
export async function handleShop(request:Request,c:AuthConfig|null,store:ShopStore|null){
 if(!validConfig(c)||!store)return json({error:'Shop module is not configured'},503);
 const url=new URL(request.url),m=url.pathname.match(/^\/api\/boutique\/shop\/([a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12})$/i);
 if(!m)return json({error:'Not found'},404);
 if(request.method!=='POST')return json({error:'Method not allowed'},405);
 if(url.origin!==c.APP_ORIGIN||request.headers.get('Origin')!==c.APP_ORIGIN)return json({error:'Request origin not allowed'},403);
 const token=getCookie(request,'__Host-tailo-boutique-session');if(!token)return json({error:'Sign in required'},401);
 try{const d=await body(request),action=d.action;if(typeof action!=='string'||!actions.includes(action))throw new InputError('Invalid action.');
 return json(await store(await tokenHash(token),m[1],action,d));
 }catch(e){if(e instanceof InputError)return json({error:e.message},400);const code=e&&typeof e==='object'&&'code'in e?String(e.code):'',msg=e instanceof Error?e.message:'';
 if(code==='42501'&&e instanceof Error){if(e.message.includes('subscription_expired'))return json({error:'Subscription expired. Renew to start new business; existing work remains accessible.'},403);if(e.message.includes('subscription_feature_unavailable'))return json({error:'This plan does not allow new work in this module.'},403);if(e.message.includes('subscription_branch_limit'))return json({error:'Plan branch limit reached. Contact KiMis Digital.'},403)}
 if(['42501','28000'].includes(code))return json({error:'Permission required for this boutique, branch or action.'},403);
 if(code==='23505')return json({error:'Duplicate SKU, barcode, category or transaction. Refresh before retrying.'},409);
 const messages:Record<string,string>={photo_changed:'Photo changed. Refresh before making changes.',invalid_image:'Choose a valid compressed JPEG image.',product_photo_limit:'This boutique has reached the 500 product photo limit.',invalid_photo_publication:'Save a photo, enable the product, category and a variant, and confirm permission to publish.',photo_confirmation_required:'Confirm permanent removal of the photo.',use_line_return:'Use the item return form; this order already has a recorded line return.',invalid_quantity:'Enter a positive quantity with no more than 3 decimals; pieces, sets and rolls must be whole numbers.',insufficient_stock:'Insufficient available stock (reserved stock cannot be sold or removed).',immutable_variant_unit:'A variant’s product and stock unit cannot change. Create another variant.',opening_already_recorded:'Opening stock already exists. Use receipt or adjustment.',reservation_expired_or_closed:'This reservation expired or is closed. Create a new reservation.',price_changed:'Price changed. Refresh stock and add the item again.',invalid_payment:'Confirm the exact total and provide the required payment/refund reference.',payment_required:'Record full payment before pickup.',reason_required:'Enter a reason.',duplicate_line:'Each SKU may occur only once in the order.'};
 if(['22023','22P02','23514','23503','23502','22003'].includes(code))return json({error:Object.entries(messages).find(([k])=>msg.includes(k))?.[1]||'Check entered shop details.'},400);
 return json({error:'Shop service temporarily unavailable'},503)}
}
