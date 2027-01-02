import {useEffect,useState} from 'react';
import {compressImage} from './operations';

type PhotoState={productId:string;revision:number;image:string|null;published:boolean;eligible:boolean};
const errorMessage=(e:unknown)=>e instanceof Error?e.message:'Photo request failed';
async function call(tenant:string,productId:string,action:string,data:Record<string,unknown>={}):Promise<PhotoState>{
 const r=await fetch('/api/boutique/shop/'+tenant,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({action,productId,...data})});
 const value=await r.json();if(!r.ok)throw Error(value.error||'Photo request failed');return value;
}
export function ProductPhotoEditor({tenant,productId,name,availabilityKey}:{tenant:string;productId:string;name:string;availabilityKey:string}){
 const [state,setState]=useState<PhotoState|null>(null),[busy,setBusy]=useState(true),[error,setError]=useState(''),[success,setSuccess]=useState('');
 useEffect(()=>{
  let active=true;setBusy(true);setError('');
  call(tenant,productId,'photo_get').then(v=>{if(active)setState(v)}).catch(e=>{if(active){setState(null);setError(errorMessage(e))}}).finally(()=>{if(active)setBusy(false)});
  return()=>{active=false};
 },[tenant,productId,availabilityKey]);
 async function run(action='photo_get',data:Record<string,unknown>={},message=''){
  setBusy(true);setError('');setSuccess('');
  try{setState(await call(tenant,productId,action,{revision:state?.revision,...data}));setSuccess(message)}catch(e){setError(errorMessage(e));try{setState(await call(tenant,productId,'photo_get'))}catch{setState(null)}}finally{setBusy(false)}
 }
 async function upload(file:File){
  if(!state)return;
  if(state.image&&!confirm('Replace the current product photo? The replacement will be private until you publish it again.'))return;
  setBusy(true);setError('');setSuccess('');
  try{const image=await compressImage(file,'cover');await run('photo_save',{image},'Photo saved privately. Publish it when ready.')}catch(e){setError(errorMessage(e));setBusy(false)}
 }
 return <section className="panel stack-form">
  <div className="panel-title"><h2>{name} — product photo</h2><button className="secondary" disabled={busy} onClick={()=>void run()}>Refresh</button></div>
  {error&&<p role="alert" className="form-error">{error}</p>}{success&&<p role="status" className="form-success">{success}</p>}
  {!state&&busy?<p>Loading photo…</p>:state&&<>
   <div className="product-photo-editor">
    <div className="product-photo-preview">{state.image?<img className="product-photo" src={'data:image/jpeg;base64,'+state.image} alt={name}/>:<p className="muted">No product photo saved.</p>}</div>
    <div className="stack-form">
     <p><strong>{state.published?'Approved for public display':state.image?'Private photo':'No photo'}</strong></p>
     <p className="muted">One cover photo is shared across this product’s variants. JPEG, PNG or WebP below 8 MB is compressed to a small JPEG thumbnail.</p>
     <label>{state.image?'Replace photo':'Upload photo'}<input type="file" accept="image/jpeg,image/png,image/webp" disabled={busy} onChange={e=>{const f=e.target.files?.[0];e.target.value='';if(f)void upload(f)}}/></label>
     {state.image&&<div className="button-row">
      <button className="secondary" disabled={busy||(!state.published&&!state.eligible)} onClick={()=>{const next=!state.published;if(!next||confirm('Publish this product photo publicly? Confirm you have permission to share it.'))void run('photo_publish',{published:next,publicConsent:next},next?'Photo approved for public display.':'Photo withdrawn from public display.')}}>{state.published?'Unpublish photo':'Publish photo'}</button>
      <button className="secondary" disabled={busy} onClick={()=>{if(confirm('Permanently remove this product photo?'))void run('photo_remove',{confirmed:true},'Photo removed.')}}>Remove photo</button>
     </div>}
     {!state.eligible&&<p className="muted">Enable the product, its category and at least one variant before publishing.</p>}
     {state.published&&<p className="muted">Visible only when the storefront accepts product requests and the catalogue is active. Visitors may save public images.</p>}
    </div>
   </div>
  </>}
 </section>
}
export function PublicProductPhoto({slug,branch,variant,revision,name}:{slug:string;branch:string;variant:string;revision:number|null;name:string}){
 const path=revision!=null&&branch?'/api/storefront/product-photo/'+encodeURIComponent(slug)+'/'+encodeURIComponent(branch)+'/'+encodeURIComponent(variant)+'/'+revision:'';
 const [failed,setFailed]=useState('');
 if(!path||failed===path)return null;
 return <img className="product-photo" loading="lazy" decoding="async" src={path} alt={name} onError={()=>setFailed(path)}/>;
}
