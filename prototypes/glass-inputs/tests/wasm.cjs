// Import the built module with no browser or package dependencies.
const assert=require("node:assert/strict");
const fs=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const base=resolve(__dirname,"../../../build/glass-inputs");
const wasm=new WebAssembly.Module(fs.readFileSync(resolve(base,"quill.wasm")));
assert.deepEqual(WebAssembly.Module.imports(wasm),[]);

let layouts=0,targets=0;
function overlap(a,b){
  return a.x+.005<b.x+b.w&&b.x+.005<a.x+a.w&&a.y+.005<b.y+b.h&&b.y+.005<a.y+a.h;
}
function check(view,frame){
  const {width,height,hinge}=view;
  const context=()=>JSON.stringify({view,frame});
  function inside(b){
    assert(b.w>0&&b.h>0&&b.x>=-.01&&b.y>=-.01&&b.x+b.w<=width+.01&&b.y+b.h<=height+.01,
      JSON.stringify([view,b]));
    if(hinge)assert(!overlap(b,hinge),JSON.stringify([b,hinge]));
  }
  const ids=new Set();
  const hit=[...frame.targets,...frame.fields];
  if(!hit.length)assert.fail("Empty frame "+context());
  for(const lens of frame.lenses){
    inside(lens.box);
    assert(lens.radius>=0&&lens.radius*2<=Math.min(lens.box.w,lens.box.h)+.01);
    assert(lens.rim>=0&&lens.rim<=1);
  }
  for(const [i,t] of hit.entries()){
    const b=t.box;
    assert(t.id&&t.label&&!ids.has(t.id));ids.add(t.id);inside(b);
    if(t.kind){
      inside(t.hit);
      assert(t.hit.w>=43.99&&t.hit.h>=43.99&&b.h>=t.size*1.1,JSON.stringify([view,t]));
      assert(b.x>=t.hit.x-.01&&b.x+b.w<=t.hit.x+t.hit.w+.01);
    }else assert(b.w>=43.99&&b.h>=43.99,JSON.stringify([view,t]));
    for(let j=0;j<i;j++){
      if(overlap(b,hit[j].box))assert.fail("Overlapping controls "+JSON.stringify([view,t,hit[j]]));
    }
    targets++;
  }
  if(frame.active)assert(ids.has(frame.active));
  layouts++;
}

function views(){
  const all=[];
  const widths=[204,220,232,255,280,301,319,320,340,365,375,390,402,420,466,512,555,556,640,669,678,728,844,951,1056,1366];
  const heights=[146,150,173,188,191,196,206,252,304,320,329,343,355,371,382,390,402,419,435,460,499,555,630,678,778,874,951];
  for(const scale of [1,1.1,1.28,1.55,2.35]){
    for(const width of widths)for(const height of heights){
      all.push({width,height,scale,touch:width<=700,opaque:height%2===0});
    }
    for(const [width,height] of [[951,669],[669,951],[850,225],[562,688],[466,678],[420,570]]){
      all.push({width,height,scale,touch:true,hinge:{x:width/2-6,y:0,w:12,h:height}});
      if(height>360)all.push({width,height,scale,touch:true,hinge:{x:0,y:height/2-6,w:width,h:12}});
    }
  }
  return all;
}

function notebook(make){
  const q=make();
  const all=views();
  for(const focus of ["title","note","tags","search"]){
    if(focus==="search")q.send("press","search:open");
    q.send("focus",focus);
    for(const v of all){
      q.view(v);
      const {frame,finish}=q.frame(0,true);
      assert(!frame.moving);
      assert(frame.fields.some(f=>f.id===focus));
      assert.equal(finish.plate.opaque,!!v.opaque);
      check(v,frame);
    }
  }
  q.send("edit","search","river");
  q.send("key","search","down");
  assert.equal(q.frame(0,true).frame.active,"result:1");
  q.send("key","search","enter");
  assert.equal(q.frame(0,true).frame.fields[0].text,"A flash of blue");
  q.close();
}

function standalone(make){
  assert.throws(()=>make({kind:"other",label:"Text"}));
  assert.throws(()=>make({kind:"tokens",label:"Test",tags:["Rain","rain"]}));
  const q=make({kind:"tokens",label:"Places",tags:["Water","Garden","Hill","City","Mountains","Lake"]});
  const other=make({label:"Title",value:"Original"});
  const v={width:380,height:130};
  other.view(v);q.view(v);
  q.send("focus");
  const look=q.frame(0,true);
  assert.equal(look.model.tags.length,6);
  for(const scale of [1,1.25,1.55]){
    for(const width of [188,204,232,264,280,320,375,402,466,540,640,932]){
      const size={...v,width,scale};
      q.view(size);
      for(let i=5;i>=0;i--){
        q.send("key","input","left");
        const {frame}=q.frame(0,true);
        check(size,frame);
        assert.equal(frame.fields[0].selected,i);
        assert(frame.targets.some(t=>t.id==="input:remove:"+i&&t.selected));
      }
      q.send("key","input","end");
    }
  }
  q.send("paste","input","Water;Clouds\nStorm,雨");
  const {model}=q.frame();
  assert.equal(model.tags.length,9);
  assert.equal(model.value,"");
  assert.equal(other.frame().model.value,"Original");
  assert.throws(()=>q.update({kind:"tokens",label:"",tags:["bad"]}));
  assert.equal(q.frame().model.tags.length,9);
  q.update({kind:"area",label:"Notes",value:"記録\n".repeat(2300)});
  assert.equal(q.frame().model.value,"記録\n".repeat(2300));
  q.configure({glow:4,tint:-1,accent:0xffffff,blur:6.4,floating:false});
  const state=q.frame(0,true);
  assert.equal(state.finish.style.glow,1);assert.equal(state.finish.style.tint,0);
  assert.match(state.literal,/floating: false/);assert.match(state.literal,/blur: 6.400/);
  q.close();q.close();assert.throws(()=>q.frame(),/closed/);
  assert.equal(other.frame().model.value,"Original");
  other.close();
}

(async()=>{
  const {createQuill}=await import(pathToFileURL(resolve(base,"Quill.mjs")));
  notebook(createQuill);
  standalone(createQuill);
  console.log("Quill verified",layouts,"layouts and",targets,"accessible targets");
})().catch(e=>{console.error(e);process.exitCode=1});
