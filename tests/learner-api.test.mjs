import test from 'node:test';
import assert from 'node:assert/strict';
import {mediaResponse,handleLearner,durationMs} from '../worker/learner-api.ts';
const config={APP_ORIGIN:'https://tailo.example',GOOGLE_CLIENT_ID:'test',GOOGLE_CLIENT_SECRET:'test',TAILO_ADMIN_EMAIL:'admin@gmail.com',AUTH_ENCRYPTION_KEY:'a'.repeat(43)};
const data=new Uint8Array([0,1,2,3,4,5,6,7,8,9]);
const bucket={head:async()=>({size:10}),get:async(_,opts)=>({body:new Response(opts?data.slice(opts.range.offset,opts.range.offset+opts.range.length):data).body,size:10})};
const info={key:'training/example.mp4',bytes:10};
test('private MP4 supports single byte range, suffix and HEAD, never cache',async()=>{
 const req=(range,method='GET')=>new Request('https://tailo.example/video',{method,headers:range?{Range:range}:{}});
 let r=await mediaResponse(req('bytes=2-5'),bucket,info);assert.equal(r.status,206);assert.equal(r.headers.get('Content-Range'),'bytes 2-5/10');assert.equal(r.headers.get('Cache-Control'),'private, no-store');assert.deepEqual(new Uint8Array(await r.arrayBuffer()),data.slice(2,6));
 r=await mediaResponse(req('bytes=-3'),bucket,info);assert.deepEqual(new Uint8Array(await r.arrayBuffer()),data.slice(7));
 assert.equal((await mediaResponse(req('bytes=0-1,3-4'),bucket,info)).status,416);
 r=await mediaResponse(req('bytes=0-2','HEAD'),bucket,info);assert.equal(r.status,206);assert.equal(r.body,null);
 assert.equal((await mediaResponse(req(null),null,info)).status,503);
});
test('MP4 inspector rejects invalid container',()=>assert.throws(()=>durationMs(new Uint8Array(20).buffer),/MP4/));
test('student API rejects wrong session and direct internal media actions',async()=>{
 const id='12345678-1234-1234-1234-123456789012';let calls=0;
 const store={learner:async(_,action)=>{calls++;if(action==='media')return info;return {state:'anonymous'}}};
 const link='/api/student/media/'+id+'/'+id+'/full';
 const req=(path,opts)=>new Request(config.APP_ORIGIN+path,opts);
 assert.equal((await handleLearner(req(link,{headers:{Cookie:'__Host-tailo-boutique-session='+'a'.repeat(43)}}),config,store,bucket)).status,401);
 assert.equal(calls,0);
 const post={method:'POST',headers:{Origin:config.APP_ORIGIN,'Content-Type':'application/json',Cookie:'__Host-tailo-learner-session='+'a'.repeat(43)},body:JSON.stringify({action:'media',enrollmentId:id,lessonId:id,kind:'full'})};
 assert.equal((await handleLearner(req('/api/student/learning',post),config,store,bucket)).status,400);
 assert.equal(calls,0);
 const playback=await handleLearner(req(link,{headers:{Cookie:'__Host-tailo-learner-session='+'a'.repeat(43)}}),config,store,bucket);
 assert.equal(playback.status,200);assert.equal(calls,1);assert.deepEqual(new Uint8Array(await playback.arrayBuffer()),data);
});

