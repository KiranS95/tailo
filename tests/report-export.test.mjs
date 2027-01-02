import test from 'node:test';
import assert from 'node:assert/strict';
import {csvCell,csvReport,xlsxReport} from '../src/report-export.ts';
test('V122 CSV exports escape formulas, delimiters, text and preserve numeric values',()=>{
 for(const input of ['=1+1',' +A1','-1+2','@SUM(A1)','\ttext','\rtext','\ntext','＋A1','\uFEFF=1+1'])assert.ok(csvCell(input).startsWith('"\''),input);
 assert.equal(csvCell(-12.5),'-12.5');assert.equal(csvCell(0),'0');
 assert.equal(csvCell('A,"B"'),'"A,""B"""');assert.equal(csvCell('ಹತ್ತಿ'),'"ಹತ್ತಿ"');assert.equal(csvCell(null),'""');
 assert.equal(csvReport(['Branch','Balance'],[['Main',-5.5],['Second',0]]),'\ufeff"Branch","Balance"\r\n"Main",-5.5\r\n"Second",0');
 assert.throws(()=>csvCell(Infinity),/Invalid numeric/);
});
function entries(arrayBuffer){
 const data=Buffer.from(arrayBuffer),files=new Map();let pos=0;
 while(data.readUInt32LE(pos)===0x04034b50){
  const length=data.readUInt16LE(pos+26),size=data.readUInt32LE(pos+18),extra=data.readUInt16LE(pos+28);
  assert.equal(data.readUInt16LE(pos+8),0);const name=data.toString('utf8',pos+30,pos+30+length),start=pos+30+length+extra;
  files.set(name,data.toString('utf8',start,start+size));pos=start+size;
 }
 assert.equal(data.readUInt32LE(pos),0x02014b50);assert.equal(data.readUInt32LE(data.length-22),0x06054b50);
 assert.equal(data.readUInt16LE(data.length-12),files.size);return files;
}
test('V122 XLSX is an OOXML workbook with typed safe text and numeric money columns',()=>{
 const book={title:'Stock report',details:[['Branch','ಎಲ್ಲಾ'],['Search','@danger']],headers:['SKU','Balance'],rows:[['=3+3',-12.5],['<>&"\u0000_x000D_',123.4],['00123',null]],moneyColumns:[1]};
 const files=entries(xlsxReport(book));assert.equal(files.size,7);
 const sheet=files.get('xl/worksheets/sheet1.xml'),details=files.get('xl/worksheets/sheet2.xml');
 assert.match(sheet,/<c r="A2" t="inlineStr"><is><t xml:space="preserve">=3\+3<\/t>/);
 assert.match(sheet,/<c r="B2" s="2"><v>-12.5<\/v>/);
 assert.match(sheet,/&lt;&gt;&amp;&quot;_x005F_x000D_/);
 assert.match(sheet,/>00123<\/t>/);assert.ok(!sheet.includes('<f>'));assert.ok(!sheet.includes('\u0000'));
 assert.match(details,/ಎಲ್ಲಾ/);assert.match(details,/>@danger<\/t>/);
 assert.match(files.get('xl/workbook.xml'),/name="Details"/);
 assert.match(files.get('xl/styles.xml'),/numFmtId="2"/);
 assert.throws(()=>xlsxReport({...book,rows:Array.from({length:2001},()=>['A',1])}),/Invalid report size/);
 assert.throws(()=>xlsxReport({...book,rows:[['A']]}),/Invalid report size/);
});
