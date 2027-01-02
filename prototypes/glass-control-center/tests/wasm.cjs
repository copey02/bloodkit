const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const assert=require("node:assert/strict");
const out=resolve(__dirname,"../../../build/glass-control-center");
const bytes=readFileSync(resolve(out,"glint.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
const make=Function(readFileSync(resolve(out,"overlay/web/bridge.js"),"utf8")+";return glintEngine")()(bytes);
const app=make(),other=make();
const frame=()=>app.frame(16,true).frame;
const overlap=(a,b)=>a.x+a.w>b.x+.01&&b.x+b.w>a.x+.01&&a.y+a.h>b.y+.01&&b.y+b.h>a.y+.01;
const layouts=[];
for(const width of [304,320,340,375,390,402,428,530,640,740,820,1024,1440]){
  for(const height of [280,300,320,345,375,390,420,480,560,659,780,844,1024]){
    layouts.push({width,height},
      {width:width*2+12,height,hinge:{x:width,y:0,w:12,h:height}},
      {width,height:height*2+12,hinge:{x:0,y:height,w:width,h:12}});
  }
}
let frames=0,hits=0;
for(const view of layouts)for(const scale of [1,1.35,1.8]){
  app.view({...view,scale,touch:true});
  for(const picker of [false,true]){
    if(picker)app.send("press","choose");
    const f=frame();
    assert.equal(f.targets.length,15,JSON.stringify(view));
    const b=f.layout.body;
    assert(!view.hinge||!overlap(b,view.hinge));
    // A name may leave the panel, but not its pane.
    const tip=f.ink.findIndex(i=>i.color===0x0B1526),drawn=tip<0?f.ink:f.ink.slice(0,tip);
    if(tip>=0)for(const {box:r} of f.ink.slice(tip)){
      const l=f.layout.lane;
      assert(r.x>=l.x&&r.y>=l.y&&r.x+r.w<=l.x+l.w&&r.y+r.h<=l.y+l.h,JSON.stringify({view,l,r}));
    }
    for(const {box:r} of [...f.targets,...drawn,...f.lenses]){
      assert(r.w>0&&r.h>0&&r.x>=b.x-.01&&r.y>=b.y-.01&&r.x+r.w<=b.x+b.w+.01&&r.y+r.h<=b.y+b.h+.01,JSON.stringify({view,b,r}));
    }
    for(const t of f.targets){
      assert(t.label&&t.box.w>=43.99&&t.box.h>=43.99,JSON.stringify(t));
      for(const u of f.targets)if(t!==u)assert(!overlap(t.box,u.box),t.id+" overlaps "+u.id);
      hits++;
    }
    frames++;
    if(picker)app.send("key","escape");
  }
}
app.view({width:900,height:700});
other.view({width:900,height:700});
for(const t of frame().targets){
  const b=t.box,x=b.x+b.w*.6,y=b.y+b.h*.5;
  app.send("down","",x,y);
  if(t.role==="slider")app.send("move","",x+12,y);
  const result=app.send("up","",x,y);
  if(t.role!=="slider")assert.equal(result.action,t.id);
  if(t.id==="choose")app.send("press","close");
}
assert.equal(other.frame().frame.targets[0].selected,true);
assert.equal(frame().targets[0].selected,false);
app.close();other.close();
// Faces trade places inside the panel, and every change settles.
let travel=0;
for(const view of [{width:390,height:844},{width:320,height:300},{width:900,height:700},{width:820,height:720,hinge:{x:404,y:0,w:12,h:720}}]){
  const c=make();c.view(view);c.frame(16);
  const tap=id=>{const b=c.frame(0).frame.targets.find(t=>t.id===id).box,x=b.x+b.w/2,y=b.y+b.h/2;c.send("down","",x,y);c.send("up","",x,y)};
  for(const [id,frames] of [["choose",4],["close",6],["choose",90],["work",5],["next",3],["next",3],["previous",90],["wifi",4],["wifi",90],["focus",90],["clarity",90],["play",90]]){
    tap(id);
    for(let i=0;i<frames;i++){
      const f=c.frame(16).frame,b=f.layout.body;
      for(const {box:r,alpha=1,opacity=1} of [...f.ink,...f.lenses])
        assert(alpha>=0&&alpha<=1&&opacity>0&&opacity<=1&&r.w>0&&r.x>=b.x-.01&&r.y>=b.y-.01&&r.x+r.w<=b.x+b.w+.01&&r.y+r.h<=b.y+b.h+.01,JSON.stringify({view,id,i,r,alpha,opacity}));
      if(i===89)assert(!f.moving,id+" never settles");
      travel++;
    }
  }
  c.close();
}
console.log(travel,"frames checked while things travel");
console.log(frames,"frames",hits,"targets, pointer dispatch, isolation and import checks passed");
