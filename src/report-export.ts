// Spreadsheet export helpers: text cells cannot become executable spreadsheet formulas.
export type ExportValue=string|number|null;
export type ReportSnapshot={title:string;details:[string,string][];headers:string[];rows:ExportValue[][];moneyColumns:number[]};
export function csvCell(value:ExportValue):string {
 if(value===null)return '""';
 if(typeof value==='number'){if(!Number.isFinite(value))throw Error('Invalid numeric value');return String(value)}
 // Spreadsheet formula starters (including Unicode variants and leading controls/whitespace).
 const unsafe=/^[\s\u0000-\u001f\u007f\uFEFF]*[=+\-@＝＋－＠]|^[\t\r\n]/u.test(value);
 return '"'+(unsafe?"'"+value:value).replaceAll('"','""')+'"';
}
export function csvReport(headers:string[],rows:ExportValue[][]):string {
 return '\ufeff'+[headers,...rows].map(row=>row.map(csvCell).join(',')).join('\r\n');
}
const encoder=new TextEncoder();
function xmlText(s:string):string{
 // XML 1.0 valid characters only. Preserve literal OOXML escape sequences.
 return [...s].filter(ch=>{const c=ch.codePointAt(0)!;return c===9||c===10||c===13||(c>=32&&c<=0xd7ff)||(c>=0xe000&&c<=0xfffd)||(c>=0x10000&&c<=0x10ffff)}).join('')
  .replace(/_x[0-9a-fA-F]{4}_/g,m=>'_x005F_'+m.slice(1))
  .replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;').replaceAll("'",'&apos;').replaceAll('\r','&#13;');
}
function columnName(index:number){let out='';for(let i=index+1;i>0;i=Math.floor((i-1)/26))out=String.fromCharCode(65+(i-1)%26)+out;return out}
const xmlHeader='<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
const ns='http://schemas.openxmlformats.org/spreadsheetml/2006/main';
function sheet(headers:string[],rows:ExportValue[][],moneyColumns:number[],freeze=true){
 const values=[headers,...rows];
 const cells=values.map((row,i)=>'<row r="'+(i+1)+'">'+row.map((v,j)=>{
  const ref=columnName(j)+(i+1),style=i===0?' s="1"':typeof v==='number'&&moneyColumns.includes(j)?' s="2"':'';
  if(v===null)return '<c r="'+ref+'"'+style+'/>';
  if(typeof v==='number'){if(!Number.isFinite(v))throw Error('Invalid numeric value');return '<c r="'+ref+'"'+style+'><v>'+String(v)+'</v></c>'}
  return '<c r="'+ref+'"'+style+' t="inlineStr"><is><t xml:space="preserve">'+xmlText(v)+'</t></is></c>';
 }).join('')+'</row>').join('');
 const cols=headers.map((h,i)=>'<col min="'+(i+1)+'" max="'+(i+1)+'" width="'+Math.min(42,Math.max(14,h.length+2))+'" customWidth="1"/>').join('');
 return xmlHeader+'<worksheet xmlns="'+ns+'"><sheetViews><sheetView workbookViewId="0">'+(freeze?'<pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>':'')+'</sheetView></sheetViews><cols>'+cols+'</cols><sheetData>'+cells+'</sheetData>'+(freeze?'<autoFilter ref="A1:'+columnName(headers.length-1)+values.length+'"/>':'')+'</worksheet>';
}
// Minimal ZIP32 stored archive. File names are fixed by this module, never user-controlled.
const crcTable=Uint32Array.from({length:256},(_,i)=>{let c=i;for(let bit=0;bit<8;bit++)c=(c&1)?0xedb88320^(c>>>1):c>>>1;return c>>>0});
function crc32(bytes:Uint8Array){let crc=0xffffffff;for(const byte of bytes)crc=crcTable[(crc^byte)&255]^(crc>>>8);return (crc^0xffffffff)>>>0}
function zip(files:[string,string][]):ArrayBuffer{
 const entries=files.map(([name,content])=>{const data=encoder.encode(content);return{name:encoder.encode(name),data,crc:crc32(data),offset:0}});
 const localSize=entries.reduce((a,e)=>a+30+e.name.length+e.data.length,0),centralSize=entries.reduce((a,e)=>a+46+e.name.length,0);
 const bytes=new Uint8Array(localSize+centralSize+22),v=new DataView(bytes.buffer);let pos=0;
 const u16=(offset:number,x:number)=>v.setUint16(pos+offset,x,true),u32=(offset:number,x:number)=>v.setUint32(pos+offset,x,true);
 for(const e of entries){e.offset=pos;u32(0,0x04034b50);u16(4,20);u16(6,0x0800);u16(12,33);u32(14,e.crc);u32(18,e.data.length);u32(22,e.data.length);u16(26,e.name.length);bytes.set(e.name,pos+30);bytes.set(e.data,pos+30+e.name.length);pos+=30+e.name.length+e.data.length}
 for(const e of entries){u32(0,0x02014b50);u16(4,20);u16(6,20);u16(8,0x0800);u16(14,33);u32(16,e.crc);u32(20,e.data.length);u32(24,e.data.length);u16(28,e.name.length);u32(42,e.offset);bytes.set(e.name,pos+46);pos+=46+e.name.length}
 u32(0,0x06054b50);u16(8,entries.length);u16(10,entries.length);u32(12,centralSize);u32(16,localSize);
 return bytes.buffer;
}
export function xlsxReport(report:ReportSnapshot):ArrayBuffer{
 if(!report.headers.length||report.headers.length>10||report.rows.length>2000||report.rows.some(r=>r.length!==report.headers.length))throw Error('Invalid report size');
 const rel='http://schemas.openxmlformats.org/package/2006/relationships',docRel='http://schemas.openxmlformats.org/officeDocument/2006/relationships';
 const styles=xmlHeader+'<styleSheet xmlns="'+ns+'"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="3"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="2" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>';
 return zip([
 ['[Content_Types].xml',xmlHeader+'<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/worksheets/sheet2.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>'],
 ['_rels/.rels',xmlHeader+'<Relationships xmlns="'+rel+'"><Relationship Id="rId1" Type="'+docRel+'/officeDocument" Target="xl/workbook.xml"/></Relationships>'],
 ['xl/workbook.xml',xmlHeader+'<workbook xmlns="'+ns+'" xmlns:r="'+docRel+'"><bookViews><workbookView/></bookViews><sheets><sheet name="Report" sheetId="1" r:id="rId1"/><sheet name="Details" sheetId="2" r:id="rId2"/></sheets></workbook>'],
 ['xl/_rels/workbook.xml.rels',xmlHeader+'<Relationships xmlns="'+rel+'"><Relationship Id="rId1" Type="'+docRel+'/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="'+docRel+'/worksheet" Target="worksheets/sheet2.xml"/><Relationship Id="rId3" Type="'+docRel+'/styles" Target="styles.xml"/></Relationships>'],
 ['xl/styles.xml',styles],['xl/worksheets/sheet1.xml',sheet(report.headers,report.rows,report.moneyColumns)],
 ['xl/worksheets/sheet2.xml',sheet(['Report',report.title],report.details,[],false)]
 ]);
}
