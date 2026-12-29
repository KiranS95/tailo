import React, {useEffect,useState} from 'react';
import {createRoot} from 'react-dom/client';
import type {AboutContent} from '../worker/api';
import './style.css';
const copy = {
  en:{preview:'Development preview', intro:'Boutique management, together.',desc:'Tailoring, training and shop operations — one platform.',pending:'This environment is for setup and technical validation. Customer registration and business transactions are not enabled yet.', about:'About KiMis Digital',return:'Back to Tailo',unavailable:'Published company information is not available yet. The database may still need configuration.',loading:'Loading company information…',check:'Check environment',healthy:'Application API is reachable.',failed:'Application API is unavailable.',offline:'Internet connection unavailable. Tailo requires an active connection.',eng:'English',kan:'ಕನ್ನಡ'},
  kn:{preview:'ಅಭಿವೃದ್ಧಿ ಪೂರ್ವವೀಕ್ಷಣೆ',intro:'ಬೊಟಿಕ್ ನಿರ್ವಹಣೆ, ಒಂದೇ ವೇದಿಕೆಯಲ್ಲಿ.',desc:'ಟೈಲರಿಂಗ್, ತರಬೇತಿ ಮತ್ತು ಅಂಗಡಿ ನಿರ್ವಹಣೆ — ಒಂದೇ ವೇದಿಕೆ.',pending:'ಈ ಪರಿಸರ ತಾಂತ್ರಿಕ ಪರಿಶೀಲನೆಗಾಗಿ ಮಾತ್ರ. ಗ್ರಾಹಕರ ನೋಂದಣಿ ಮತ್ತು ವ್ಯವಹಾರಗಳು ಇನ್ನೂ ಲಭ್ಯವಿಲ್ಲ.',about:'KiMis Digital ಬಗ್ಗೆ',return:'Tailo ಗೆ ಹಿಂತಿರುಗಿ',unavailable:'ಪ್ರಕಟಿತ ಕಂಪನಿಯ ಮಾಹಿತಿ ಇನ್ನೂ ಲಭ್ಯವಿಲ್ಲ. ಡೇಟಾಬೇಸ್ ಸಂರಚನೆ ಅಗತ್ಯವಿರಬಹುದು.',loading:'ಕಂಪನಿಯ ಮಾಹಿತಿಯನ್ನು ಲೋಡ್ ಮಾಡಲಾಗುತ್ತಿದೆ…',check:'ಪರಿಸರ ಪರಿಶೀಲಿಸಿ',healthy:'ಅಪ್ಲಿಕೇಶನ್ API ಲಭ್ಯವಿದೆ.',failed:'ಅಪ್ಲಿಕೇಶನ್ API ಲಭ್ಯವಿಲ್ಲ.',offline:'ಇಂಟರ್ನೆಟ್ ಸಂಪರ್ಕ ಲಭ್ಯವಿಲ್ಲ. Tailo ಗೆ ಸಕ್ರಿಯ ಸಂಪರ್ಕ ಅಗತ್ಯ.',eng:'English',kan:'ಕನ್ನಡ'}
};
function App(){
  const [lang,setLang]=useState<'en'|'kn'>(()=>localStorage.getItem('tailo-language')==='kn'?'kn':'en');
  const t=copy[lang];
  const about=window.location.pathname==='/about-kimis-digital';
  const [data,setData]=useState<AboutContent|null>(null);
  const [loading,setLoading]=useState(about);
  const [online,setOnline]=useState(navigator.onLine);
  const [health,setHealth]=useState<'idle'|'busy'|'ok'|'error'>('idle');
  useEffect(()=>{document.documentElement.lang=lang;localStorage.setItem('tailo-language',lang);},[lang]);
  useEffect(()=>{const update=()=>setOnline(navigator.onLine);window.addEventListener('online',update);window.addEventListener('offline',update);return()=>{window.removeEventListener('online',update);window.removeEventListener('offline',update)}},[]);
  useEffect(()=>{if(!about)return;const controller=new AbortController();setLoading(true);setData(null);fetch('/api/about?lang='+lang,{signal:controller.signal}).then(r=>{if(!r.ok)throw Error();return r.json()}).then(d=>setData(d)).catch(()=>{}).finally(()=>{if(!controller.signal.aborted)setLoading(false)});return()=>controller.abort()},[about,lang]);
  async function check(){setHealth('busy');try{const r=await fetch('/api/health');const body=await r.json();setHealth(r.ok&&body.status==='ok'?'ok':'error')}catch{setHealth('error')}}
  return <div className="shell"><header><a className="wordmark" href="/">Tailo<span>.</span></a><label className="language"><span className="sr-only">Language</span><select value={lang} onChange={e=>setLang(e.target.value==='kn'?'kn':'en')}><option value="en">{t.eng}</option><option value="kn">{t.kan}</option></select></label></header>
  {!online&&<div className="notice" role="alert">{t.offline}</div>}
  <main>{about?<section className="about"><a className="back" href="/">← {t.return}</a><img className="about-logo" src="/brand/kimis-digital.png" alt="KiMis Digital — Big presence for small businesses"/><h1>{data?.heading||t.about}</h1><p role="status">{loading?t.loading:data?.body||t.unavailable}</p></section>:<section className="hero"><p className="eyebrow">{t.preview}</p><h1>{t.intro}</h1><p className="lead">{t.desc}</p><p className="setup">{t.pending}</p><button onClick={check} disabled={health==='busy'||!online}>{t.check}</button><p aria-live="polite" className="status">{health==='ok'?t.healthy:health==='error'?t.failed:''}</p></section>}</main>
  <footer><span>Tailo · V101 foundation</span><a href="/about-kimis-digital" aria-label={t.about} className="brand"><img src="/brand/kimis-digital.png" alt="KiMis Digital"/></a></footer></div>
}
createRoot(document.getElementById('root')!).render(<App/>);
