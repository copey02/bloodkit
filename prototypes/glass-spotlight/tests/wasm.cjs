const assert=require("node:assert/strict"),fs=require("node:fs"),path=require("node:path");
const bytes=fs.readFileSync(path.resolve(__dirname,"../../../build/glass-spotlight/chord.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
const create=Function(fs.readFileSync(path.resolve(__dirname,"../web/bridge.js"),"utf8")+";return chordEngine")()(bytes);
const core=create();
const overlap=(a,b)=>a.x<b.x+b.w-.01&&a.x+a.w>b.x+.01&&a.y<b.y+b.h-.01&&a.y+a.h>b.y+.01;
let count=0;
for(const [width,height,hinge] of [[1280,800],[1024,768],[768,1024],[390,844],[844,390],[320,568],[199,690],[568,320],
  [820,780,{x:398,y:0,w:24,h:780}],[780,820,{x:0,y:398,w:780,h:24}]]){
  const view={width,height,hinge,reduced:true};
  for(const [kind,text] of [[1,""],[2,"down"],[2,"enter"],[1,""],[2,"⌘3"],[2,"⌘3"],[1,"unknown"]]){
    const {frame:f,image,card}=core.step(view,kind,text);
    assert(f.targets.some(t=>t.id===":search"));
    assert.equal(f.targets.some(t=>t.id==="row0"||t.id==="run"),text!=="unknown");
    for(const b of [...f.targets,...f.lenses].map(t=>t.box).concat(image,card)){
      assert(b.x>=0&&b.y>=0&&b.x+b.w<=width+.01&&b.y+b.h<=height+.01&&(!hinge||!overlap(b,hinge)),JSON.stringify({b,view}));
    }
    for(const [i,t] of f.targets.entries()){
      assert(t.box.w>=44&&t.box.h>=44);
      for(const u of f.targets.slice(i+1))assert(!overlap(t.box,u.box),t.id+" / "+u.id);
      count++;
    }
  }
}
core.close();
console.log(count,"Wasm targets checked, zero imports");

// Turning between results and preview stays inside the host and clear of a hinge.
let travel=0;
for(const [width,height,hinge] of [[1280,800],[390,844],[844,390],[320,568],[199,690],[820,780,{x:398,y:0,w:24,h:780}],[780,820,{x:0,y:398,w:780,h:24}]]){
  const c=create();let now=1;c.step({width,height,hinge,beat:now});
  for(const id of ["row1","run","back","row0","back","⌘3","row0","run","escape","Notes","⌘2"]){
    for(let i=0;i<60;i++){
      const {frame:f,image,shade}=c.step({width,height,hinge,beat:now+=1/60},i?0:2,i?"":id);
      assert(shade>=0&&shade<=1);
      for(const t of [...f.targets,...f.lenses,...f.ink,{id:"image",box:image}]){
        const {x,y,w,h}=t.box;
        assert(x>=-.01&&y>=-.01&&x+w<=width+.01&&y+h<=height+.01&&(!hinge||!overlap(t.box,hinge)),JSON.stringify({width,height,id,i,t}));
      }
      for(const [n,t] of f.targets.entries())for(const u of f.targets.slice(n+1))assert(!overlap(t.box,u.box),id+" "+t.id+" / "+u.id);
      if(i===59)assert(!f.moving,id+" never settles");
      travel++;
    }
  }
  c.close();
}
console.log(travel,"frames checked while things travel");
