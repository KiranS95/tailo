import {useEffect,useState,type FormEvent} from 'react';
type Row=Record<string,any>;
const money=(n:number)=>new Intl.NumberFormat('en-IN',{style:'currency',currency:'INR'}).format(n/100);
const step=(unit:string)=>['metre','kg'].includes(unit)?0.001:1;
const when=(s:string)=>new Date(s).toLocaleString('en-IN',{timeZone:'Asia/Kolkata'});
const rounded=(n:number)=>Math.round(n*1000)/1000;
const names:Record<string,string>={return:'Unused return',waste:'Waste',reverse_return:'Return correction',reverse_waste:'Waste correction'};
async function request(tenant:string,action:string,data:Row){
 const response=await fetch('/api/boutique/shop/'+tenant,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({action,...data})});
 const json=await response.json();if(!response.ok)throw Error(json.error||'Material request failed');return json;
}
export function GarmentMaterials({tenant,branchId,itemId,onChanged}:{tenant:string;branchId:string;itemId?:string;onChanged?:()=>Promise<unknown>}){
 const [list,setList]=useState<Row[]>([]),[search,setSearch]=useState(''),[page,setPage]=useState(0),[selected,setSelected]=useState(itemId||''),[detail,setDetail]=useState<Row|null>(null),[historyPage,setHistoryPage]=useState(0);
 const [busy,setBusy]=useState(false),[error,setError]=useState(''),[saved,setSaved]=useState(''),[stock,setStock]=useState<Row[]>([]),[stockSearch,setStockSearch]=useState(''),[stockPage,setStockPage]=useState(0),[sku,setSku]=useState<Row|null>(null);
 const [issueOpen,setIssueOpen]=useState(false),[qty,setQty]=useState(''),[reason,setReason]=useState(''),[confirmed,setConfirmed]=useState(false),[id,setId]=useState(()=>crypto.randomUUID()),[adjust,setAdjust]=useState<Row|null>(null);
 async function run(fn:()=>Promise<void>){setBusy(true);setError('');try{await fn()}catch(e){setError(e instanceof Error?e.message:'Material request failed')}finally{setBusy(false)}}
 function resetForm(){setIssueOpen(false);setSku(null);setQty('');setReason('');setConfirmed(false);setAdjust(null);setId(crypto.randomUUID())}
 async function findGarments(offset=0){setList(await request(tenant,'material_garments',{branchId,search,offset}));setPage(offset)}
 async function readDetail(which=selected,offset=0){const value=await request(tenant,'material_detail',{branchId,itemId:which,offset});setDetail(value);setHistoryPage(offset);setSelected(which)}
 async function findStock(offset=0,query=stockSearch){setStock(await request(tenant,'stock',{branchId,search:query,offset}));setStockPage(offset)}
 useEffect(()=>{setSaved('');setDetail(null);resetForm();if(branchId)void run(async()=>{if(itemId)await readDetail(itemId);else await findGarments()})},[tenant,branchId,itemId]);
 async function save(e:FormEvent){e.preventDefault();if(!confirmed||!reason.trim())return;const n=Number(qty);
  const reversal=adjust&&adjust.kind.startsWith('reverse_');if(!reversal&&(!Number.isFinite(n)||n<=0))return;
  const payload={id,branchId,itemId:selected,reason:reason.trim(),confirmed:true};
  void run(async()=>{
   if(adjust)await request(tenant,'material_adjust',{...payload,issueId:adjust.issue.id,kind:adjust.kind,...(reversal?{targetId:adjust.target.id}:{qty:n})});
   else if(sku)await request(tenant,'material_issue',{...payload,variantId:sku.id,unit:sku.unit,qty:n,ownership:'boutique'});
   else return;
   resetForm();setSaved(adjust?'Material adjustment recorded.':'Material issued and stock deducted.');await readDetail(selected,0);
   if(onChanged)await onChanged();
  });
 }
 const g=detail?.garment;
 const canIssue=!!detail?.branchActive&&!!g?.can_issue;
 const activeAdjust=adjust?.issue;
 const remaining=activeAdjust?rounded(Number(activeAdjust.qty)-Number(activeAdjust.returned)-Number(activeAdjust.wasted)):0;
 const adjustmentReversal=!!adjust&&adjust.kind.startsWith('reverse_');
 return <div className="material-workspace stack-form">
  {error&&<p className="shop-error" role="alert">{error}</p>}{saved&&<p className="shop-success" role="status">{saved}</p>}
  {!itemId&&!detail&&<><form className="shop-search" onSubmit={e=>{e.preventDefault();void run(()=>findGarments(0))}}><input aria-label="Find garment" placeholder="Order number, garment or wearer" value={search} onChange={e=>setSearch(e.target.value)}/><button className="secondary" disabled={busy}>Search</button></form>
   <div className="table-wrap"><table><thead><tr><th>Order</th><th>Garment / wearer</th><th>Status</th><th></th></tr></thead><tbody>{list.slice(0,50).map(x=><tr key={x.item_id}><td>{x.order_number}</td><td>{x.service_name}<br/><small>{x.family_name}</small></td><td>{x.status}</td><td><button type="button" className="secondary small" disabled={busy} onClick={()=>{resetForm();setSaved('');void run(()=>readDetail(x.item_id))}}>Materials</button></td></tr>)}</tbody></table></div>
   {!list.length&&!busy&&<p className="muted">No eligible cutting-stage garments or historical material records found.</p>}
   <div className="shop-actions"><button className="secondary small" disabled={busy||page===0} onClick={()=>void run(()=>findGarments(page-50))}>Previous</button><button className="secondary small" disabled={busy||list.length<=50} onClick={()=>void run(()=>findGarments(page+50))}>Next</button></div></>}
  {detail&&g&&<><div className="shop-heading"><div><h3>{g.order_number} · {g.service_name}</h3><p className="muted">{g.family_name} · {g.status} · {g.fabric==='customer'?'Customer main fabric':'Boutique main fabric'}</p></div>{!itemId&&<button className="secondary small" disabled={busy} onClick={()=>{resetForm();setDetail(null);setSelected('');setSaved('');void run(()=>findGarments(page))}}>Back to garments</button>}</div>
   {detail.owner&&<div className="metric-grid boutique-metrics"><article className="metric"><span>{detail.summary.uncosted?'Known material cost (partial)':'Net issued material cost'}</span><strong>{money(Number(detail.summary.knownCost))}</strong>{detail.summary.uncosted>0&&<small>{detail.summary.uncosted} issue(s) have no purchase-cost evidence.</small>}</article></div>}
   <p className="muted">Issue only actual boutique-owned stock used for cutting. Customer-owned fabric is never issued from boutique stock; boutique-owned lining and accessories may be issued separately.</p>
   {canIssue&&!issueOpen&&!adjust&&<button className="primary" type="button" disabled={busy} onClick={()=>{resetForm();setIssueOpen(true);setStockSearch('');void run(()=>findStock(0,''))}}>Issue material for cutting</button>}
   {!canIssue&&<p className="muted">New issue is unavailable after the cutting-stage window, while on hold, or before confirmation. Existing history is retained; actual unused returns and waste can still be recorded in an active branch.</p>}
   {issueOpen&&<div className="material-entry"><h3>Issue boutique material</h3><form className="shop-search" onSubmit={e=>{e.preventDefault();void run(()=>findStock(0))}}><input aria-label="Find stock material" placeholder="Product, SKU or barcode" value={stockSearch} onChange={e=>setStockSearch(e.target.value)}/><button className="secondary" disabled={busy}>Search</button></form>
   <div className="table-wrap"><table><thead><tr><th>Item</th><th>Available</th><th></th></tr></thead><tbody>{stock.slice(0,50).filter(x=>x.active&&Number(x.balance.available)>0).map(x=><tr key={x.id}><td>{x.product} · {x.label}<br/><small>{x.sku}</small></td><td>{x.balance.available} {x.unit}</td><td><button type="button" className={sku?.id===x.id?'primary small':'secondary small'} disabled={busy} onClick={()=>{setSku(x);setQty('');setConfirmed(false)}}>{sku?.id===x.id?'Selected':'Select'}</button></td></tr>)}</tbody></table></div>
   <div className="shop-actions"><button className="secondary small" disabled={busy||stockPage===0} onClick={()=>void run(()=>findStock(stockPage-50))}>Previous</button><button className="secondary small" disabled={busy||stock.length<=50} onClick={()=>void run(()=>findStock(stockPage+50))}>Next</button></div>
   {sku&&<form className="stack-form" onSubmit={save}><strong>{sku.product} · {sku.label} ({sku.sku})</strong><div className="form-grid"><label>Actual quantity issued ({sku.unit})<input type="number" required min={step(sku.unit)} max={Math.min(1000000,Number(sku.balance.available))} step={step(sku.unit)} value={qty} onChange={e=>{setQty(e.target.value);setConfirmed(false)}}/></label><label>Reason / cutting reference<input required maxLength={500} value={reason} onChange={e=>setReason(e.target.value)}/></label></div><label className="finance-check"><input type="checkbox" required checked={confirmed} onChange={e=>setConfirmed(e.target.checked)}/>I confirm this boutique-owned material was physically issued for cutting, not customer-owned fabric.</label><button className="primary" disabled={busy||!confirmed||!reason.trim()||Number(qty)<=0}>Confirm issue</button></form>}
   <button className="secondary" disabled={busy} onClick={resetForm}>Close</button></div>}
   {adjust&&<form className="stack-form material-entry" onSubmit={save}><h3>{names[adjust.kind]} · {activeAdjust.label}</h3>{adjustmentReversal?<p>Correct the recorded {names[adjust.target.kind]?.toLowerCase()} of {adjust.target.qty} {activeAdjust.unit}. This is permanent audit history.{adjust.kind==='reverse_return'?' Available stock must be sufficient to remove the erroneous return.':''}</p>:<label>{adjust.kind==='return'?'Physically returned unused stock':'Waste from issued material'} ({activeAdjust.unit})<input type="number" required min={step(activeAdjust.unit)} max={remaining} step={step(activeAdjust.unit)} value={qty} onChange={e=>{setQty(e.target.value);setConfirmed(false)}}/></label>}
   <label>Reason<input required maxLength={500} value={reason} onChange={e=>setReason(e.target.value)}/></label><p className="muted">{adjust.kind==='return'?'Only actual reusable stock is restored.':adjust.kind==='waste'?'Already-issued stock is not deducted again.':adjust.kind==='reverse_return'?'Reverses the original stock return, with an availability check.':'Corrects the waste record without changing stock.'}</p><label className="finance-check"><input type="checkbox" required checked={confirmed} onChange={e=>setConfirmed(e.target.checked)}/>I confirm this actual movement or correction.</label><div className="shop-actions"><button className="primary" disabled={busy||!confirmed||!reason.trim()}>Record {names[adjust.kind].toLowerCase()}</button><button type="button" className="secondary" disabled={busy} onClick={resetForm}>Close</button></div></form>}
   <h3>Material issue history</h3>{!detail.issues.length&&<p className="muted">No material issued.</p>}
   {detail.issues.slice(0,50).map((i:Row)=>{const left=rounded(Number(i.qty)-Number(i.returned)-Number(i.wasted));return <article key={i.id} className="material-entry"><div className="shop-heading"><div><strong>{i.label} · {i.sku}</strong><p className="muted">{when(i.at)} · {i.actor_name}</p></div>{detail.owner&&<strong>{i.net_cost===null?'Cost unavailable':money(Number(i.net_cost))}</strong>}</div>
   <div className="material-quantities"><span>Issued <strong>{i.qty} {i.unit}</strong></span><span>Returned <strong>{i.returned} {i.unit}</strong></span><span>Waste <strong>{i.wasted} {i.unit}</strong></span><span>Not returned / wasted <strong>{left} {i.unit}</strong></span></div><p>{i.reason}</p>
   {detail.owner&&i.cost!==null&&<p className="muted">Original issue cost: {money(Number(i.cost))} · Weighted purchase rate: {money(Number(i.basis_amount)/Number(i.basis_qty))} / {i.unit} (from {Number(i.basis_qty).toLocaleString('en-IN')} {i.unit} net supplier receipts)</p>}
   {detail.branchActive&&left>0&&!issueOpen&&!adjust&&<div className="shop-actions"><button className="secondary small" disabled={busy} onClick={()=>{resetForm();setAdjust({issue:i,kind:'return'})}}>Return unused</button><button className="secondary small" disabled={busy} onClick={()=>{resetForm();setAdjust({issue:i,kind:'waste'})}}>Record waste</button></div>}
   {i.events.length>0&&<details><summary>Adjustment history ({i.events.length}{i.events.length===100?'+':''})</summary><div className="table-wrap"><table><thead><tr><th>Date / person</th><th>Action</th><th>Quantity</th><th>Reason</th>{detail.owner&&<th></th>}</tr></thead><tbody>{i.events.map((event:Row)=><tr key={event.id}><td>{when(event.at)}<br/><small>{event.actor_name}</small></td><td>{names[event.kind]}</td><td>{event.qty} {i.unit}</td><td>{event.reason}</td>{detail.owner&&<td>{detail.branchActive&&event.reversible&&!adjust&&!issueOpen&&<button className="secondary small" disabled={busy} onClick={()=>{resetForm();setAdjust({issue:i,kind:'reverse_'+event.kind,target:event})}}>Correct</button>}</td>}</tr>)}</tbody></table></div></details>}
   </article>})}
   <div className="shop-actions"><button className="secondary small" disabled={busy||historyPage===0||!!adjust||issueOpen} onClick={()=>void run(()=>readDetail(selected,historyPage-50))}>Previous</button><button className="secondary small" disabled={busy||detail.issues.length<=50||!!adjust||issueOpen} onClick={()=>void run(()=>readDetail(selected,historyPage+50))}>Next</button></div>
  </>}
 </div>
}
export function GarmentMaterialPanel({tenant,branchId,itemId,onChanged}:{tenant:string;branchId:string;itemId?:string;onChanged?:()=>Promise<unknown>}){
 const [open,setOpen]=useState(false);
 return <div className="material-panel"><button type="button" className="secondary small" aria-expanded={open} onClick={()=>setOpen(!open)}>{open?'Hide material records':itemId?'Garment materials':'Garment material issue & history'}</button>{open&&<GarmentMaterials key={branchId+':'+(itemId||'all')} tenant={tenant} branchId={branchId} itemId={itemId} onChanged={onChanged}/>}</div>
}
