import React,{useEffect,useState} from 'react';
async function request<T>(tenant:string,action:string,data:Record<string,unknown>={}):Promise<T>{const r=await fetch('/api/boutique/learner/'+tenant,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({action,...data})});const v=await r.json();if(!r.ok)throw Error(v.error||'Request failed');return v}
export function LearnerAccessPanel({tenant,student,close}:{tenant:string;student:{id:string;name:string;email:string};close:()=>void}){
 const [info,setInfo]=useState<{state:string;email?:string;expiresAt?:string}|null>(null),[email,setEmail]=useState(student.email||''),[err,setErr]=useState(''),[busy,setBusy]=useState(false);
 async function run(action?:string){setBusy(true);setErr('');try{if(action)await request(tenant,action,{studentId:student.id,email});setInfo(await request(tenant,'student_access',{studentId:student.id}))}catch(e){setErr(String(e instanceof Error?e.message:e))}finally{setBusy(false)}}
 useEffect(()=>{void run()},[]);
 return <div className="inset-panel stack-form"><div className="panel-title"><h3>Learning access · {student.name}</h3><button className="secondary" onClick={close}>Close</button></div>{err&&<p className="form-error">{err}</p>}{info&&<p>Invitation: <strong>{info.state}</strong>{info.email?' · '+info.email:''}{info.state==='pending'&&info.expiresAt?' · expires '+new Date(info.expiresAt).toLocaleDateString('en-IN'):''}</p>}<p className="muted">Authorize the student's exact Google email. Share the <a href="/learn" target="_blank" rel="noreferrer">student portal</a> manually. No email is sent automatically.</p>{info?.state!=='accepted'&&<form className="order-field-row" onSubmit={e=>{e.preventDefault();void run('invite')}}><input aria-label="Google email" type="email" required value={email} onChange={e=>setEmail(e.target.value)} placeholder="Student Google email"/><button disabled={busy}>Authorize access</button></form>}{['pending','accepted','expired'].includes(info?.state||'')&&<button className="secondary" disabled={busy} onClick={()=>{if(confirm('Revoke this student learning access?'))void run('revoke')}}>Revoke access</button>}</div>
}
type Media={id:string;lesson_id:string;kind:string;bytes:number;duration_ms:number;state:string;cleanup_allowed:boolean};
type Job={id:string;lesson_id:string;kind:string;bytes:number;state?:string;reason:string;cleanup_allowed?:boolean;updated_at:string};
type Info={visible:boolean;quota:number;used:number;media:Media[];jobs?:Job[];history?:Job[];storageConfigured:boolean};
const mib=(n:number)=>(n/1048576).toFixed(2)+' MiB';
export function MediaManager({tenant,course,lessons}:{tenant:string;course:{id:string;status:string;preview_seconds:number};lessons:{id:string;title:string;kind:string;preview_override:number|null}[]}){
 const [info,setInfo]=useState<Info|null>(null),[busy,setBusy]=useState(false),[err,setErr]=useState(''),[ok,setOk]=useState('');
 const load=async()=>setInfo(await request<Info>(tenant,'media_list',{versionId:course.id}));
 async function run(fn:()=>Promise<void>){
  setBusy(true);setErr('');setOk('');
  try{await fn()}catch(e){setErr(String(e instanceof Error?e.message:e))}
  try{await load()}catch(e){setErr(String(e instanceof Error?e.message:e));setInfo(null)}
  finally{setBusy(false)}
 }
 useEffect(()=>{setInfo(null);void run(async()=>{})},[tenant,course.id,course.status,lessons.length]);
 const pendingMessage=(n:number)=>n?' '+n+' retired file(s) still need cleanup.':'';
 async function upload(lessonId:string,kind:string,file:File,slot?:Media){
  if(slot&&!confirm(kind==='full'?'Replace the draft full video? Its current opening preview will be retired after the new upload succeeds. Upload a new matching preview before publishing.':'Replace the draft opening preview?'))return;
  await run(async()=>{if(file.size>25*1024*1024)throw Error('Maximum file size is 25 MiB.');
   const r=await fetch('/api/boutique/learner/'+tenant+'/'+lessonId+'/'+kind+(slot?'?replace='+encodeURIComponent(slot.id):''),{method:'POST',headers:{'Content-Type':'video/mp4'},body:file});
   const v=await r.json();if(!r.ok)throw Error(v.error||'Upload failed');setOk((slot?'Video replaced.':'Video uploaded.')+pendingMessage(v.cleanupPending))
  })
 }
 async function remove(slot:Media){
  if(!confirm(slot.kind==='full'?'Permanently remove the draft full video and its opening preview?':'Permanently remove this draft preview?'))return;
  await run(async()=>{const r=await request<{cleanupPending:number}>(tenant,'video_remove',{mediaId:slot.id,confirmed:true});setOk('Video removed from lesson.'+pendingMessage(r.cleanupPending))})
 }
 async function clean(id:string){
  if(!confirm('Remove this retired or interrupted upload from private storage?'))return;
  await run(async()=>{await request(tenant,'video_cleanup',{mediaId:id});setOk('Retired object confirmed absent from storage.')})
 }
 async function verify(slot:Media,title:string){
  await run(async()=>{const r=await request<{status:string}>(tenant,'video_verify',{mediaId:slot.id});
   if(r.status!=='verified')throw Error(title+' · '+slot.kind+': '+(r.status==='missing'?'File is missing from storage.':'Stored file size does not match the video record.'));
   setOk(title+' · '+slot.kind+': stored file size verified.')
  })
 }
 const jobName=(j:Job)=>(lessons.find(l=>l.id===j.lesson_id)?.title||'Removed lesson')+' · '+(j.kind==='full'?'Full video':'Preview');
 const draft=course.status==='draft',jobs=info?.jobs||[],history=info?.history||[];
 return <section className="panel">
  <div className="panel-title"><h2>Learning media & public catalogue</h2><button className="secondary" disabled={busy} onClick={()=>void run(async()=>{})}>Refresh</button></div>
  {err&&<p role="alert" className="form-error">{err}</p>}{ok&&<p role="status" className="form-success">{ok}</p>}
  {info&&<>
   <p className="muted">Storage: {mib(info.used)} / {mib(info.quota)} · Maximum 25 MiB per MP4. Staged and retired files count until cleanup is verified.</p>
   {!info.storageConfigured&&<p className="form-error">Private R2 storage is not connected. Text courses can still be published.</p>}
   {course.status==='published'&&<label className="check-row"><input type="checkbox" checked={info.visible} disabled={busy} onChange={e=>{const visible=e.target.checked;void run(async()=>{await request(tenant,'catalog_set',{versionId:course.id,visible})})}}/>Show this version in the public learning catalogue</label>}
   {lessons.filter(l=>l.kind==='video').map(l=>{
    const preview=l.preview_override??course.preview_seconds,slots=info.media.filter(m=>m.lesson_id===l.id),locked=jobs.some(j=>j.lesson_id===l.id&&j.state==='staged')||slots.some(m=>m.state==='pending');
    return <div className="inset-panel" key={l.id}><h3>{l.title}</h3><div className="form-grid">
     {['full',...(preview>0||slots.some(m=>m.kind==='preview')?['preview']:[])].map(kind=>{
      const slot=slots.find(m=>m.kind===kind),ready=slot?.state==='ready',canUpload=draft&&!locked&&(kind==='full'||(preview>0&&slots.some(m=>m.kind==='full'&&m.state==='ready')));
      return <div className="stack-form" key={kind}>
       <strong>{kind==='full'?'Full MP4':'Opening preview ('+preview+'s max)'}</strong>
       {slot?<p>{slot.state==='pending'?'Interrupted or pending upload':'Ready'} · {mib(slot.bytes)} · {slot.duration_ms/1000}s</p>:<p className="muted">Not uploaded</p>}
       {ready&&<div className="button-row"><button className="secondary small" disabled={busy||!info.storageConfigured} onClick={()=>void verify(slot,l.title)}>Check storage</button>{draft&&<button className="secondary small" disabled={busy||locked||!info.storageConfigured} onClick={()=>void remove(slot)}>Remove</button>}</div>}
       {slot?.state==='pending'&&draft&&<button className="secondary small" disabled={busy||!info.storageConfigured||!slot.cleanup_allowed} onClick={()=>void clean(slot.id)}>Clean expired upload</button>}
       {canUpload&&<label>{ready?'Replace MP4':'Upload MP4'}<input aria-label={(ready?'Replace ':'Upload ')+kind+' video for '+l.title} type="file" accept="video/mp4,.mp4" disabled={busy||!info.storageConfigured} onChange={e=>{const file=e.target.files?.[0];e.target.value='';if(file)void upload(l.id,kind,file,slot)}}/></label>}
      </div>
     })}
    </div>{locked&&<p className="muted">An upload is pending. Refresh; interrupted uploads may be cleaned after 15 minutes.</p>}</div>
   })}
   {jobs.length>0&&<div className="inset-panel"><h3>Pending storage cleanup</h3><div className="table-wrap"><table><thead><tr><th>Video</th><th>Size</th><th>Status</th><th>Action</th></tr></thead><tbody>{jobs.map(j=><tr key={j.id}><td>{jobName(j)}</td><td>{mib(j.bytes)}</td><td>{j.state==='staged'?'Staged upload':j.reason||'Retired'}</td><td><button className="secondary small" disabled={busy||!info.storageConfigured||!j.cleanup_allowed} onClick={()=>void clean(j.id)}>{j.state==='staged'?'Clean expired upload':'Retry cleanup'}</button></td></tr>)}</tbody></table></div></div>}
   {history.length>0&&<details className="inset-panel"><summary>Recent storage cleanup history</summary>{history.map(j=><div className="panel-title" key={j.id}><span>{jobName(j)} · {j.reason} · {new Date(j.updated_at).toLocaleString('en-IN')}</span><button className="secondary small" disabled={busy||!info.storageConfigured} onClick={()=>void clean(j.id)}>Check again</button></div>)}</details>}
   <p className="muted">Upload the full video, then its separate opening preview if enabled. Replacing the full video retires its old preview. Published and archived media cannot be replaced or removed.</p>
  </>}
 </section>
}
