import React,{useEffect,useRef,useState} from 'react';
type Lang='en'|'kn';
type Metric='overdue'|'upcoming'|'fee_due'|'fee_balance'|'low_stock'|'orders';
type Widget={id:string;metric:Metric;branchId:string;days:number};
type Branch={id:string;name:string;is_active:boolean};
type Config={revision:number;widgets:Widget[];branches:Branch[];today:string};
type Value={value:number;today:string;from:string|null;to:string|null};
type CardValue={data?:Value;error?:number};
const t=(lang:Lang,en:string,kn:string)=>lang==='kn'?kn:en;
const metrics:Record<Metric,{label:[string,string];description:[string,string];dated?:boolean;money?:boolean}>={
 overdue:{label:['Overdue garments','ಅವಧಿ ಮೀರಿದ ಉಡುಪುಗಳು'],description:['Undelivered, non-cancelled garments with promised dates in this past window.','ಈ ಹಿಂದಿನ ಅವಧಿಯಲ್ಲಿ ಭರವಸೆಯ ದಿನಾಂಕವಿರುವ, ತಲುಪಿಸದ ಮತ್ತು ರದ್ದುಗೊಳಿಸದ ಉಡುಪುಗಳು.'],dated:true},
 upcoming:{label:['Open garments due','ತಲುಪಿಸಬೇಕಾದ ಬಾಕಿ ಉಡುಪುಗಳು'],description:['Pending, in-progress or held garments due in this upcoming window, including today.','ಇಂದೂ ಸೇರಿದಂತೆ ಮುಂಬರುವ ಅವಧಿಯಲ್ಲಿ ತಲುಪಿಸಬೇಕಾದ ಬಾಕಿ, ನಡೆಯುತ್ತಿರುವ ಅಥವಾ ತಡೆಹಿಡಿದ ಉಡುಪುಗಳು.'],dated:true},
 fee_due:{label:['Student fees due','ವಿದ್ಯಾರ್ಥಿ ಶುಲ್ಕ ಬಾಕಿ'],description:['Unpaid installments due through today for active or suspended enrollments.','ಸಕ್ರಿಯ ಅಥವಾ ಅಮಾನತುಗೊಂಡ ದಾಖಲಾತಿಗಳ ಇಂದಿನವರೆಗಿನ ಪಾವತಿಸದ ಕಂತುಗಳು.'],money:true},
 fee_balance:{label:['Student fee balance','ವಿದ್ಯಾರ್ಥಿ ಶುಲ್ಕ ಉಳಿಕೆ'],description:['Total unpaid fees for active or suspended enrollments, including future dues.','ಸಕ್ರಿಯ ಅಥವಾ ಅಮಾನತುಗೊಂಡ ದಾಖಲಾತಿಗಳ ಭವಿಷ್ಯದ ಬಾಕಿ ಸೇರಿದಂತೆ ಒಟ್ಟು ಪಾವತಿಸದ ಶುಲ್ಕ.'],money:true},
 low_stock:{label:['Low-stock branch items','ಕಡಿಮೆ ದಾಸ್ತಾನು ಇರುವ ಶಾಖೆಯ ವಸ್ತುಗಳು'],description:['Count of branch and variant combinations at or below the reorder level; not total stock quantity.','ಮರು ಖರೀದಿ ಮಟ್ಟ ಅಥವಾ ಅದಕ್ಕಿಂತ ಕಡಿಮೆ ಇರುವ ಶಾಖೆ ಮತ್ತು ಪ್ರಕಾರದ ಸಂಯೋಜನೆಗಳ ಸಂಖ್ಯೆ; ಒಟ್ಟು ದಾಸ್ತಾನು ಅಲ್ಲ.']},
 orders:{label:['Qualifying orders','ಅರ್ಹ ಆರ್ಡರ್‌ಗಳು'],description:['Confirmed, non-cancelled stitching and collected shop orders linked to registered customers, created in this past window.','ಈ ಹಿಂದಿನ ಅವಧಿಯಲ್ಲಿ ರಚಿಸಿದ ನೋಂದಾಯಿತ ಗ್ರಾಹಕರ ದೃಢೀಕೃತ, ರದ್ದುಗೊಳಿಸದ ಹೊಲಿಗೆ ಮತ್ತು ಸಂಗ್ರಹಿಸಿದ ಅಂಗಡಿ ಆರ್ಡರ್‌ಗಳು.'],dated:true}
};
async function api(tenant:string,data:object,signal:AbortSignal){const r=await fetch('/api/boutique/reports/'+tenant,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(data),signal});const json=await r.json();if(!r.ok)throw Object.assign(Error('Dashboard unavailable'),{status:r.status});return json}
export function ReportDashboard({tenant,lang}:{tenant:string;lang:Lang}){
 const [config,setConfig]=useState<Config|null>(null),[draft,setDraft]=useState<Widget[]>([]),[values,setValues]=useState<Record<string,CardValue>>({}),[busy,setBusy]=useState(false),[refreshing,setRefreshing]=useState(false),[notice,setNotice]=useState(''),[error,setError]=useState(false);
 const cfgCtl=useRef<AbortController|null>(null),valueCtl=useRef<AbortController|null>(null);
 const dirty=!!config&&JSON.stringify(draft)!==JSON.stringify(config.widgets);
 const ix=lang==='kn'?1:0,branchName=(b:string)=>!b?t(lang,'All permitted branches','ಎಲ್ಲಾ ಅನುಮತಿಸಿದ ಶಾಖೆಗಳು'):config?.branches.find(x=>x.id===b)?.name||t(lang,'Branch access unavailable','ಶಾಖೆ ಪ್ರವೇಶ ಲಭ್ಯವಿಲ್ಲ');
 async function loadValues(widgets:Widget[]){
  valueCtl.current?.abort();const c=new AbortController();valueCtl.current=c;setRefreshing(true);setValues({});
  // Bounded number of requests. Individual failures are shown, never replaced with a false zero.
  for(let i=0;i<widgets.length&&!c.signal.aborted;i+=3){
   await Promise.all(widgets.slice(i,i+3).map(async w=>{
    try{const data:Value=await api(tenant,{action:'dashboard_value',metric:w.metric,branchId:w.branchId,days:w.days},c.signal);if(!c.signal.aborted)setValues(v=>({...v,[w.id]:{data}}))}
    catch(e){if(!c.signal.aborted)setValues(v=>({...v,[w.id]:{error:(e as {status?:number})?.status||500}}))}
   }));
  }
  if(!c.signal.aborted)setRefreshing(false);
 }
 async function reload(){
  cfgCtl.current?.abort();valueCtl.current?.abort();const c=new AbortController();cfgCtl.current=c;setBusy(true);setRefreshing(false);setNotice('');setError(false);setValues({});setConfig(null);
  try{const next:Config=await api(tenant,{action:'dashboard_get'},c.signal);if(!c.signal.aborted){setConfig(next);setDraft(next.widgets.map(w=>({...w})));void loadValues(next.widgets)}}
  catch{if(!c.signal.aborted){setError(true);setNotice(t(lang,'Dashboard unavailable. Check permissions and connection.','ಡ್ಯಾಶ್‌ಬೋರ್ಡ್ ಲಭ್ಯವಿಲ್ಲ. ಅನುಮತಿ ಮತ್ತು ಸಂಪರ್ಕ ಪರಿಶೀಲಿಸಿ.'))}}
  finally{if(!c.signal.aborted)setBusy(false)}
 }
 useEffect(()=>{void reload();return()=>{cfgCtl.current?.abort();valueCtl.current?.abort()}},[tenant]);
 async function save(){
  if(!config||busy||!dirty)return;
  cfgCtl.current?.abort();valueCtl.current?.abort();const c=new AbortController();cfgCtl.current=c;setBusy(true);setRefreshing(false);setNotice('');setError(false);
  try{const next:{revision:number;widgets:Widget[]}=await api(tenant,{action:'dashboard_save',revision:config.revision,widgets:draft},c.signal);if(!c.signal.aborted){setConfig({...config,...next});setDraft(next.widgets.map(w=>({...w})));setNotice(t(lang,'Dashboard saved.','ಡ್ಯಾಶ್‌ಬೋರ್ಡ್ ಉಳಿಸಲಾಗಿದೆ.'));void loadValues(next.widgets)}}
  catch(e){if(!c.signal.aborted){setError(true);setNotice((e as {status?:number})?.status===409?t(lang,'Dashboard changed in another session. Reload the saved dashboard.','ಇನ್ನೊಂದು ಅಧಿವೇಶನದಲ್ಲಿ ಡ್ಯಾಶ್‌ಬೋರ್ಡ್ ಬದಲಾಗಿದೆ. ಉಳಿಸಿದ ಡ್ಯಾಶ್‌ಬೋರ್ಡ್ ಅನ್ನು ಮರು ಲೋಡ್ ಮಾಡಿ.'):t(lang,'Could not save. Check branch access, subscription and widget settings.','ಉಳಿಸಲಾಗಲಿಲ್ಲ. ಶಾಖೆಯ ಪ್ರವೇಶ, ಚಂದಾದಾರಿಕೆ ಮತ್ತು ವಿಜೆಟ್ ಸೆಟ್ಟಿಂಗ್‌ಗಳನ್ನು ಪರಿಶೀಲಿಸಿ.'))}}
  finally{if(!c.signal.aborted)setBusy(false)}
 }
 const update=(id:string,change:Partial<Widget>)=>setDraft(prev=>prev.map(w=>w.id===id?{...w,...change}:w));
 function move(i:number,delta:number){setDraft(prev=>{const next=[...prev],j=i+delta;if(j>=0&&j<next.length)[next[i],next[j]]=[next[j],next[i]];return next})}
 const add=()=>setDraft(prev=>[...prev,{id:crypto.randomUUID(),metric:'overdue',branchId:'',days:30}]);
 const canSave=!!config&&draft.every(w=>!w.branchId||config.branches.some(b=>b.id===w.branchId));
 function valueText(w:Widget,data:Value){return new Intl.NumberFormat(lang==='kn'?'kn-IN':'en-IN',metrics[w.metric].money?{style:'currency',currency:'INR'}:{maximumFractionDigits:0}).format(metrics[w.metric].money?Number(data.value)/100:Number(data.value))}
 return <section className="panel stack-form">
  <div className="panel-title"><div><h2>{t(lang,'My report dashboard','ನನ್ನ ವರದಿ ಡ್ಯಾಶ್‌ಬೋರ್ಡ್')}</h2><p className="muted">{t(lang,'Private widgets for this boutique. Values use permitted branches and the same operational reports.','ಈ ಬೊಟಿಕ್‌ಗೆ ಖಾಸಗಿ ವಿಜೆಟ್‌ಗಳು. ಮೌಲ್ಯಗಳು ಅನುಮತಿಸಿದ ಶಾಖೆಗಳು ಮತ್ತು ಅದೇ ಕಾರ್ಯಾಚರಣೆ ವರದಿಗಳನ್ನು ಬಳಸುತ್ತವೆ.')}</p></div><button className="secondary" disabled={busy||refreshing||!config} onClick={()=>config&&void loadValues(config.widgets)}>{t(lang,'Refresh values','ಮೌಲ್ಯಗಳನ್ನು ರಿಫ್ರೆಶ್ ಮಾಡಿ')}</button></div>
  {!config&&busy&&<p role="status">{t(lang,'Loading dashboard…','ಡ್ಯಾಶ್‌ಬೋರ್ಡ್ ಲೋಡ್ ಆಗುತ್ತಿದೆ…')}</p>}
  {config&&<><div className="report-widget-grid">{config.widgets.map(w=>{const m=metrics[w.metric],v=values[w.id];return <article className="report-widget" key={w.id}><span className="muted">{branchName(w.branchId)}</span><h3>{m.label[ix]}</h3>{v?.data?<><strong className="widget-value">{valueText(w,v.data)}</strong><span className="muted">{v.data.from&&v.data.to?v.data.from+' — '+v.data.to:t(lang,'As of ','ದಿನಾಂಕದಂದು ')+v.data.today}</span></>:v?.error?<p className="shop-error" role="status">{v.error===422?t(lang,'Too many rows. Select a narrower branch or period.','ಹೆಚ್ಚು ಸಾಲುಗಳು. ಸಣ್ಣ ಶಾಖೆ ಅಥವಾ ಅವಧಿ ಆಯ್ಕೆ ಮಾಡಿ.'):v.error===403?t(lang,'Access unavailable.','ಪ್ರವೇಶ ಲಭ್ಯವಿಲ್ಲ.'):t(lang,'Value unavailable. Refresh to retry.','ಮೌಲ್ಯ ಲಭ್ಯವಿಲ್ಲ. ಮತ್ತೆ ಪ್ರಯತ್ನಿಸಿ.')}</p>:<p role="status">{refreshing?t(lang,'Loading…','ಲೋಡ್ ಆಗುತ್ತಿದೆ…'):t(lang,'Not refreshed.','ರಿಫ್ರೆಶ್ ಆಗಿಲ್ಲ.')}</p>}<p className="muted widget-desc">{m.description[ix]}</p></article>})}</div>
  {!config.widgets.length&&<p className="muted">{t(lang,'No saved widgets. Add one below to create your dashboard.','ಉಳಿಸಿದ ವಿಜೆಟ್‌ಗಳಿಲ್ಲ. ಕೆಳಗೆ ಸೇರಿಸಿ.')}</p>}
  <details className="report-layout" open={!config.widgets.length||undefined}><summary>{t(lang,'Customize widgets','ವಿಜೆಟ್‌ಗಳನ್ನು ಕಸ್ಟಮೈಸ್ ಮಾಡಿ')}</summary>
   <p className="muted">{t(lang,'Choose up to 8 widgets, their branches, periods and order. Save to apply changes.','8 ವಿಜೆಟ್‌ಗಳವರೆಗೆ, ಶಾಖೆ, ಅವಧಿ ಮತ್ತು ಕ್ರಮವನ್ನು ಆಯ್ಕೆ ಮಾಡಿ. ಬದಲಾವಣೆಗಳನ್ನು ಉಳಿಸಿ.')}</p>
   <div className="stack-form">{draft.map((w,i)=><div className="widget-config" key={w.id}><div className="report-filter"><label>{t(lang,'Metric','ಮಾಪನ')}<select disabled={busy} value={w.metric} onChange={e=>{const metric=e.target.value as Metric;update(w.id,{metric,days:metrics[metric].dated?(w.days||30):0})}}>{(Object.keys(metrics) as Metric[]).map(m=><option key={m} value={m}>{metrics[m].label[ix]}</option>)}</select></label><label>{t(lang,'Branch','ಶಾಖೆ')}<select disabled={busy} value={w.branchId} onChange={e=>update(w.id,{branchId:e.target.value})}><option value="">{t(lang,'All permitted branches','ಎಲ್ಲಾ ಅನುಮತಿಸಿದ ಶಾಖೆಗಳು')}</option>{w.branchId&&!config.branches.some(b=>b.id===w.branchId)&&<option value={w.branchId} disabled>{t(lang,'Branch access unavailable','ಶಾಖೆ ಪ್ರವೇಶ ಲಭ್ಯವಿಲ್ಲ')}</option>}{config.branches.map(b=><option key={b.id} value={b.id}>{b.name}{b.is_active?'':t(lang,' (inactive)',' (ನಿಷ್ಕ್ರಿಯ)')}</option>)}</select></label>{metrics[w.metric].dated&&<label>{t(lang,'Period (includes today)','ಅವಧಿ (ಇಂದು ಸೇರಿದಂತೆ)')}<select disabled={busy} value={w.days} onChange={e=>update(w.id,{days:Number(e.target.value)})}>{[7,30,90].map(n=><option key={n} value={n}>{n+' '+t(lang,'days','ದಿನಗಳು')}</option>)}</select></label>}</div><div className="shop-actions"><button className="secondary small" disabled={busy||i===0} onClick={()=>move(i,-1)} aria-label={t(lang,'Move widget up','ವಿಜೆಟ್ ಮೇಲಕ್ಕೆ')}>↑</button><button className="secondary small" disabled={busy||i===draft.length-1} onClick={()=>move(i,1)} aria-label={t(lang,'Move widget down','ವಿಜೆಟ್ ಕೆಳಕ್ಕೆ')}>↓</button><button className="secondary small" disabled={busy} onClick={()=>setDraft(prev=>prev.filter(x=>x.id!==w.id))}>{t(lang,'Remove','ತೆಗೆದುಹಾಕಿ')}</button></div></div>)}</div>
   <div className="shop-actions"><button className="secondary" disabled={busy||draft.length>=8} onClick={add}>{t(lang,'Add widget','ವಿಜೆಟ್ ಸೇರಿಸಿ')}</button><button className="primary" disabled={busy||!dirty||!canSave} onClick={()=>void save()}>{t(lang,'Save dashboard','ಡ್ಯಾಶ್‌ಬೋರ್ಡ್ ಉಳಿಸಿ')}</button>{dirty&&<button className="secondary" disabled={busy} onClick={()=>setDraft(config.widgets.map(w=>({...w})))}>{t(lang,'Discard edits','ಬದಲಾವಣೆಗಳನ್ನು ತ್ಯಜಿಸಿ')}</button>}</div>
   {!canSave&&<p className="shop-error">{t(lang,'Change or remove widgets for inaccessible branches before saving.','ಉಳಿಸುವ ಮೊದಲು ಪ್ರವೇಶವಿಲ್ಲದ ಶಾಖೆಯ ವಿಜೆಟ್ ಬದಲಿಸಿ ಅಥವಾ ತೆಗೆದುಹಾಕಿ.')}</p>}
  </details></>}
  {notice&&<p className={error?'shop-error':'muted'} role={error?'alert':'status'}>{notice}</p>}
  <div className="shop-actions"><button className="secondary" disabled={busy} onClick={()=>{if(!dirty||window.confirm(t(lang,'Discard unsaved changes and reload?','ಉಳಿಸದ ಬದಲಾವಣೆಗಳನ್ನು ತ್ಯಜಿಸಿ ಮರು ಲೋಡ್ ಮಾಡುವುದೇ?')))void reload()}}>{t(lang,'Reload saved dashboard','ಉಳಿಸಿದ ಡ್ಯಾಶ್‌ಬೋರ್ಡ್ ಮರು ಲೋಡ್ ಮಾಡಿ')}</button></div>
 </section>
}
