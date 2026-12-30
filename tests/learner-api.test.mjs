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
