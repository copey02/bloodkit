const assert=require("node:assert/strict");
const fs=require("node:fs"),path=require("node:path"),vm=require("node:vm");
const base=path.resolve(__dirname,".."),out=path.resolve(base,"../../build/glass-context-menu");
const bytes=fs.readFileSync(path.join(out,"context.wasm"));
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(bytes)),[]);
vm.runInThisContext(fs.readFileSync(path.join(base,"web/bridge.js"),"utf8"));
const make=contextEngine(bytes);
const m=make(),custom=make([{id:"tools",items:[
  {id:"a",label:"Alpha",disabled:true},{id:"b",label:"Beta"},{id:"d",label:"Delta",destructive:true}]}]);
const wide={width:900,height:500};
custom.view(wide);m.view(wide);
custom.send("center",{keyboard:true});
assert.throws(()=>custom.send("typo"),/Invalid context menu input/);
assert.equal(custom.frame(0,true).layout.main.active,1);
assert.throws(()=>custom.set([{id:"loop",items:[{id:"bad",label:"Broken",child:"absent"}]}]),TypeError);
assert.equal(custom.send("key",{value:"enter"}).id,"b");
assert(!m.frame().opened);
custom.close();custom.close();
assert.throws(()=>custom.frame(),/unmounted/);
const large=make([{id:"files",items:Array.from({length:90},(_,i)=>({id:String(i),label:"Saved photo "+i}))}]);
large.view({width:340,height:3400});large.send("center");
const list=large.frame(0,true).layout.main;
assert(list.rows.length>60);
assert.equal(large.send("pick",{index:49}).id,"49");
assert.equal(large.send("pick",{index:49}).id,"");
large.close();
m.send("context",{x:895,y:480});
m.send("up",{x:895,y:480});
let main=m.frame(0,true).layout.main;
assert(main.flipped);
const hit=(p,i)=>({x:p.body.x+p.body.w/2,y:p.body.y+p.rows[i].y+p.rows[i].h/2});
m.send("hover",hit(main,1));assert(!m.frame(99,true).layout.sub.body.w);
const child=m.frame(1,true).layout.sub;
assert(child.body.x+child.body.w<main.body.x);
m.send("down",hit(child,2));
assert.equal(m.send("up",hit(child,2)).photo.album,"Wallpapers");
m.send("center");m.send("pick",{index:1});
assert(m.frame(0,true).layout.sub.rows[2].item.checked);
m.send("key",{value:"escape"});
m.send("key",{value:"end"});
assert(m.send("key",{value:"enter"}).photo.trashed);
m.send("center");
assert(!m.send("pick",{index:0}).photo.trashed);

let samples=0,targets=0,shortcuts=0;
const epsilon=.002;
const validate=(v,f)=>{
  const {main,sub,lane}=f.layout;
  assert(f.opened && main.body.w>0 && main.body.h>0);
  for (const p of [main,sub]) {
    if (!p.body.w) continue;
    const {x,y,w,h}=p.body;
    assert(x>=lane.x-epsilon && y>=lane.y-epsilon && x+w<=lane.x+lane.w+epsilon && y+h<=lane.y+lane.h+epsilon);
    assert(x>=0 && y>=0 && x+w<=v.width+epsilon && y+h<=v.height+epsilon);
    if (v.hinge) {
      const b=v.hinge;
      assert(x+w<=b.x||x>=b.x+b.w||y+h<=b.y||y>=b.y+b.h);
    }
    let edge=0;
    for(const {box,index} of p.quick){
      assert(box.x>=edge-epsilon && box.x+box.w<=w+epsilon);
      assert(box.w>=44-epsilon && box.h>=44-epsilon && box.y+box.h<=p.rows[0].y+epsilon);
      assert.equal(p.rows[index].index,index);
      edge=box.x+box.w;shortcuts++;
    }
    let bottom=0;
    for (const row of p.rows) {
      assert(row.h>0 && row.y>=bottom-epsilon && row.y+row.h<=h+epsilon);
      if (v.touch && lane.h>=190) assert(row.h>=44-epsilon);
      bottom=row.y+row.h;targets++;
    }
  }
  if (sub.body.w) assert(sub.body.x>=main.body.x+main.body.w||main.body.x>=sub.body.x+sub.body.w);
  samples++;
};
for (const [width,height] of [[256,245],[300,320],[320,182],[340,463],[390,656],[466,555],[600,310],[669,826],
    [720,523],[900,491],[951,580],[1200,800],[1500,900]]) {
  for (const hinge of [null,{x:width/2-6,y:0,w:12,h:height},{x:0,y:height/2-6,w:width,h:12}]) {
    for(const touch of [true,false]) for(const scale of [1,1.4]) for(const size of [198,246,356]) {
      const v={width,height,touch,scale,hinge:hinge||undefined};
      m.view(v);m.configure({width:size,radius:36,row:size===356?54:40});
      for(const px of [0,.15,.38,.5,.62,.85,1]) for(const py of [0,.2,.5,.8,1]){
        m.send("show",{x:px*width,y:py*height,keyboard:true});
        validate(v,m.frame(0,true));
        m.send("key",{value:"down"});m.send("key",{value:"forward"});
        const f=m.frame(0,true);validate(v,f);
        const active=f.layout.sub.body.w?f.layout.sub:f.layout.main;
        assert.equal(active.page,"albums");
        assert.equal(active.active,0);
        assert.equal(m.send("key",{value:"enter"}).id,"Coastlines");
      }
    }
  }
}
m.configure({material:1});
assert.match(m.literal(),/tint: 0\.2, blur: 9\.0/);
m.configure({material:1,icons:false,radius:21,row:42,width:353,liquid:.425,blur:7.5});
fs.writeFileSync(path.join(out,"copied-style.txt"),m.literal());
m.close();
console.log("Wasm verified",samples,"layouts and",targets,"row targets and",shortcuts,"quick targets across edges, hinge axes, type sizes and pointer modes");

// Traverse straight paths from the spawning item into each child, in both
// cascade directions. Never select the intermediate rows along a diagonal.
let paths=0;
for(const x of [10,990])for(const y of [15,630])for(const index of [0,1,2])for(const steps of [4,12,30]){
  const c=make();
  c.view({width:1000,height:650});
  c.send("show",{x,y});
  const p=c.frame(0,true).layout.main;
  const start=hit(p,1);
  c.send("hover",start);
  const child=c.frame(110,true).layout.sub;
  assert.equal(child.page,"albums");
  const dest=hit(child,index);
  for(let i=1;i<=steps;i++){
    c.send("hover",{x:start.x+(dest.x-start.x)*i/steps,y:start.y+(dest.y-start.y)*i/steps});
    assert.equal(c.frame(8,true).layout.sub.page,"albums");
  }
  assert.equal(c.frame().layout.sub.active,index);
  c.close();paths++;
}
console.log(paths,"submenu corridors passed");
