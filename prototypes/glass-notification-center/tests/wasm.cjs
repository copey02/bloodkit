const assert=require("node:assert/strict"),fs=require("node:fs"),path=require("node:path");
const bytes=fs.readFileSync(path.resolve(__dirname,"../../../build/glass-notification-center/chord.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
const create=Function(fs.readFileSync(path.resolve(__dirname,"../web/bridge.js"),"utf8")+";return chordEngine")()(bytes);
const overlap=(a,b)=>a.x<b.x+b.w-.01&&a.x+a.w>b.x+.01&&a.y<b.y+b.h-.01&&a.y+a.h>b.y+.01;
let count=0;
for(const [width,height,hinge] of [[1280,900],[1024,768],[768,1024],[390,844],[844,390],[320,568],[199,690],[568,320],
  [820,780,{x:398,y:0,w:24,h:780}],[780,820,{x:0,y:398,w:780,h:24}]]){
  const view={width,height,hinge,reduced:true},core=create();
  for(const id of ["","group0-0","next","next","prev","escape","reply0","send0","later1","focus","clear","restore","widgets","cycle","cycle","cycle"]){
    const {frame:f,card}=core.step(view,2,id);
    assert(f.targets.some(t=>t.id==="theme"));
    for(const b of [...f.targets,...f.lenses].map(t=>t.box).concat(card)){
      assert(b.x>=0&&b.y>=0&&b.x+b.w<=width+.01&&b.y+b.h<=height+.01&&(!hinge||!overlap(b,hinge)),JSON.stringify({b,view,id}));
    }
    for(const [i,t] of f.targets.entries()){
      assert(t.box.w>=44&&t.box.h>=44,t.id);
      for(const u of f.targets.slice(i+1))assert(!overlap(t.box,u.box),t.id+" / "+u.id);
      count++;
    }
  }
  core.close();
}
console.log(count,"Wasm targets checked, zero imports");
const clock=create(),view={width:1200,height:900,now:1798876800};
const times=now=>clock.step({...view,now}).frame.ink.filter(i=>/^\d\d:\d\d$/.test(i.text)).map(i=>i.text);
assert.equal(times(view.now).length,1);
assert.notDeepEqual(times(view.now),times(view.now+60));
clock.close();

// Probe around the grid and pager breakpoints, including decorative ink.
let frames=0;
for(const width of [199,260,287,288,320,331,332,375,402,430,600,768,820,960,1024,1280]){
  for(const height of [390,480,540,556,570,574,600,690,740,800,844,900,1024]){
    const c=create();
    for(const id of ["","group0-0","next","focus","clear","widgets"]){
      const {frame:f}=c.step({width,height,reduced:true},2,id);
      for(const t of [...f.lenses,...f.targets,...f.ink]){
        const {x,y,w,h}=t.box;
        assert(x>=0&&y>=0&&x+w<=width+.01&&y+h<=height+.01,JSON.stringify({width,height,id,t}));
      }
      frames++;
    }
    c.close();
  }
}
console.log(frames,"frames checked including ink");

// Rows, pages, replies and the widget switch stay inside the host and clear of a hinge while they travel.
let travel=0;
for(const [width,height,hinge] of [[1280,900],[390,844],[844,390],[320,568],[199,690],[820,780,{x:398,y:0,w:24,h:780}],[780,820,{x:0,y:398,w:780,h:24}]]){
  const c=create();let now=1;c.step({width,height,hinge,now:1000,beat:now});
  for(const id of ["group0-0","next","prev","group0-0","reply0","cancel0","reply0","send0","read4","focus","focus","check0","widgets","cycle","widgets","clear","restore"]){
    for(let i=0;i<60;i++){
      const {frame:f}=c.step({width,height,hinge,now:1000+now,beat:now+=1/60},i?0:2,i?"":id);
      for(const t of [...f.targets,...f.lenses,...f.ink]){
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
