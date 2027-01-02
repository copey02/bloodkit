const assert=require("node:assert/strict"),fs=require("node:fs"),path=require("node:path");
const bytes=fs.readFileSync(path.resolve(__dirname,"../../../build/glass-photo-inspector/chord.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
const create=Function(fs.readFileSync(path.resolve(__dirname,"../web/bridge.js"),"utf8")+";return chordEngine")()(bytes);
const overlap=(a,b)=>a.x<b.x+b.w-.01&&a.x+a.w>b.x+.01&&a.y<b.y+b.h-.01&&a.y+a.h>b.y+.01;
let count=0;
const folds=[[780,820],[820,780],[720,540],[540,720],[700,500],[500,700],[600,450],[450,600]]
  .flatMap(([w,h])=>[[w,h,{x:w/2-12,y:0,w:24,h}],[w,h,{x:0,y:h/2-12,w,h:24}]]);
for(const [width,height,hinge] of [[1280,924],[1024,768],[768,1024],[390,844],[844,390],[320,568],[199,690],[568,320],
  ...folds]){
  const view={width,height,hinge,touch:width!==1280},core=create();
  for(const id of ["","photo","rotate","fit","plus","minus","compare","markup","highlight","crop","crop","crop","undo","inspector","theme","clarity"]){
    const {frame:f,card}=core.step(view,2,id,0,0,0,true);
    const targets=f.targets;
    for(const b of [...targets,...f.lenses,...f.ink].map(t=>t.box).concat(card)){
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
    for(const id of ["","photo","rotate","fit","plus","minus","compare","markup","highlight","crop","crop","crop","undo","inspector","theme","clarity"]){
      const {frame:f}=c.step({width,height},2,id,0,0,0,true);
      const hits=f.targets;
      for(const t of [...f.lenses,...hits,...f.ink]){
        const {x,y,w,h}=t.box;
        assert(x>=-.01&&y>=-.01&&x+w<=width+.01&&y+h<=height+.01,JSON.stringify({width,height,id,t}));
      }
      for(const [i,t] of hits.entries()){
        assert(t.box.w>=44&&t.box.h>=44,t.id);
        for(const u of hits.slice(i+1))assert(!overlap(t.box,u.box),t.id+" / "+u.id);
      }
      frames++;
    }
    c.close();
  }
}
console.log(frames,"additional frames checked including ink");

// Nothing leaves the window or the pane while it travels, and hits are final from the start.
let travel=0;
for(const [width,height] of [[1280,924],[844,390],[390,844],[320,568]]){
  const c=create();let now=1;c.step({width,height},0,"",0,0,now);
  for(const id of ["inspector","inspector","compare","plus","fit","compare","markup","crop","markup","inspector"]){
    let hits,f;
    for(let i=0;i<40;i++){
      f=c.step({width,height},i?0:2,i?"":id,0,0,now+=1/60).frame;
      for(const t of [...f.lenses,...f.targets,...f.ink]){
        const {x,y,w,h}=t.box;
        assert(x>=-.01&&y>=-.01&&x+w<=width+.01&&y+h<=height+.01,JSON.stringify({width,height,id,i,t}));
      }
      const now2=JSON.stringify(f.targets.filter(t=>t.id!=="split"&&t.id!=="reset").map(t=>t.box));
      assert.equal(hits??=now2,now2);travel++;
    }
    assert(!f.moving,id+" never settles");
  }
  c.close();
}
console.log(travel,"frames checked while panels and the photo travel");
