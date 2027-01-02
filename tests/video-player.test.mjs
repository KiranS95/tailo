import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {createRequire} from 'node:module';
import {createElement} from 'react';
import {renderToStaticMarkup} from 'react-dom/server';
import {transformWithEsbuild} from 'vite';

const require=createRequire(import.meta.url);
const read=(file)=>readFileSync(new URL(file,import.meta.url),'utf8');
const {code}=await transformWithEsbuild(read('../src/video-player.tsx'),'video-player.tsx',{loader:'tsx',format:'cjs',jsx:'automatic',target:'es2022',tsconfigRaw:{compilerOptions:{}}});
const module={exports:{}};
new Function('require','exports','module',code)(require,module.exports,module);
const {VideoPlayer}=module.exports;

test('all course videos use the same playback-only player with no native controls or download link',()=>{
 const variants=[
  {source:'/api/student/media/enrollment/lesson/full',viewerEmail:'learner@example.test',resumeSecond:12,onProgress:async()=>{}},
  {source:'/api/student/media/enrollment/lesson/preview'},
  {source:'/api/student/preview/course/lesson',preload:'none'}
 ];
 for(const props of variants){
  const markup=renderToStaticMarkup(createElement(VideoPlayer,props));
  assert.match(markup,/<video [^>]*src=/);
  assert.doesNotMatch(markup,/<video[^>]*\scontrols(?:=""|\s|>)/i);
  assert.match(markup,/controlsList="nodownload noremoteplayback nofullscreen"/i);
  assert.match(markup,/disablePictureInPicture=""/i);
  assert.match(markup,/disableRemotePlayback=""/i);
  assert.match(markup,/draggable="false"/i);
  assert.doesNotMatch(markup,/<a\b|\sdownload(?:=|\s|>)/i);
  assert.match(markup,/>Play<\/button>/);
  assert.match(markup,/>Mute<\/button>/);
  assert.match(markup,/>Full screen<\/button>/);
  assert.equal(markup.includes('viewer-watermark'),!!props.viewerEmail);
  assert.equal(markup.includes('learner@example.test'),!!props.viewerEmail);
  assert.equal(markup.includes('Trial preview only'),!props.viewerEmail);
 }
});
test('lesson and catalogue delegate to the common player; progress and watermark are full-only',()=>{
 const source=read('../src/learner.tsx');
 assert.doesNotMatch(source,/<video\b/);
 assert.match(source,/<VideoPlayer key=\{source/);
 assert.match(source,/viewerEmail=\{full\?viewerEmail:undefined\}/);
 assert.match(source,/resumeSecond=\{full\?lesson.resume_second:0\}/);
 assert.match(source,/onProgress=\{full\?async/);
 assert.match(source,/<VideoPlayer source=\{'\/api\/student\/preview\//);
 const player=read('../src/video-player.tsx');
 assert.match(player,/onContextMenu=\{e=>e.preventDefault\(\)\}/);
 assert.match(player,/onDragStart=\{e=>e.preventDefault\(\)\}/);
 assert.match(player,/if\(!onProgress\)return/);
});
