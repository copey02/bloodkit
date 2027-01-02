const assert=require("node:assert/strict"),fs=require("node:fs"),path=require("node:path");
const bytes=fs.readFileSync(path.resolve(__dirname,"../../../build/glass-lock-screen/chord.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
const create=Function(fs.readFileSync(path.resolve(__dirname,"../web/bridge.js"),"utf8")+";return chordEngine")()(bytes);
const overlap=(a,b)=>a.x<b.x+b.w-.01&&a.x+a.w>b.x+.01&&a.y<b.y+b.h-.01&&a.y+a.h>b.y+.01;
let count=0;
for(const [width,height,hinge] of [[1280,900],[1024,768],[768,1024],[390,844],[844,390],[320,568],[199,690],[568,320],
  [820,780,{x:398,y:0,w:24,h:780}],[780,820,{x:0,y:398,w:780,h:24}]]){
  const view={width,height,hinge,now:1000,reduced:true},core=create();
  for(const id of ["","style","weight","theme","unlock","key1","key2","key3","key4","lock","unlock","key1","key1","key1","key1"]){
    const {frame:f,card}=core.step(view,2,id);
    assert.equal(f.lenses.filter(l=>l.id.startsWith("digit")).length,5);
    for(const b of [...f.targets,...f.lenses,...f.ink].map(t=>t.box).concat(card)){
      assert(b.x>=-.01&&b.y>=-.01&&b.x+b.w<=width+.01&&b.y+b.h<=height+.01&&(!hinge||!overlap(b,hinge)),JSON.stringify({b,view,id}));
    }
    for(const [i,t] of f.targets.entries()){
      assert(t.box.w>=44&&t.box.h>=44,t.id);
      for(const u of f.targets.slice(i+1))assert(!overlap(t.box,u.box),t.id+" / "+u.id);
      count++;
    }
  }
  assert(core.step({...view,now:1000.1}).frame.moving);
  assert(!core.step({...view,now:1001}).frame.moving);
  core.close();
}
console.log(count,"Wasm targets checked, zero imports");

let frames=0;
for(const width of [199,258,302,303,320,375,390,498,518,568,768,900,918,1024,1366]){
  for(const height of [320,375,390,480,535,536,540,558,568,618,720,840,1024]){
    const c=create();
    for(const id of ["","style","weight","unlock","key1","key2","key3","key4"]){
      const {frame:f}=c.step({width,height,now:1000,reduced:true},2,id);
      for(const t of [...f.lenses,...f.targets,...f.ink]){
        const {x,y,w,h}=t.box;
        assert(x>=-.01&&y>=-.01&&w>=0&&h>=0&&x+w<=width+.01&&y+h<=height+.01,JSON.stringify({width,height,id,t}));
      }
      for(const [i,t] of f.targets.entries()){
        for(const u of f.targets.slice(i+1))assert(!overlap(t.box,u.box),t.id+" / "+u.id);
      }
      frames++;
    }
    c.close();
  }
}
console.log(frames,"additional frames checked including ink");

// The keypad, the messages and the clock stay inside the host and clear of a hinge while they travel.
let travel=0;
for(const [width,height,hinge] of [[1280,924],[390,844],[844,390],[320,568],[820,780,{x:398,y:0,w:24,h:780}],[780,820,{x:0,y:398,w:780,h:24}]]){
  const c=create();let now=1;c.step({width,height,hinge,now:1000,beat:now});
  for(const id of ["unlock","cancel","unlock","key1","cancel","stack","stack","weight","weight"]){
    let hits;
    for(let i=0;i<60;i++){
      const {frame:f}=c.step({width,height,hinge,now:1000,beat:now+=1/60},i?0:2,i?"":id);
      for(const t of [...f.targets,...f.lenses,...f.ink]){
        const {x,y,w,h}=t.box;
        assert(x>=-.01&&y>=-.01&&x+w<=width+.01&&y+h<=height+.01&&(!hinge||!overlap(t.box,hinge)),JSON.stringify({width,height,id,i,t}));
      }
      if(id==="unlock"){const boxes=JSON.stringify(f.targets.map(t=>t.box));assert.equal(hits??=boxes,boxes)}
      if(i===59)assert(!f.moving,id+" never settles");
      travel++;
    }
  }
  c.close();
}
console.log(travel,"frames checked while things travel");
