import test from 'node:test';
import assert from 'node:assert/strict';
import {handleReports} from '../worker/reports-api.ts';
import {randomToken,tokenHash} from '../worker/auth-crypto.ts';
const origin='https://tailo.example',token=randomToken(),config={APP_ORIGIN:origin,GOOGLE_CLIENT_ID:'client',GOOGLE_CLIENT_SECRET:'test',TAILO_ADMIN_EMAIL:'admin@gmail.com',AUTH_ENCRYPTION_KEY:randomToken()},tenant='00000000-0000-4000-8000-000000000001';
const req=(d,{cookie='__Host-tailo-boutique-session',requestOrigin=origin,method='POST',path='/api/boutique/reports/'+tenant}={})=>new Request(origin+path,{method,headers:{'Content-Type':'application/json',Origin:requestOrigin,...(cookie?{Cookie:cookie+'='+token}:{})},...(method==='POST'?{body:JSON.stringify(d)}:{})});
test('V116 operational reports use same-origin boutique sessions and fixed report allowlist',async()=>{
 let args;const store=async(...a)=>{args=a;return []};
 for(const cookie of ['', '__Host-tailo-session','__Host-tailo-learner-session'])assert.equal((await handleReports(req({action:'setup'},{cookie}),config,store)).status,401);
 assert.equal((await handleReports(req({action:'setup'},{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleReports(req(null,{method:'GET'}),config,store)).status,405);
 assert.equal((await handleReports(req({action:'setup'},{path:'/api/boutique/reports/not-uuid'}),config,store)).status,404);
 assert.equal((await handleReports(req({action:'delete'}),config,store)).status,400);
 assert.equal((await handleReports(req({action:'report',kind:'SELECT *'}),config,store)).status,400);
 assert.equal((await handleReports(req({action:'report',kind:'fees'}),config,store)).status,200);
 assert.deepEqual(args.slice(0,3),[await tokenHash(token),tenant,'report']);
 const r=await handleReports(req({action:'setup'}),config,async()=>{throw Error('private detail')});assert.equal(r.status,503);assert.ok(!(await r.text()).includes('private detail'));
});
test('V121 layout actions preserve authentication and tenant-scoped routing; conflict errors are sanitized',async()=>{
 let args;const store=async(...a)=>{args=a;return []};
 for(const action of ['layout_list','layout_save','layout_delete']){
  assert.equal((await handleReports(req({action,kind:'stock'},{cookie:'__Host-tailo-learner-session'}),config,store)).status,401);
  assert.equal((await handleReports(req({action,kind:'stock'},{requestOrigin:'https://evil.example'}),config,store)).status,403);
  assert.equal((await handleReports(req({action,kind:'arbitrary'}),config,store)).status,400);
  const r=await handleReports(req({action,kind:'stock'}),config,store);
  assert.equal(r.status,200);assert.deepEqual(args.slice(0,3),[await tokenHash(token),tenant,action]);assert.match(r.headers.get('Cache-Control'),/no-store/);
 }
 for(const [code,status] of [['23505',409],['40001',409],['42501',403],['22023',400]]){
  const r=await handleReports(req({action:'layout_save',kind:'stock'}),config,async()=>{throw Object.assign(Error('private detail'),{code})});assert.equal(r.status,status);assert.ok(!(await r.text()).includes('private detail'));
 }
});
test('V122 full export uses only authenticated fixed report actions and refuses oversized results',async()=>{
 let args;const store=async(...a)=>{args=a;return [{branch:'Main',available:1}]};
 const data={action:'export',kind:'stock',branchId:'',offset:0,lowOnly:false};
 assert.equal((await handleReports(req(data,{cookie:'__Host-tailo-learner-session'}),config,store)).status,401);
 assert.equal((await handleReports(req(data,{requestOrigin:'https://evil.example'}),config,store)).status,403);
 assert.equal((await handleReports(req({...data,kind:'arbitrary'}),config,store)).status,400);
 const r=await handleReports(req(data),config,store);
 assert.equal(r.status,200);assert.deepEqual(args,[await tokenHash(token),tenant,'export',data]);assert.match(r.headers.get('Cache-Control'),/no-store/);
 for(const [code,status] of [['54000',422],['42501',403],['22023',400]]){
  const r=await handleReports(req(data),config,async()=>{throw Object.assign(Error('private detail'),{code})});assert.equal(r.status,status);assert.ok(!(await r.text()).includes('private detail'));
 }
});
test('V123 dashboard actions are authenticated tenant-scoped operations, with bounded errors',async()=>{
 let args;const store=async(...a)=>{args=a;return {revision:0,widgets:[]}};
 for(const action of ['dashboard_get','dashboard_save','dashboard_value']){
  assert.equal((await handleReports(req({action},{cookie:'__Host-tailo-learner-session'}),config,store)).status,401);
  assert.equal((await handleReports(req({action},{requestOrigin:'https://evil.example'}),config,store)).status,403);
  const r=await handleReports(req({action}),config,store);
  assert.equal(r.status,200);assert.deepEqual(args.slice(0,3),[await tokenHash(token),tenant,action]);assert.match(r.headers.get('Cache-Control'),/no-store/);
 }
 assert.equal((await handleReports(req({action:'dashboard_internal'}),config,store)).status,400);
 for(const [code,status] of [['54000',422],['42501',403],['40001',409],['22023',400]]){
  const r=await handleReports(req({action:'dashboard_save'}),config,async()=>{throw Object.assign(Error('private detail'),{code})});assert.equal(r.status,status);assert.ok(!(await r.text()).includes('private detail'));
 }
});
