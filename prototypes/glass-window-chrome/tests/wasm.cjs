const assert=require("node:assert/strict"),fs=require("node:fs"),path=require("node:path");
const bytes=fs.readFileSync(path.resolve(__dirname,"../../../build/glass-window-chrome/chord.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
const create=Function(fs.readFileSync(path.resolve(__dirname,"../web/bridge.js"),"utf8")+";return chordEngine")()(bytes);
const overlap=(a,b)=>a.x<b.x+b.w-.01&&a.x+a.w>b.x+.01&&a.y<b.y+b.h-.01&&a.y+a.h>b.y+.01;
let count=0;
for(const [width,height,hinge] of [[1280,924],[1024,768],[768,1024],[390,844],[844,390],[320,568],[199,690],[568,320],
  [820,780,{x:398,y:0,w:24,h:780}],[780,820,{x:0,y:398,w:780,h:24}]]){
  const view={width,height,hinge,touch:width!==1280},core=create();
  for(const id of ["","zoom","Left Half","zoom","Top Right","zoom","Bottom Left","zoom","Bottom Right","zoom","Top Left","zoom","Right Half","view","Fill","Center","close","restore"]){
    const {frame:f,overlay:o,card}=core.step(view,2,id,0,true);
    const targets=f.targets.concat(o.targets);
    if(id==="zoom")assert.equal(o.targets.length,9);
    for(const b of [...targets,...f.lenses,...f.ink,...o.lenses,...o.ink].map(t=>t.box).concat(card)){
      assert(b.x>=-.01&&b.y>=-.01&&b.x+b.w<=width+.01&&b.y+b.h<=height+.01&&(!hinge||!overlap(b,hinge)),JSON.stringify({b,view,id}));
    }
    for(const [i,t] of targets.entries()){
      assert(t.box.w>=44&&t.box.h>=44,t.id);
      for(const u of targets.slice(i+1))assert(!overlap(t.box,u.box),t.id+" / "+u.id);
      count++;
    }
  }
  core.close();
}
console.log(count,"Wasm targets checked, zero imports");

// Exercise fractional half widths and the toolbar breakpoints.
let frames=0;
for(const width of [199,240,283,307,320,370,390,430,568,617,618,650,768,820,1024,1280]){
  for(const height of [320,350,375,390,448,480,540,556,570,574,600,690,740,800,844,900,1024]){
    const c=create();
    for(const id of ["","search","view","Left Half","Top Right","zoom","Bottom Left","zoom","Fill","Center"]){
      const {frame:f,overlay:o}=c.step({width,height},2,id,0,true);
      const hits=f.targets.concat(o.targets);
      for(const t of [...f.lenses,...hits,...f.ink,...o.lenses,...o.ink]){
        const {x,y,w,h}=t.box;
        assert(x>=-.01&&y>=-.01&&x+w<=width+.01&&y+h<=height+.01,JSON.stringify({width,height,id,t}));
      }
      for(const [i,t] of hits.entries()){
        for(const u of hits.slice(i+1))assert(!overlap(t.box,u.box),t.id+" / "+u.id);
      }
      frames++;
    }
    c.close();
  }
}
console.log(frames,"additional frames checked including ink");

// The window, its sidebar and the menu stay inside the host and clear of a hinge while they travel.
let travel=0;
for(const [width,height,hinge] of [[1280,924],[844,390],[390,844],[320,568],[820,780,{x:398,y:0,w:24,h:780}],[780,820,{x:0,y:398,w:780,h:24}]]){
  const c=create();let now=1;c.step({width,height,hinge},0,"",now);
  for(const [kind,id] of [[2,"zoom"],[6,"Left Half"],[6,"Bottom Right"],[2,"Bottom Right"],[2,"zoom"],[2,"Fill"],[2,"zoom"],[2,"Center"],
    [2,"mini"],[2,"restore"],[2,"close"],[2,"restore"],[2,"sidebar"],[2,"sidebar"],[2,"zoom"],[2,"Return to Previous Size"]]){
    let hits;
    for(let i=0;i<60;i++){
      const {frame:f,overlay:o}=c.step({width,height,hinge},i?0:kind,i?"":id,now+=1/60);
      for(const t of [...f.targets,...f.lenses,...f.ink,...o.lenses,...o.targets,...o.ink]){
        const {x,y,w,h}=t.box;
        assert(x>=-.01&&y>=-.01&&x+w<=width+.01&&y+h<=height+.01&&(!hinge||!overlap(t.box,hinge)),JSON.stringify({width,height,id,i,t}));
      }
      if(id==="zoom"){const boxes=JSON.stringify(o.targets.map(t=>t.box));assert.equal(hits??=boxes,boxes)}
      if(id==="close"||id==="mini")assert(f.targets.every(t=>["restore","theme","clarity"].includes(t.id)),"hidden window still answers");
      travel++;
      if(i===59)assert(!f.moving,id+" never settles");
    }
  }
  c.close();
}
console.log(travel,"frames checked while things travel");
