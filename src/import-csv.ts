export type ImportRow={name:string;phone:string;email:string;address:string;consent:boolean};
export function parseImport(text:string,kind:'customer'|'student'):ImportRow[]{
 if(text.length>55000)throw Error('CSV is too large. Use smaller files (maximum 30 rows).');
 text=text.replace(/^\uFEFF/,'');
 const rows:string[][]=[];let row:string[]=[],cell='',quoted=false,closed=false;
 const finish=()=>{row.push(cell);cell='';closed=false;};
 const line=()=>{finish();if(row.some(x=>x.trim()!==''))rows.push(row);row=[];};
 for(let i=0;i<text.length;i++){
  const c=text[i];
  if(quoted){if(c==='"'){if(text[i+1]==='"'){cell+='"';i++;}else{quoted=false;closed=true;}}else cell+=c;continue;}
  if(c===','){finish();continue;}
  if(c==='\r'||c==='\n'){if(c==='\r'&&text[i+1]==='\n')i++;line();continue;}
  if(closed)throw Error('Unexpected text after a closing quote.');
  if(c==='"'){if(cell!=='')throw Error('Unexpected quote inside a field.');quoted=true;continue;}
  cell+=c;
 }
 if(quoted)throw Error('Unclosed quoted CSV field.');
 if(row.length||cell||closed)line();
 const header=kind==='customer'?['name','phone','email','address','consent']:['name','phone','email','consent'];
 if(!rows.length||rows[0].map(x=>x.trim().toLowerCase()).join(',')!==header.join(','))throw Error('Use the exact CSV template: '+header.join(','));
 if(rows.length<2||rows.length>31)throw Error('Use 1–30 data rows.');
 return rows.slice(1).map((r,i)=>{
  if(r.length!==header.length)throw Error('Incorrect number of fields on CSV record '+(i+2));
  const [name,phone,email]=r;
  return {name:name.trim(),phone:phone.trim(),email:email.trim().toLowerCase(),address:kind==='customer'?r[3].trim():'',consent:r[header.length-1].trim().toLowerCase()==='yes'};
 });
}
