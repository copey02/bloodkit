const assert=require("node:assert/strict"),fs=require("node:fs"),path=require("node:path");
const bytes=fs.readFileSync(path.resolve(__dirname,"../../../build/glass-dock-menubar/chord.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
const create=Function(fs.readFileSync(path.resolve(__dirname,"../web/bridge.js"),"utf8")+";return chordEngine")()(bytes);
const overlap=(a,b)=>a.x<b.x+b.w-.01&&a.x+a.w>b.x+.01&&a.y<b.y+b.h-.01&&a.y+a.h>b.y+.01;
let count=0;
for(const [width,height,hinge] of [[1280,900],[1024,768],[768,1024],[390,844],[844,390],[320,568],[199,690],[568,320],[740,350],[690,375],[1220,500],
  [820,780,{x:398,y:0,w:24,h:780}],[780,820,{x:0,y:398,w:780,h:24}]]){
  const view={width,height,hinge,now:1000,reduced:true},core=create();
  for(const id of ["","dock0","dock7","File","Recent","Back","New Note","App","Quit","View","Magnification","theme","clarity"]){
    const {frame:f,card}=core.step(view,2,id);
    assert(f.targets.some(t=>t.id==="File"));
    if(card.w)for(const lens of f.lenses)assert(!overlap(card,lens.box),lens.id);
    for(const b of [...f.targets,...f.lenses,...f.ink].map(t=>t.box).concat(card)){
      assert(b.x>=-.01&&b.y>=-.01&&b.x+b.w<=width+.01&&b.y+b.h<=height+.01&&(!hinge||!overlap(b,hinge)),JSON.stringify({b,view,id}));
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
const dock=create(),view={width:1200,height:800,now:100,beat:100};
const initial=dock.step(view).frame;
const hover=dock.step(view,1,"dock3").frame;
// Hit targets keep their sides and reach up with the icons they belong to.
const sides=f=>f.targets.map(({id,box:{x,w,y,h}})=>({id,x,w,bottom:Math.round(y+h)}));
assert.deepEqual(sides(initial),sides(hover));
const top=(f,id)=>f.targets.find(t=>t.id===id).box.y;
assert(top(hover,"dock3")<top(initial,"dock3")&&top(hover,"dock7")===top(initial,"dock7"));
const sizes=f=>f.ink.filter(i=>i.kind==="icon").map(i=>i.size);
assert(sizes(hover).filter((size,i)=>size>sizes(initial)[i]).length===3);
const launch=dock.step(view,2,"dock3").frame;
const lifted=dock.step({...view,beat:100.1}).frame;
const settled=dock.step({...view,beat:101}).frame;
const photoY=f=>f.ink.find(i=>i.text==="photo").box.y;
assert(lifted.moving&&photoY(lifted)<photoY(launch));
assert(!settled.moving&&photoY(settled)===photoY(launch));
dock.close();

// Exercise both sides of the compact menu, dock slot and host-card breakpoints.
let frames=0;
for(const width of [199,220,260,287,288,320,331,332,375,386,390,402,430,600,768,820,960,1024,1280]){
  for(const height of [320,350,375,390,448,480,540,556,570,574,600,690,740,800,844,900,1024]){
    const c=create();
    for(const id of ["","dock0","dock1","dock7","File","Recent","Back","escape","View","theme"]){
      const {frame:f}=c.step({width,height,now:1000,reduced:true},2,id);
      for(const t of [...f.lenses,...f.targets,...f.ink]){
        const {x,y,w,h}=t.box;
        assert(x>=-.01&&y>=-.01&&x+w<=width+.01&&y+h<=height+.01,JSON.stringify({width,height,id,t}));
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

// Magnification, labels, menus and the bounce stay inside the host and clear of a hinge while they travel.
let travel=0;
for(const [width,height,hinge] of [[1280,900],[390,844],[844,390],[320,568],[568,320],[820,780,{x:398,y:0,w:24,h:780}],[780,820,{x:0,y:398,w:780,h:24}]]){
  const c=create();let now=1;c.step({width,height,hinge,now:1000,beat:now});
  for(const [kind,id] of [[6,"dock1"],[6,"dock2"],[2,"dock7"],[6,""],[2,"File"],[2,"Recent"],[2,"Back"],[2,"Recent"],[2,"escape"],[2,"New Note"],[2,"App"],[2,"About"],[2,"File"],[2,""]]){
    for(let i=0;i<60;i++){
      const {frame:f}=c.step({width,height,hinge,now:1000+now,beat:now+=1/60},i?0:kind,i?"":id);
      for(const t of [...f.targets,...f.lenses,...f.ink]){
        const {x,y,w,h}=t.box;
        assert(x>=-.01&&y>=-.01&&x+w<=width+.01&&y+h<=height+.01&&(!hinge||!overlap(t.box,hinge)),JSON.stringify({width,height,id,i,t}));
      }
      if(i===59)assert(!f.moving,id+" never settles");
      travel++;
    }
  }
  c.close();
}
console.log(travel,"frames checked while things travel");
