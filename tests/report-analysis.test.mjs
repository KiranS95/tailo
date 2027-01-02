import test from 'node:test';
import assert from 'node:assert/strict';
import {orderRows,isAnalysis,pageRows,hasNext,groupKeys} from '../src/report-analysis.ts';
test('V123 numeric sort and paging operate across the entire matching dataset, not the current page',()=>{
 const rows=Array.from({length:201},(_,i)=>({branch:'Main',available:i,sku:String(i)}));
 const ordered=orderRows(rows,{sortKey:'available',sortDirection:'desc'});
 assert.equal(ordered[0].available,200);assert.equal(ordered.at(-1).available,0);assert.equal(rows[0].available,0);
 assert.equal(pageRows(ordered,true,100)[0].available,100);
 assert.equal(pageRows(ordered,true,200)[0].available,0);
 assert.equal(hasNext(ordered,true,100),true);assert.equal(hasNext(ordered,true,200),false);
 assert.deepEqual(pageRows(rows.slice(0,101),false,100),rows.slice(0,100));assert.equal(hasNext(rows.slice(0,101),false,100),true);
 assert.equal(isAnalysis({}),false);assert.equal(orderRows(rows,{}),rows);
});
test('V123 grouping is contiguous with deterministic ties, then numeric or text ordering within each group',()=>{
 const rows=[{branch:'B',fee:2,sku:'01'},{branch:'A',fee:2,sku:'00'},{branch:'A',fee:10,sku:'10'},{branch:'B',fee:2,sku:'02'}];
 assert.deepEqual(orderRows(rows,{groupKey:'branch',sortKey:'fee',sortDirection:'desc'}).map(r=>r.sku),['10','00','01','02']);
 assert.deepEqual(orderRows(rows,{groupKey:'branch'}).map(r=>r.sku),['00','10','01','02']);
 assert.deepEqual(orderRows([{low_stock:true},{low_stock:false}],{sortKey:'low_stock'}).map(r=>r.low_stock),[false,true]);
 assert.ok(groupKeys.stock.includes('unit'));assert.ok(!groupKeys.stock.includes('available'));
});