const tenant='a2345678-1234-1234-1234-123456789012',lesson='b2345678-1234-1234-1234-123456789012',previous='c2345678-1234-1234-1234-123456789012';
const keyFor=id=>'training/'+tenant+'/'+lesson+'/'+id+'.mp4';
const box=(kind,body=Buffer.alloc(0))=>{const header=Buffer.alloc(8);header.writeUInt32BE(body.length+8);header.write(kind,4);return Buffer.concat([header,body])};
const mvhd=Buffer.alloc(20);mvhd.writeUInt32BE(1000,12);mvhd.writeUInt32BE(30000,16);
const mp4=Buffer.concat([box('ftyp'),box('mdat'),box('moov',Buffer.concat([box('mvhd',mvhd),box('trak')]))]);
const ownerReq=(action,data={})=>new Request(config.APP_ORIGIN+'/api/boutique/learner/'+tenant,{method:'POST',headers:{Origin:config.APP_ORIGIN,'Content-Type':'application/json',Cookie:'__Host-tailo-boutique-session='+'a'.repeat(43)},body:JSON.stringify({action,...data})});
const uploadReq=()=>new Request(config.APP_ORIGIN+'/api/boutique/learner/'+tenant+'/'+lesson+'/full?replace='+previous,{method:'POST',headers:{Origin:config.APP_ORIGIN,'Content-Type':'video/mp4',Cookie:'__Host-tailo-boutique-session='+'a'.repeat(43)},body:mp4});
function fixture({failPut=false,ambiguous=false,failDelete=false,badKey=false}={}){
 let newId='',activated=false;const calls=[],keys=new Map([[keyFor(previous),360]]);
 const store={manage:async(_,t,action,d)=>{
  assert.equal(t,tenant);calls.push(action);
  if(action==='video_check'){assert.equal(d.expectedMediaId,previous);return {ok:true}}
  if(action==='video_stage'){assert.equal(d.expectedMediaId,previous);assert.equal(d.durationMs,30000);newId=d.mediaId;return {id:newId,lessonId:lesson,key:keyFor(newId)}}
  if(action==='video_activate'){assert.ok(keys.has(keyFor(newId)));activated=true;if(ambiguous)throw Error('lost response');return {cleanupIds:[previous]}}
  if(action==='video_abort'){if(activated)throw Object.assign(Error('media_access_required'),{code:'42501'});return {id:newId,lessonId:lesson,key:keyFor(newId)}}
  if(action==='video_cleanup_prepare')return {id:d.mediaId,lessonId:lesson,key:badKey?'training/unrelated.mp4':keyFor(d.mediaId)};
  if(action==='video_cleanup_complete'){assert.ok(!keys.has(keyFor(d.mediaId)));return {ok:true}}
  if(action==='video_probe')return {id:previous,lessonId:lesson,key:keyFor(previous),bytes:360};
  if(action==='video_remove'){assert.equal(d.confirmed,true);return {cleanupIds:[previous]}}
  throw Error(action);
 }};
 const bucket={put:async(k,b)=>{calls.push('put');keys.set(k,b.byteLength);if(failPut)throw Error('put failed')},head:async(k)=>keys.has(k)?{size:keys.get(k)}:null,delete:async(k)=>{calls.push('delete');if(failDelete)throw Error('delete failed');keys.delete(k)}};
 return {store,bucket,calls,keys,get id(){return newId}}
}
test('V119 staged video upload verifies bytes, activates then deletes only retired key',async()=>{
 const f=fixture(),r=await handleLearner(uploadReq(),config,f.store,f.bucket);
 assert.equal(r.status,200);assert.deepEqual(await r.json(),{ok:true,bytes:mp4.length,durationMs:30000,cleanupPending:0});
 assert.equal(f.keys.has(keyFor(previous)),false);assert.equal(f.keys.has(keyFor(f.id)),true);
 assert.deepEqual(f.calls,['video_check','video_stage','put','video_activate','video_cleanup_prepare','delete','video_cleanup_complete']);
});
test('V119 failed stage is cleaned, ambiguous activation never deletes current video',async()=>{
 let f=fixture({failPut:true}),r=await handleLearner(uploadReq(),config,f.store,f.bucket);
 assert.equal(r.status,503);assert.equal(f.keys.has(keyFor(f.id)),false);assert.equal(f.keys.has(keyFor(previous)),true);
 assert.ok(f.calls.includes('video_cleanup_complete'));assert.ok(!f.calls.includes('video_activate'));
 f=fixture({ambiguous:true});r=await handleLearner(uploadReq(),config,f.store,f.bucket);
 assert.equal(r.status,503);assert.equal(f.keys.has(keyFor(f.id)),true);assert.ok(!f.calls.includes('delete'));
});
test('V119 failed retirement stays queued; arbitrary keys and internal actions never reach storage',async()=>{
 let f=fixture({failDelete:true}),r=await handleLearner(uploadReq(),config,f.store,f.bucket);
 assert.equal(r.status,200);assert.equal((await r.json()).cleanupPending,1);assert.ok(!f.calls.includes('video_cleanup_complete'));
 f=fixture({badKey:true});r=await handleLearner(ownerReq('video_cleanup',{mediaId:previous}),config,f.store,f.bucket);
 assert.equal(r.status,503);assert.ok(!f.calls.includes('delete'));
 for(const action of ['video_activate','video_abort','video_probe','video_stage','video_cleanup_prepare','video_cleanup_complete']){
  const res=await handleLearner(ownerReq(action,{mediaId:previous}),config,f.store,f.bucket);assert.equal(res.status,400);
 }
 assert.deepEqual(f.calls,['video_cleanup_prepare']);
});
test('V119 verify reports file presence/size and owner cleanup returns no storage key',async()=>{
 const f=fixture();let r=await handleLearner(ownerReq('video_verify',{mediaId:previous}),config,f.store,f.bucket);assert.deepEqual(await r.json(),{status:'verified',bytes:360});
 f.keys.set(keyFor(previous),999);r=await handleLearner(ownerReq('video_verify',{mediaId:previous}),config,f.store,f.bucket);assert.equal((await r.json()).status,'size_mismatch');
 r=await handleLearner(ownerReq('video_remove',{mediaId:previous,confirmed:true}),config,f.store,f.bucket);assert.deepEqual(await r.json(),{ok:true,cleanupPending:0});
 r=await handleLearner(ownerReq('video_verify',{mediaId:previous}),config,f.store,f.bucket);assert.equal((await r.json()).status,'missing');
});
