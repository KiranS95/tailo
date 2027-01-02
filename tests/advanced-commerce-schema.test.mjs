import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {PGlite} from '@electric-sql/pglite';
const read=path=>readFile(new URL('../'+path,import.meta.url),'utf8'),hash=n=>n.toString(16).padStart(64,'0');
test('V125 converted supplier receipts, V114 supplier returns, cash close and billing',async()=>{
 const db=new PGlite();
 try{
  for(const m of ['001_foundation','002_super_admin'])await db.exec(await read('db/migrations/'+m+'.sql'));
  await db.exec((await read('db/03_admin_runtime.sql')).replace(" PASSWORD 'REPLACE_WITH_UNIQUE_TEMPORARY_PASSWORD'",""));
  const q=async(s,p=[]) =>(await db.query(s,p)).rows[0]?.result;
  await db.exec('set role tailo_admin_runtime');
  await q("select tailo.v102_begin_admin_session('admin-sub','admin@gmail.com','Admin',$1)",[hash(1)]);
  await q("select tailo.v102_mfa_prepare($1,'cipher')",[hash(1)]);
  await q("select tailo.v102_mfa_attempt($1)",[hash(1)]);
  await q("select tailo.v102_mfa_complete($1,$2,$3,'cipher')",[hash(1),hash(2),Math.floor(Date.now()/30000)]);
  const a=await q("select tailo.v102_create_boutique($1,'Vani Creations','vani-creations','Main') result",[hash(2)]);
  const b=await q("select tailo.v102_create_boutique($1,'Other','other-boutique','Main') result",[hash(2)]);
  for(const x of [a,b])await q("select tailo.v102_set_boutique_status($1,$2,'active','Approved')",[hash(2),x]);
  await db.exec('reset role');
  await db.exec(await read('db/migrations/003_boutique_access.sql'));
  await db.exec((await read('db/04_boutique_runtime.sql')).replace(" PASSWORD 'REPLACE_WITH_UNIQUE_TEMPORARY_PASSWORD'",""));
  await db.exec('set role tailo_admin_runtime');
  const admin=(tenant,action,data)=>q('select tailo.v103_admin_access($1,$2,$3,$4::jsonb) result',[hash(2),tenant,action,JSON.stringify(data)]);
  await admin(a,'invite',{email:'admin@gmail.com'});
  await admin(b,'invite',{email:'other@gmail.com'});
  await admin(a,'limit',{branchLimit:2});
  await db.exec('reset role; set role tailo_boutique_runtime');
  const begin=(sub,email,t)=>q("select tailo.v103_begin_session($1,$2,'Fixture User',$3) result",[sub,email,t]);
  const mfa=async(old,fresh,cipher)=>{
   await q('select tailo.v103_mfa_prepare($1,$2)',[old,cipher]);
   await q('select tailo.v103_mfa_attempt($1)',[old]);
   assert.equal(await q('select tailo.v103_mfa_complete($1,$2,$3,$4) result',[old,fresh,Math.floor(Date.now()/30000),cipher]),true);
  };
  await begin('admin-sub','admin@gmail.com',hash(3));await mfa(hash(3),hash(4),'boutiqueA');
  await begin('other-sub','other@gmail.com',hash(5));await mfa(hash(5),hash(6),'boutiqueB');
  const ws=(t,tenant,action,data={})=>q('select tailo.v103_workspace($1,$2,$3,$4::jsonb) result',[t,tenant,action,JSON.stringify(data)]);
  const aMain=(await ws(hash(4),a,'read')).branches[0].id,bMain=(await ws(hash(6),b,'read')).branches[0].id;
  const second=(await ws(hash(4),a,'branch',{id:null,code:'B2',name:'Second',active:true})).id;
  const role=(await ws(hash(4),a,'role',{id:null,code:'customer',name:'Customer manager',permissions:['customers.manage']})).id;
  const tailor=(await ws(hash(4),a,'role',{id:null,code:'tailor',name:'Tailor',permissions:['orders.manage']})).id;
  await ws(hash(4),a,'invite',{email:'staff@gmail.com',roleId:role,branchIds:[second]});
  await ws(hash(4),a,'invite',{email:'tailor@gmail.com',roleId:tailor,branchIds:[aMain]});
  await begin('staff-sub','staff@gmail.com',hash(7));await mfa(hash(7),hash(8),'staffCipher');
  await begin('tailor-sub','tailor@gmail.com',hash(9));await mfa(hash(9),hash(10),'tailorCipher');
  await db.exec('reset role');
  await db.exec(await read('db/migrations/004_customers_measurements.sql'));

  await db.exec(await read('db/migrations/005_stitching_orders.sql'));

  await db.exec(await read('db/migrations/006_courses_students.sql'));
  await db.exec(await read('db/migrations/007_student_portal_media.sql'));
  for(const m of ['008_training_catalogue_fix','009_learner_viewer_id','010_products_inventory','011_finance_billing_reports','012_subscriptions_notifications','013_customer_storefront','014_learning_completion','015_boutique_operations','016_advanced_stitching','017_advanced_learning','018_advanced_commerce','019_platform_enhancements','020_operational_reports','021_stitching_draft_amendments','022_public_design_gallery','023_safe_media_lifecycle','024_product_catalogue_media','025_custom_report_layouts','026_operational_report_exports','027_report_analysis_dashboard','028_garment_cancellations'])await db.exec(await read('db/migrations/'+m+'.sql'));
  await db.exec('set role tailo_admin_runtime');
  const pp=(t,act,d={})=>q('select tailo.v119_admin($1,$2,$3::jsonb) result',[t,act,JSON.stringify(d)]);
  await q("select tailo.v102_begin_admin_session('admin-sub','admin@gmail.com','Admin',$1)",[hash(33)]);
  await assert.rejects(pp(hash(33),'sessions'),/admin_required/);
  assert.equal((await pp(hash(2),'sessions')).otherSessions,1);
  assert.equal((await pp(hash(2),'revoke_others')).revoked,1);
  const audit=await pp(hash(2),'audit');
  assert.ok(audit.length>0);assert.ok(audit.every(e=>e.details===undefined&&e.reason===undefined));
  await db.exec('reset role; set role tailo_boutique_runtime');
  const {randomUUID}=await import('node:crypto');
  const call=(fn,token,tenant,action,data={})=>q('select tailo.'+fn+'($1,$2,$3,$4::jsonb) result',[token,tenant,action,JSON.stringify(data)]);
  const c=(ac,d={})=>call('v118_commerce',hash(4),a,ac,d);
  const shop=(ac,d={})=>call('v110_shop',hash(4),a,ac,d);
  const fin=(ac,d={})=>call('v111_finance',hash(4),a,ac,d);
  const today=(await c('setup')).today;
  const pc=(act,d={},token=hash(4),tenant=a)=>call('v119_workspace',token,tenant,act,d);
  assert.deepEqual(await pc('notice_settings'),{customer:true,student:true,revision:0});
  await assert.rejects(pc('notice_save',{customer:false,student:false,revision:0},hash(8)),/owner_required/);
  assert.equal((await pc('notice_save',{customer:false,student:true,revision:0})).revision,1);
  await assert.rejects(pc('notice_save',{customer:true,student:true,revision:0}),/settings_changed/);
  assert.ok((await pc('audit',{search:'platform.notification_settings'})).some(e=>e.event_type==='platform.notification_settings'));
  await assert.rejects(pc('audit',{},hash(8)),/owner_required/);
  await assert.rejects(pc('audit',{},hash(4),b),/tenant_access_required/);
  await assert.rejects(db.query('select * from tailo.event_notices'),/permission denied/);
  await assert.rejects(db.query("select tailo.v119_session_control(null,'x','admin','sessions')"),/permission denied/);
  await begin('admin-sub','admin@gmail.com',hash(31));
  assert.equal((await pc('sessions')).otherSessions,1);
  assert.equal((await pc('revoke_others')).revoked,1);
  await assert.rejects(pc('sessions',{},hash(31)),/tenant_access_required/);

  await assert.rejects(call('v118_commerce',hash(8),a,'setup'),/owner_required/);
  await assert.rejects(call('v118_commerce',hash(4),b,'setup'),/tenant_access_required/);
  await assert.rejects(db.query('select * from tailo.suppliers'),/permission denied/);
  const cat=randomUUID(),prod=randomUUID(),v=randomUUID(),sup=randomUUID(),p=randomUUID(),ord=randomUUID();
  await shop('category_save',{id:cat,name:'Fabric',active:true});
  await shop('product_save',{id:prod,categoryId:cat,name:'Cotton',active:true});
  await shop('variant_save',{id:v,productId:prod,sku:'COT',label:'Red',unit:'metre',sellingPrice:10000,purchasePrice:5000,reorderLevel:2,active:true});
  await c('supplier_save',{id:sup,name:'Supplier',active:true});
  const receipt={id:p,branchId:aMain,supplierId:sup,reference:'PO-1',receivedOn:today,dueOn:today,lines:[{variantId:v,qty:10,unitCost:5000}]};
  await c('purchase_receive',receipt);
  // Upgrade a populated V124 database: keep old receipt quantities, price and total.
  await db.exec('reset role');
  await db.exec(await read('db/migrations/029_purchase_unit_conversion.sql'));
  await db.exec(await read('db/migrations/030_garment_materials.sql'));
  await db.exec(await read('db/migrations/031_roll_batch_tracking.sql'));
  await db.exec(await read('db/migrations/032_stitching_credit_notes.sql'));
  await db.exec(await read('db/migrations/033_stitching_order_closure.sql'));
  await db.exec('set role tailo_boutique_runtime');
  assert.equal((await c('setup')).purchaseUnitConversion,true);
  const legacy=(await c('purchase_detail',{purchaseId:p})).lines[0];
  assert.deepEqual([Number(legacy.qty),legacy.unit,Number(legacy.purchase_qty),legacy.purchase_unit,legacy.unit_cost,legacy.amount],[10,'metre',10,'metre',5000,50000]);

  await assert.rejects(c('purchase_receive',receipt),/duplicate key/);
  const stock=async()=>Number((await shop('stock',{branchId:aMain}))[0].balance.physical);
  const due=async()=>(await c('supplier_summary',{branchId:aMain})).due;
  assert.equal(await stock(),10);assert.equal(await due(),50000);
  await assert.rejects(c('purchase_receive',{...receipt,id:randomUUID(),branchId:bMain}),/branch_access_required/);
  const payment={id:randomUUID(),purchaseId:p,amount:35000,method:'cash',reference:'Verified cash'};
  await c('supplier_pay',payment);await assert.rejects(c('supplier_pay',payment),/duplicate key|invalid_supplier_payment/);
  assert.equal(await due(),15000);assert.equal((await fin('summary',{source:'supplier'})).outflow,35000);
  await assert.rejects(c('supplier_pay',{...payment,id:randomUUID(),amount:15001}),/invalid_supplier_payment/);
  await shop('order_create',{branchId:aMain,orderId:ord,kind:'reservation',holdHours:24,lines:[{variantId:v,qty:4,expectedPrice:10000}]});
  const ret={id:randomUUID(),purchaseId:p,reason:'supplier return',method:'cash',reference:'Verified refund',lines:[{variantId:v,qty:8}],expectedCredit:40000,refundAmount:25000};
  await assert.rejects(c('supplier_return',ret),/return_quantity_unavailable/);
  assert.equal(await stock(),10);assert.equal(await due(),15000);
  const ret1={...ret,id:randomUUID(),lines:[{variantId:v,qty:2}],expectedCredit:10000,refundAmount:0};
  await c('supplier_return',ret1);assert.equal(await stock(),8);assert.equal(await due(),5000);
  await shop('pay',{orderId:ord,amount:40000,method:'cash'});await shop('pickup',{orderId:ord});assert.equal(await stock(),4);
  await c('supplier_return',{...ret,id:randomUUID(),lines:[{variantId:v,qty:3}],expectedCredit:15000,refundAmount:10000});
  assert.equal(await stock(),1);assert.equal(await due(),0);
  assert.equal((await fin('summary',{source:'supplier'})).net,-25000);
  const bill=await fin('bill_issue',{source:'shop',sourceId:ord});assert.equal(bill.snapshot.total,40000);
  const rr={id:randomUUID(),orderId:ord,reason:'Customer return',method:'cash',reference:'Refund verified',lines:[{variantId:v,qty:1,saleable:true}],expectedRefund:10000};
  await assert.rejects(c('shop_return',{...rr,expectedRefund:9999}),/return_amount_changed/);
  await c('shop_return',rr);assert.equal(await stock(),2);
  await assert.rejects(shop('return',{orderId:ord,amount:40000,method:'cash',reference:'Refund',reason:'Return'}),/use_line_return/);
  assert.equal((await shop('order_detail',{orderId:ord})).lines[0].returned,1);assert.equal((await shop('order_detail',{orderId:ord})).returns[0].lines[0].saleable,true);
  await assert.rejects(c('shop_return',{...rr,id:randomUUID(),lines:[{variantId:v,qty:4,saleable:true}],expectedRefund:40000}),/return_quantity_unavailable/);
  await c('shop_return',{...rr,id:randomUUID(),lines:[{variantId:v,qty:3,saleable:false}],expectedRefund:30000});
  assert.equal(await stock(),2);assert.equal((await shop('order_detail',{orderId:ord})).order.state,'returned');
  assert.equal((await fin('bill_read',{source:'shop',sourceId:ord})).snapshot.total,40000);
  assert.equal((await fin('summary',{source:'shop'})).net,0);
  const o2=randomUUID();
  await c('billing_save',{prefix:'VC',seriesScope:'branch',address:'Bengaluru',contact:'123',footer:'Thank you'});
  await shop('order_create',{branchId:aMain,orderId:o2,kind:'walk_in',holdHours:24,lines:[{variantId:v,qty:1,expectedPrice:10000}]});
  await shop('pay',{orderId:o2,amount:10000,method:'cash'});await shop('pickup',{orderId:o2});
  await c('shop_return',{...rr,id:randomUUID(),orderId:o2,lines:[{variantId:v,qty:0.5,saleable:true}],expectedRefund:5000});
  const b2=await fin('bill_issue',{source:'shop',sourceId:o2});assert.match(b2.number,/^VC-/);assert.equal(b2.snapshot.total,10000);assert.equal(b2.balance,0);assert.equal(b2.snapshot.billing.address,'Bengaluru');
  await c('billing_save',{prefix:'NEW',seriesScope:'tenant',address:'New',contact:'',footer:''});
  assert.deepEqual(await fin('bill_read',{source:'shop',sourceId:o2}),b2);
  const cash=await c('cash_read',{branchId:aMain,day:today});
  assert.equal(cash.inflow-cash.outflow,-20000);
  const close={id:randomUUID(),branchId:aMain,day:today,signature:cash.signature,expectedRevision:0,opening:25000,counted:5000,reason:''};
  await c('cash_close',close);const first=(await c('cash_read',{branchId:aMain,day:today})).revisions[0];assert.equal(first.difference,0);
  await fin('entry',{id:randomUUID(),branchId:aMain,amount:100,direction:'income',category:'Misc',description:'Test',method:'cash',reference:'',entryDate:today});
  const newCash=await c('cash_read',{branchId:aMain,day:today});
  assert.notEqual(newCash.signature,first.ledger_signature);
  await assert.rejects(c('cash_close',{...close,id:randomUUID(),expectedRevision:1}),/cash_changed/);
  await assert.rejects(c('cash_close',{...close,id:randomUUID(),expectedRevision:1,signature:newCash.signature,counted:5100}),/cash_reason_required/);
  await c('cash_close',{...close,id:randomUUID(),expectedRevision:1,signature:newCash.signature,counted:5100,reason:'Late transaction'});
  assert.equal((await c('cash_read',{branchId:aMain,day:today})).revisions.length,2);
  await assert.rejects(c('cash_read',{branchId:bMain,day:today}),/branch_access_required/);
  // V125: mixed package lengths, exact original invoice cost and stock-unit returns.
  const startingStock=await stock(),startingDue=await due(),rollId=randomUUID();
  const rollLine={variantId:v,stockUnit:'metre',purchaseUnit:'roll',purchaseQty:2,qty:49.75,unitCost:10001};
  const rollReceipt={...receipt,id:rollId,reference:'ROLL-2',lines:[rollLine]};
  for(const invalid of [
    {...rollLine,purchaseQty:1.5},
    {...rollLine,purchaseQty:0},
    {...rollLine,purchaseUnit:'kg'},
    {...rollLine,purchaseUnit:'metre',purchaseQty:2},
    {...rollLine,stockUnit:'piece'},
    {...rollLine,qty:49.7501},
    {...rollLine,qty:0},
    {...rollLine,purchaseQty:null},
    {...rollLine,purchaseUnit:null},
  ]) await assert.rejects(c('purchase_receive_converted',{...rollReceipt,lines:[invalid]}),/invalid_purchase_conversion|invalid_purchase_line/);
  await assert.rejects(c('purchase_receive',rollReceipt),/invalid_purchase_conversion/);
  await assert.rejects(c('purchase_receive_converted',{...rollReceipt,lines:[rollLine,rollLine]}),/duplicate key/);
  assert.equal(await stock(),startingStock);assert.equal(await due(),startingDue);
  await assert.rejects(call('v118_commerce',hash(8),a,'purchase_receive_converted',rollReceipt),/owner_required/);
  await assert.rejects(call('v118_commerce',hash(4),b,'purchase_receive_converted',rollReceipt),/tenant_access_required/);
  await assert.rejects(c('purchase_receive_converted',{...rollReceipt,branchId:bMain}),/branch_access_required/);
  await c('purchase_receive_converted',rollReceipt);
  await assert.rejects(c('purchase_receive_converted',rollReceipt),/duplicate key/);
  assert.equal(await stock(),startingStock+49.75);
  assert.equal(await due(),startingDue+20002);
  const converted=(await c('purchase_detail',{purchaseId:rollId})).lines[0];
  assert.deepEqual([Number(converted.qty),converted.unit,Number(converted.purchase_qty),converted.purchase_unit,converted.unit_cost,converted.amount],[49.75,'metre',2,'roll',10001,20002]);
  const part=1.111,partCredit=Math.round(20002*part/49.75);
  const returnRoll={id:randomUUID(),purchaseId:rollId,reason:'Partial roll returned',lines:[{variantId:v,qty:part}],expectedCredit:partCredit,refundAmount:0};
  await c('supplier_return',returnRoll);
  assert.equal(await stock(),Math.round((startingStock+49.75-part)*1000)/1000);
  assert.equal(await due(),startingDue+20002-partCredit);
  await c('supplier_return',{...returnRoll,id:randomUUID(),reason:'Remaining stock returned',lines:[{variantId:v,qty:48.639}],expectedCredit:20002-partCredit});
  assert.equal(await stock(),startingStock);assert.equal(await due(),startingDue);
  const fullyReturned=(await c('purchase_detail',{purchaseId:rollId})).lines[0];
  assert.equal(Number(fullyReturned.returned),49.75);assert.equal(fullyReturned.credited,20002);
  const pieces=randomUUID();await shop('variant_save',{id:pieces,productId:prod,sku:'BUTTON',label:'Buttons',unit:'piece',sellingPrice:100,purchasePrice:50,reorderLevel:2,active:true});
  const packLine={variantId:pieces,stockUnit:'piece',purchaseUnit:'box',purchaseQty:2,qty:24,unitCost:999};
  const mixed={...receipt,id:randomUUID(),reference:'MIXED',lines:[packLine,{...rollLine,purchaseUnit:'metre',purchaseQty:0.125,qty:0.125,unitCost:1001}]};
  await assert.rejects(c('purchase_receive_converted',{...mixed,lines:[{...packLine,qty:24.5}]}),/invalid_purchase_line/);
  await assert.rejects(c('purchase_receive_converted',{...mixed,lines:[{...packLine,purchaseUnit:'roll'}]}),/invalid_purchase_conversion/);
  await c('purchase_receive_converted',mixed);
  const mixedDetail=await c('purchase_detail',{purchaseId:mixed.id});
  assert.equal(mixedDetail.purchase.total,1998+125);
  assert.equal(Number((await shop('stock',{branchId:aMain})).find(r=>r.id===pieces).balance.physical),24);
  assert.equal(Number((await shop('stock',{branchId:aMain})).find(r=>r.id===v).balance.physical),startingStock+0.125);

 }finally{await db.close()}
});
