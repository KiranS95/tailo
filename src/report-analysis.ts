export type ReportRow=Record<string,string|number|boolean|null>;
export type ReportOrder={sortKey?:string;sortDirection?:'asc'|'desc';groupKey?:string};
export const groupKeys={deadlines:['branch','due'],fees:['branch','course','version'],stock:['branch','product','unit','low_stock'],repeat:['branch']} as const;
export const isAnalysis=(order:ReportOrder)=>!!(order.sortKey||order.groupKey);
export function orderRows<T extends ReportRow>(rows:T[],order:ReportOrder,locale='en-IN'):T[]{
 if(!isAnalysis(order))return rows;
 const collator=new Intl.Collator(locale,{sensitivity:'variant'});
 const compare=(a:ReportRow[string]|undefined,b:ReportRow[string]|undefined):number=>{
  if(a===b)return 0;
  if(a==null)return b==null?0:1;if(b==null)return -1;
  if(typeof a==='number'&&typeof b==='number')return a<b?-1:a>b?1:0;
  if(typeof a==='boolean'&&typeof b==='boolean')return Number(a)-Number(b);
  const x=String(a),y=String(b);
  return collator.compare(x,y)||(x<y?-1:x>y?1:0);
 };
 // Group order is always ascending; chosen sort applies within groups. Original report order breaks ties.
 return rows.map((row,index)=>({row,index})).sort((a,b)=>{
  const group=order.groupKey?compare(a.row[order.groupKey],b.row[order.groupKey]):0;
  if(group)return group;
  const sort=order.sortKey?compare(a.row[order.sortKey],b.row[order.sortKey]):0;
  return sort*(order.sortDirection==='desc'?-1:1)||a.index-b.index;
 }).map(x=>x.row);
}
export function pageRows<T>(rows:T[],analysis:boolean,offset:number):T[]{return analysis?rows.slice(offset,offset+100):rows.slice(0,100)}
export function hasNext(rows:unknown[],analysis:boolean,offset:number):boolean{return rows.length>(analysis?offset+100:100)}
