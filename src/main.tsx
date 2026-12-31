import React,{useEffect,useState} from 'react';
import {createRoot} from 'react-dom/client';
import type {AboutContent} from '../worker/api';
import {CertificateVerification} from './completion';
import {Admin} from './admin';
import {LearnerPortal} from './learner';
import {BoutiquePortal} from './boutique';
import {CustomerStore,StoreDirectory} from './storefront';
import './style.css';
import './admin.css';
const copy={
 en:{intro:'Boutique management, together.',desc:'Tailoring, training and shop operations — one platform.',pending:'Boutique staff access is by invitation. Customers can visit their boutique storefront.',about:'About KiMis Digital',return:'Back to Tailo',unavailable:'Published company information is not available yet. Please try again later.',loading:'Loading company information…',check:'Check environment',healthy:'Application API is reachable.',failed:'Application API is unavailable.',offline:'Internet connection unavailable. Tailo requires an active connection.',eng:'English',kan:'ಕನ್ನಡ',admin:'Admin sign in',vision:'Vision',mission:'Mission',services:'Services',contact:'Contact',website:'Website'},
 kn:{intro:'ಬೊಟಿಕ್ ನಿರ್ವಹಣೆ, ಒಂದೇ ವೇದಿಕೆಯಲ್ಲಿ.',desc:'ಟೈಲರಿಂಗ್, ತರಬೇತಿ ಮತ್ತು ಅಂಗಡಿ ನಿರ್ವಹಣೆ — ಒಂದೇ ವೇದಿಕೆ.',pending:'ಬೊಟಿಕ್ ಸಿಬ್ಬಂದಿಗೆ ಆಹ್ವಾನದ ಮೂಲಕ ಪ್ರವೇಶ. ಗ್ರಾಹಕರು ಬೊಟಿಕ್ ಪುಟವನ್ನು ಬಳಸಬಹುದು.',about:'KiMis Digital ಬಗ್ಗೆ',return:'Tailo ಗೆ ಹಿಂತಿರುಗಿ',unavailable:'ಪ್ರಕಟಿತ ಕಂಪನಿಯ ಮಾಹಿತಿ ಇನ್ನೂ ಲಭ್ಯವಿಲ್ಲ. ದಯವಿಟ್ಟು ಮತ್ತೆ ಪ್ರಯತ್ನಿಸಿ.',loading:'ಕಂಪನಿಯ ಮಾಹಿತಿಯನ್ನು ಲೋಡ್ ಮಾಡಲಾಗುತ್ತಿದೆ…',check:'ಪರಿಸರ ಪರಿಶೀಲಿಸಿ',healthy:'ಅಪ್ಲಿಕೇಶನ್ API ಲಭ್ಯವಿದೆ.',failed:'ಅಪ್ಲಿಕೇಶನ್ API ಲಭ್ಯವಿಲ್ಲ.',offline:'ಇಂಟರ್ನೆಟ್ ಸಂಪರ್ಕ ಲಭ್ಯವಿಲ್ಲ. Tailo ಗೆ ಸಕ್ರಿಯ ಸಂಪರ್ಕ ಅಗತ್ಯ.',eng:'English',kan:'ಕನ್ನಡ',admin:'ಅಡ್ಮಿನ್ ಸೈನ್ ಇನ್',vision:'ದೃಷ್ಟಿಕೋನ',mission:'ಧ್ಯೇಯ',services:'ಸೇವೆಗಳು',contact:'ಸಂಪರ್ಕ',website:'ವೆಬ್‌ಸೈಟ್'}
};
function secureLink(value?:string){try{if(value){const u=new URL(value);if(u.protocol==='https:'&&!u.username&&!u.password)return u.toString()}}catch{}return null}
function App(){
 const [lang,setLang]=useState<'en'|'kn'>(()=>localStorage.getItem('tailo-language')==='kn'?'kn':'en');
 const t=copy[lang];const about=window.location.pathname==='/about-kimis-digital';
 const boutique=window.location.pathname==='/boutique'||window.location.pathname.startsWith('/boutique/');
 const learn=window.location.pathname==='/learn'||window.location.pathname.startsWith('/learn/');
 const stores=window.location.pathname==='/stores';const store=window.location.pathname.match(/^\/store\/([a-z0-9-]+)\/?$/);
 const verify=window.location.pathname.match(/^\/verify-certificate\/([a-f0-9-]+)\/?$/i);
 const admin=window.location.pathname==='/admin'||window.location.pathname.startsWith('/admin/');
 const [data,setData]=useState<AboutContent|null>(null),[loading,setLoading]=useState(about),[online,setOnline]=useState(navigator.onLine),[health,setHealth]=useState<'idle'|'busy'|'ok'|'error'>('idle');
 useEffect(()=>{document.documentElement.lang=lang;localStorage.setItem('tailo-language',lang)},[lang]);
 useEffect(()=>{const update=()=>setOnline(navigator.onLine);window.addEventListener('online',update);window.addEventListener('offline',update);return()=>{window.removeEventListener('online',update);window.removeEventListener('offline',update)}},[]);
 useEffect(()=>{if(!about)return;const controller=new AbortController();setLoading(true);setData(null);fetch('/api/about?lang='+lang,{signal:controller.signal}).then(r=>{if(!r.ok)throw Error();return r.json()}).then(d=>setData(d)).catch(()=>{}).finally(()=>{if(!controller.signal.aborted)setLoading(false)});return()=>controller.abort()},[about,lang]);
 async function check(){setHealth('busy');try{const r=await fetch('/api/health');const b=await r.json();setHealth(r.ok&&b.status==='ok'?'ok':'error')}catch{setHealth('error')}}
 return <div className="shell"><header><a className="wordmark" href="/">Tailo<span>.</span></a><div className="header-actions">{!admin&&!boutique&&<a className="header-admin" href="/admin">{t.admin}</a>}<label className="language"><span className="sr-only">Language</span><select value={lang} onChange={e=>setLang(e.target.value==='kn'?'kn':'en')}><option value="en">{t.eng}</option><option value="kn">{t.kan}</option></select></label></div></header>
 {!online&&<div className="notice" role="alert">{t.offline}</div>}
 <main className={admin||boutique||learn||stores||store||verify?'admin-main':''}>{admin?<Admin lang={lang}/>:boutique?<BoutiquePortal lang={lang}/>:learn?<LearnerPortal lang={lang}/>:stores?<StoreDirectory/>:store?<CustomerStore key={store[1]} slug={store[1]} lang={lang}/>:verify?<CertificateVerification id={verify[1]}/>:about?<section className="about"><a className="back" href="/">← {t.return}</a><img className="about-logo" src="/brand/kimis-digital.png" alt="KiMis Digital — Big presence for small businesses"/><h1>{data?.heading||t.about}</h1>{data?.company_name&&data.company_name!=='KiMis Digital'&&<p className="muted">{data.company_name}</p>}{data?.tagline&&data.tagline!==data.body&&<p className="muted">{data.tagline}</p>}<p role="status">{loading?t.loading:data?.body||t.unavailable}</p>{data&&<>{(['vision','mission','services'] as const).map(k=>data[k]&&<section key={k}><h2>{t[k]}</h2><p>{data[k]}</p></section>)}{(data.contact_email||data.contact_phone)&&<section><h2>{t.contact}</h2>{data.contact_email&&<p>{data.contact_email}</p>}{data.contact_phone&&<p>{data.contact_phone}</p>}</section>}{secureLink(data.website)&&<a href={secureLink(data.website)!} target="_blank" rel="noopener noreferrer">{t.website}</a>}</>}</section>:<section className="hero"><p className="eyebrow">{lang==='en'?'Development release':'ಅಭಿವೃದ್ಧಿ ಬಿಡುಗಡೆ'}</p><h1>{t.intro}</h1><p className="lead">{t.desc}</p><p className="setup">{t.pending}</p><div className="button-row"><a className="button-link" href="/boutique">{lang==="en"?"Boutique sign in":"ಬೊಟಿಕ್ ಪ್ರವೇಶ"}</a><a className="secondary button-link" href="/stores">{lang==="en"?"Find a boutique":"ಬೊಟಿಕ್ ಹುಡುಕಿ"}</a><a className="secondary button-link" href="/learn">{lang==="en"?"Student learning":"ವಿದ್ಯಾರ್ಥಿ ಕಲಿಕೆ"}</a><a className="secondary button-link" href="/admin">{t.admin}</a><button className="secondary" onClick={check} disabled={health==='busy'||!online}>{t.check}</button></div><p aria-live="polite" className="status">{health==='ok'?t.healthy:health==='error'?t.failed:''}</p></section>}</main>
 <footer><span>Tailo · V115</span><a href="/about-kimis-digital" aria-label={t.about} className="brand"><img src="/brand/kimis-digital.png" alt="KiMis Digital"/></a></footer></div>
}
createRoot(document.getElementById('root')!).render(<App/>);
