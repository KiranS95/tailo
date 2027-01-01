import React,{useEffect,useState} from 'react';
export type GallerySelection={serviceId:string;designVersion:number;selections:Record<string,string>;expectedPrice:number};
type Option={id:string;name:string;price:number;hasImage:boolean};
type Part={id:string;name:string;required:boolean;options:Option[]};
type Gallery={serviceId:string;name:string;version:number;base:number;parts:Part[]};
const money=(n:number)=>new Intl.NumberFormat('en-IN',{style:'currency',currency:'INR'}).format(n/100);
export function PublicDesignGallery({slug,serviceId,version,onChange,lang}:{slug:string;serviceId:string;version:number;onChange:(v:GallerySelection|null)=>void;lang:'en'|'kn'}){
 const [cfg,setCfg]=useState<Gallery|null>(null),[selected,setSelected]=useState<Record<string,string>>({}),[error,setError]=useState('');
 const l=(en:string,kn:string)=>lang==='kn'?kn:en;
 const path='/api/storefront/design/'+encodeURIComponent(slug)+'/'+encodeURIComponent(serviceId);
 useEffect(()=>{
  let active=true;onChange(null);setSelected({});setCfg(null);setError('');
  fetch(path,{cache:'no-store'}).then(async r=>{if(!r.ok)throw Error('Design gallery changed or is unavailable. Refresh the catalogue.');return r.json() as Promise<Gallery>}).then(v=>{
   if(!active)return;
   if(v.version!==version||v.serviceId!==serviceId){setError('Design gallery changed. Refresh the catalogue.');return}
   setCfg(v);
   if(v.parts.every(p=>!p.required))onChange({serviceId,designVersion:version,selections:{},expectedPrice:v.base});
  }).catch(e=>{if(active)setError(e instanceof Error?e.message:'Design gallery unavailable.')});
  return()=>{active=false};
 },[slug,serviceId,version,onChange]);
 function choose(partId:string,optionId:string){
  if(!cfg)return;
  const next={...selected};if(optionId)next[partId]=optionId;else delete next[partId];setSelected(next);
  const complete=cfg.parts.every(p=>!p.required||!!next[p.id]);
  const total=cfg.base+cfg.parts.reduce((n,p)=>n+(p.options.find(o=>o.id===next[p.id])?.price||0),0);
  onChange(complete&&total<=100000000?{serviceId,designVersion:cfg.version,selections:next,expectedPrice:total}:null);
 }
 if(error)return <p className="form-error" role="alert">{error}</p>;
 if(!cfg)return <p className="muted">{l('Loading design options…','ವಿನ್ಯಾಸ ಆಯ್ಕೆಗಳು ಲೋಡ್ ಆಗುತ್ತಿವೆ…')}</p>;
 const extra=cfg.parts.reduce((n,p)=>n+(p.options.find(o=>o.id===selected[p.id])?.price||0),0);
 const missing=cfg.parts.some(p=>p.required&&!selected[p.id]);
 return <section className="public-design-gallery"><h3>{cfg.name} · {l('Design options','ವಿನ್ಯಾಸ ಆಯ್ಕೆಗಳು')}</h3>{cfg.parts.map(p=><fieldset className="gallery-part" key={p.id}><legend>{p.name} {p.required?'('+l('Required','ಕಡ್ಡಾಯ')+')':''}</legend><div className="gallery-options">{!p.required&&<label className={'gallery-choice'+(!selected[p.id]?' chosen':'')}><input type="radio" name={'gallery-'+p.id} checked={!selected[p.id]} onChange={()=>choose(p.id,'')}/><span>{l('No option','ಆಯ್ಕೆ ಬೇಡ')}</span><small>+{money(0)}</small></label>}{p.options.map(o=><label key={o.id} className={'gallery-choice'+(selected[p.id]===o.id?' chosen':'')}><input type="radio" name={'gallery-'+p.id} checked={selected[p.id]===o.id} onChange={()=>choose(p.id,o.id)}/>{o.hasImage&&<img loading="lazy" className="gallery-thumb" alt={o.name} src={path+'/'+cfg.version+'/'+o.id} onError={e=>{e.currentTarget.style.display='none'}}/>}<span>{o.name}</span><small>+{money(o.price)}</small></label>)}</div></fieldset>)}<div className="gallery-total"><div><span>{l('Base price','ಮೂಲ ಬೆಲೆ')}</span><strong>{money(cfg.base)}</strong></div><div><span>{l('Design additions','ವಿನ್ಯಾಸ ಹೆಚ್ಚುವರಿ')}</span><strong>{money(extra)}</strong></div><div><span>{l('Estimated total','ಅಂದಾಜು ಒಟ್ಟು')}</span><strong>{money(cfg.base+extra)}</strong></div></div>{missing&&<p className="muted">{l('Choose every required design part.','ಎಲ್ಲಾ ಕಡ್ಡಾಯ ವಿನ್ಯಾಸ ಭಾಗಗಳನ್ನು ಆಯ್ಕೆ ಮಾಡಿ.')}</p>}{cfg.base+extra>100000000&&<p className="form-error">{l('This combination exceeds the supported order value.','ಈ ಆಯ್ಕೆಯ ಒಟ್ಟು ಮೊತ್ತ ಮಿತಿಯನ್ನು ಮೀರಿದೆ.')}</p>}<p className="muted">{l('This is a stitching request, not a booked slot or payment. The boutique must review the selection and date.','ಇದು ಹೊಲಿಗೆ ವಿನಂತಿ ಮಾತ್ರ; ಕಾಯ್ದಿರಿಸುವಿಕೆ ಅಥವಾ ಪಾವತಿ ಅಲ್ಲ. ಬೊಟಿಕ್ ವಿನ್ಯಾಸ ಮತ್ತು ದಿನಾಂಕವನ್ನು ಪರಿಶೀಲಿಸಬೇಕು.')}</p></section>
}
